import AppKit
import ProcessCore

private enum ProcessListSortKey: String {
    case name, cpu, gpu, gpuTime, footprint, resident, pid, parent, user, start, status, uptime, children, executable, command
}

/// Native headers reserve room for the title, the sort indicator, and the
/// cell padding.  Use one measurement for the initial presets so a sorted
/// metric remains readable without changing user-customized widths later.
enum ProcessListHeaderMetrics {
    static let sortIndicatorWidth: CGFloat = 14
    static let horizontalPadding: CGFloat = 20

    static func measuredTitleWidth(for title: String,
                                  font: NSFont = NSFont.systemFont(ofSize: NSFont.systemFontSize)) -> CGFloat {
        ceil((title as NSString).size(withAttributes: [.font: font]).width)
    }

    static func minimumReadableWidth(for titles: [String],
                                     font: NSFont = NSFont.systemFont(ofSize: NSFont.systemFontSize)) -> CGFloat {
        let titleWidth = titles.map { measuredTitleWidth(for: $0, font: font) }.max() ?? 0
        return ceil(titleWidth + sortIndicatorWidth + horizontalPadding)
    }
}

private struct ProcessListColumnPersistenceState: Codable, Equatable {
    struct Column: Codable, Equatable {
        let identifier: String
        let width: Double
        let isHidden: Bool
    }

    let columns: [Column]
}

private enum ProcessListColumnPersistenceRules {
    static let maximumNativeArchiveBytes = 1_048_576
    /// Broad enough for a deliberately wide command column, while keeping a
    /// malformed preference from producing an unusable document frame.
    static let maximumWidth = 4_096.0
    /// The first column presets shipped before header titles were measured.
    /// Keep these as migration-only defaults; new presets use the measured
    /// widths in `columnDefinitions`.
    static let legacyDefaultWidths: [String: Double] = [
        "cpu": 104,
        "gpu": 82
    ]
    static let defaultMatchTolerance = 0.01
}

private enum ProcessListNativeColumnLayout {
    case absent
    case invalid
    case valid(ProcessListColumnPersistenceState)
}

private enum ProcessListSortSignature: Equatable {
    case text(String)
    case optionalDouble(Double?)
    case optionalUInt64(UInt64?)
    case integer(Int64)
    case date(Date)
    case interval(TimeInterval)
}

private struct ProcessListParentValue: Equatable {
    let display: ProcessScopeParentDisplay
}

private struct ProcessListRowContext: Equatable {
    let query: String
    let filter: String
    let resourceMode: String
    let applicationPIDs: [Int32]
    let applicationIconGeneration: Int
    let excludesOwnProcess: Bool
    let pinned: [ProcessIdentity]
    let sortKey: String
    let sortAscending: Bool
}

private struct ProcessListCachedText<Input: Equatable> {
    private var input: Input?
    private var text: String?

    mutating func value(for input: Input, make: (Input) -> String) -> String {
        if self.input != .some(input) {
            self.input = .some(input)
            text = make(input)
        }
        return text ?? ""
    }
}

private struct ProcessListDisplayCacheEntry {
    var cpu = ProcessListCachedText<ProcessListCPUDisplayMetric>()
    var gpu = ProcessListCachedText<ProcessDisplayedMetric<Double>>()
    var gpuTime = ProcessListCachedText<UInt64?>()
    var footprint = ProcessListCachedText<ProcessDisplayedMetric<UInt64>>()
    var resident = ProcessListCachedText<ProcessDisplayedMetric<UInt64>>()
    var pid = ProcessListCachedText<Int32>()
    var parent = ProcessListCachedText<ProcessListParentValue>()
    var uptime = ProcessListCachedText<TimeInterval>()
    var children = ProcessListCachedText<Int>()
    var start = ProcessListCachedText<Date>()
    var executable = ProcessListCachedText<String?>()
    var command = ProcessListCachedText<String?>()
}

private struct ProcessDisplayedMetric<Value: Equatable>: Equatable {
    let value: Value?
    let known: Int
    let total: Int
}

private struct ProcessListCPUDisplayMetric: Equatable {
    let value: Double?
    let known: Int
    let total: Int
    let isApplicationTotal: Bool
}

enum ProcessResourceSortPolicy {
    static func gpuComparison(_ lhs: Double?, _ rhs: Double?) -> ComparisonResult {
        switch (lhs, rhs) {
        case let (left?, right?) where left == right: return .orderedSame
        case let (left?, right?): return left < right ? .orderedAscending : .orderedDescending
        case (nil, nil): return .orderedSame
        case (nil, _?): return .orderedAscending
        case (_?, nil): return .orderedDescending
        }
    }

    static func gpuDescending(_ lhs: ProcessRecord, _ rhs: ProcessRecord) -> Bool {
        switch gpuComparison(lhs.gpuPercent, rhs.gpuPercent) {
        case .orderedDescending: return true
        case .orderedAscending: return false
        case .orderedSame:
            if lhs.identity.pid != rhs.identity.pid { return lhs.identity.pid < rhs.identity.pid }
            return lhs.identity.startMicroseconds < rhs.identity.startMicroseconds
        }
    }
}

enum ProcessListRefreshDecision: Equatable {
    case reloadAll
    case reloadVisible
    case keep

    static func make(hasAppliedRows: Bool,
                     oldIdentityOrder: [ProcessIdentity],
                     newIdentityOrder: [ProcessIdentity],
                     snapshotChanged: Bool,
                     pinStateChanged: Bool) -> ProcessListRefreshDecision {
        guard hasAppliedRows, oldIdentityOrder == newIdentityOrder else {
            return .reloadAll
        }
        return snapshotChanged || pinStateChanged ? .reloadVisible : .keep
    }
}

final class ProcessListViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    typealias IdentityHandler = (ProcessIdentity) -> Void
    typealias VoidHandler = () -> Void

    var onSelect: IdentityHandler?
    var onFocus: IdentityHandler?
    var onHover: ((ProcessIdentity, NSRect, NSView) -> Void)?
    var onHoverEnd: VoidHandler?
    var onCopy: ((ProcessRecord, String) -> Void)?
    var onShowInFinder: ((ProcessRecord) -> Void)?
    var onTogglePin: IdentityHandler?
    var onShowHistory: IdentityHandler?
    var onShowDetails: IdentityHandler?
    var onResetFilters: VoidHandler?

    /// ProcessScopeViewController replaces this with the shared provider used
    /// by the list and Chain.  A local default keeps the controller usable in
    /// isolated AppKit tests and diagnostics.
    var applicationIconProvider = ProcessApplicationIconProvider()

    private let tableScrollView = NSScrollView()
    private let tableView = ProcessHoverTableView()
    private let emptyStateLabel = NSTextField(wrappingLabelWithString: "")
    private let resetFiltersButton = NSButton(title: "検索・絞り込みを解除", target: nil, action: nil)
    private let emptyStateStack = NSStackView()
    private var rows: [ProcessScopeRow] = []
    private var state: ProcessScopeUIState?
    private var selectedIdentity: ProcessIdentity?
    private var sortKey: ProcessListSortKey = .name
    private var sortAscending = true
    private var lastSnapshotDate: Date?
    private var layoutProbeRowCount: Int?
    private var isUpdatingSelection = false
    private var isApplyingResourceMode = false
    private var userHasCustomizedColumns = false
    private var hasCompletedInitialColumnSetup = false
    private var defaultColumnWidths: [String: Double] = [:]
    private var appliedRowIdentities: [ProcessIdentity] = []
    private var hasAppliedRows = false
    private var displayCache: [ProcessIdentity: ProcessListDisplayCacheEntry] = [:]
    private var lastSortKey: ProcessListSortKey?
    private var lastSortAscending: Bool?
    private var lastSortIdentityOrder: [ProcessIdentity] = []
    private var lastSortSignatures: [ProcessIdentity: ProcessListSortSignature] = [:]
    private var lastRowContext: ProcessListRowContext?
    private var resourceMode: ProcessResourceMode = .overview
    private var interactionProbeMenuIdentity: ProcessIdentity?

    /// New customizations are stored in the explicit JSON state. Native
    /// NSTableView archives are read only as a migration source; AppKit never
    /// receives an unchecked archive. The defaults object is injectable so UI
    /// regression tests never touch the production defaults domain.
    var columnPreferencesDefaults = UserDefaults.standard
    var columnAutosaveName = "ProcessScope.ProcessList"
    var usesNativeColumnAutosave = true
    private let columnPreferencesKey = "ProcessScope.ProcessList.columns.v1"

    private let columnDefinitions: [(id: String, title: String, width: CGFloat, key: ProcessListSortKey?)] = [
        ("pin", "ピン", 36, nil),
        ("name", "名前", 190, .name),
        ("cpu", "CPU % 自身", ProcessListHeaderMetrics.minimumReadableWidth(for: ["CPU % 自身", "CPU % 合計"]), .cpu),
        ("gpu", "GPU % 小計", ProcessListHeaderMetrics.minimumReadableWidth(for: ["GPU % 小計"]), .gpu),
        ("gpuTime", "GPU時間", 104, .gpuTime),
        ("footprint", "Footprint 小計", 116, .footprint),
        ("resident", "RSS 小計", 105, .resident),
        ("pid", "PID", 70, .pid),
        ("parent", "親プロセス", 175, .parent),
        ("status", "状態", 88, .status),
        ("uptime", "稼働時間", 92, .uptime),
        ("children", "子数", 60, .children),
        ("user", "ユーザー", 110, .user),
        ("start", "開始日時", 164, .start),
        ("executable", "実行ファイル", 280, .executable),
        ("command", "コマンド", 360, .command)
    ]

    override func loadView() {
        view = NSView()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        configureTable()
        isApplyingResourceMode = true
        if restoreColumnCustomization() {
            userHasCustomizedColumns = true
        } else {
            switch nativeColumnLayout() {
            case .valid(let state) where !isKnownNativeDefault(state):
                // Native autosave predates the explicit state. Preserve a
                // real custom layout and migrate it so future launches do not
                // depend on AppKit's opaque autosave format.
                if applyColumnState(state) {
                    userHasCustomizedColumns = true
                    persistColumnCustomization()
                } else {
                    applyColumnPreset(for: resourceMode, resetWidths: true)
                }
            case .absent, .invalid, .valid:
                // A missing, malformed, unknown, or known-default native
                // value must not suppress the resource presets.
                applyColumnPreset(for: resourceMode, resetWidths: true)
            }
        }
        isApplyingResourceMode = false
        applyAppearance(view.effectiveAppearance)
        hasCompletedInitialColumnSetup = true
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        updateDocumentFrame()
    }

    func update(snapshot: ProcessSnapshot?, graph: ProcessGraphIndex?, state: ProcessScopeUIState) {
        let snapshotChanged = snapshot?.timestamp != lastSnapshotDate
        self.state = state
        applyFilterPresentation(for: state.filter)
        lastSnapshotDate = snapshot?.timestamp
        // A real update supersedes the synthetic row-count used by the
        // layout probe.  The probe itself still uses begin/endLayoutProbe.
        layoutProbeRowCount = nil
        let preservedOrigin = tableScrollView.contentView.bounds.origin
        let preservedSelection = selectedIdentity
        let previousRowCount = appliedRowIdentities.count
        let previousRows = rows
        let nextContext = rowContext(for: state)
        let contextChanged = lastRowContext != nextContext
        let canReuseRows = !snapshotChanged && !contextChanged && hasAppliedRows
        let presentationChanged = snapshotChanged || contextChanged
        let nextRows = canReuseRows ? rows : makeRows(state: state)
        let nextIdentities = nextRows.map(\.identity)
        let pinStateChanged = appliedRowIdentities == nextIdentities
            && zip(previousRows, nextRows).contains { $0.isPinned != $1.isPinned }
        let refresh = ProcessListRefreshDecision.make(
            hasAppliedRows: hasAppliedRows,
            oldIdentityOrder: appliedRowIdentities,
            newIdentityOrder: nextIdentities,
            snapshotChanged: presentationChanged,
            pinStateChanged: pinStateChanged
        )

        rows = nextRows
        appliedRowIdentities = nextIdentities
        lastRowContext = nextContext
        pruneDisplayCache(using: state.graph)
        updateEmptyState(state: state)

        switch refresh {
        case .reloadAll:
            tableView.reloadData()
            if !hasAppliedRows || previousRowCount != nextIdentities.count {
                updateDocumentFrame()
            }
        case .reloadVisible:
            reloadVisibleCells()
        case .keep:
            break
        }
        hasAppliedRows = true

        restoreSelection(preferred: preservedSelection, state: state)

        if refresh == .reloadAll {
            // Refreshing data must not pull the user back to the selected row.
            scrollContent(to: preservedOrigin)
        }
    }

    func selectedRecord() -> ProcessRecord? {
        guard let identity = selectedIdentity else { return nil }
        return rows.first(where: { $0.identity == identity })?.record
    }

    func setResourceMode(_ mode: ProcessResourceMode) {
        guard resourceMode != mode else { return }
        resourceMode = mode
        switch mode {
        case .overview: sortKey = .name; sortAscending = true
        case .cpu: sortKey = .cpu; sortAscending = false
        case .gpu: sortKey = .gpu; sortAscending = false
        case .memory: sortKey = .footprint; sortAscending = false
        }
        isApplyingResourceMode = true
        tableView.sortDescriptors = [NSSortDescriptor(key: sortKey.rawValue, ascending: sortAscending)]
        isApplyingResourceMode = false
        if !userHasCustomizedColumns {
            isApplyingResourceMode = true
            applyColumnPreset(for: mode)
            isApplyingResourceMode = false
        }
        lastRowContext = nil
        if let state { update(snapshot: state.snapshot, graph: state.graph, state: state) }
        // An explicit resource switch is a new column/sort context.  Keep the
        // established behavior of exposing the first row and leading column;
        // ordinary refreshes and navigation-context restores retain the user's
        // horizontal position through update()/restoreNavigationContext().
        revealFirstRowAndLeadingColumn()
    }

    func invalidateHover() {
        onHoverEnd?()
    }

    func applyAppearance(_ appearance: NSAppearance) {
        let dataBackground = ProcessScopeAppearance.resolvedColor(ProcessScopeAppearance.textBackground, for: appearance)
        tableScrollView.backgroundColor = dataBackground
        tableScrollView.contentView.backgroundColor = dataBackground
        tableView.backgroundColor = dataBackground
        emptyStateLabel.textColor = ProcessScopeAppearance.caption
        resetFiltersButton.contentTintColor = resetFiltersButton.isEnabled
            ? ProcessScopeAppearance.label
            : ProcessScopeAppearance.disabled
        tableView.needsDisplay = true
    }

    func layoutProbeValues() -> (clipWidth: CGFloat,
                                 clipHeight: CGFloat,
                                 tableWidth: CGFloat,
                                 tableHeight: CGFloat,
                                 visibleRows: Int,
                                 rowCount: Int) {
        let visibleRows = tableView.rows(in: tableView.visibleRect)
        return (
            tableScrollView.contentView.bounds.width,
            tableScrollView.contentView.bounds.height,
            tableView.frame.width,
            tableView.frame.height,
            visibleRows.length,
            effectiveRowCount
        )
    }

    /// Populate only NSTableView's row-count contract for the off-screen
    /// layout diagnostic.  No ProcessSnapshot is created or retained, and
    /// normal updates immediately replace this probe count with real rows.
    func beginLayoutProbe(rowCount: Int) {
        layoutProbeRowCount = max(0, rowCount)
        tableView.reloadData()
    }

    func endLayoutProbe() {
        layoutProbeRowCount = nil
        tableView.reloadData()
    }

    /// AppKit-backed interaction hooks used by the scroll regression test.
    /// They exercise the real clip view, table selection, and sort delegate.
    func interactionProbeScroll(to origin: NSPoint) {
        scrollContent(to: origin)
    }

    func interactionProbeValues() -> (origin: NSPoint, visibleRows: NSRange, selectedIdentity: ProcessIdentity?) {
        (tableScrollView.contentView.bounds.origin, tableView.rows(in: tableView.visibleRect), selectedIdentity)
    }

    func navigationScrollOrigin() -> NSPoint {
        tableScrollView.contentView.bounds.origin
    }

    func restoreNavigationContext(selectedIdentity identity: ProcessIdentity?, scrollOrigin: NSPoint) {
        if let identity,
           let index = rows.firstIndex(where: { $0.identity == identity }) {
            selectedIdentity = identity
            updateTableSelection(index: index)
        } else {
            selectedIdentity = nil
            isUpdatingSelection = true
            tableView.deselectAll(nil)
            isUpdatingSelection = false
        }
        scrollContent(to: scrollOrigin)
    }

    func interactionProbeGeometry() -> (contentFrame: NSRect,
                                        contentBounds: NSRect,
                                        documentFrame: NSRect,
                                        rowZeroInWindow: NSRect,
                                        headerInWindow: NSRect,
                                        nameColumnInWindow: NSRect,
                                        nameHeaderInWindow: NSRect,
                                        contentInsets: NSEdgeInsets,
                                        automaticallyAdjustsContentInsets: Bool) {
        let contentView = tableScrollView.contentView
        let row = tableView.rect(ofRow: 0)
        let header = tableView.headerView
        let nameColumn = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier("name"))
        let nameRect = nameColumn >= 0 ? tableView.rect(ofColumn: nameColumn) : .zero
        let nameHeaderRect = nameColumn >= 0 ? header?.headerRect(ofColumn: nameColumn) ?? .zero : .zero
        return (
            contentView.frame,
            contentView.bounds,
            tableView.frame,
            tableView.convert(row, to: nil),
            header?.convert(header?.bounds ?? .zero, to: nil) ?? .zero,
            tableView.convert(nameRect, to: nil),
            header?.convert(nameHeaderRect, to: nil) ?? .zero,
            tableScrollView.contentInsets,
            tableScrollView.automaticallyAdjustsContentInsets
        )
    }

    func interactionProbeSelect(_ identity: ProcessIdentity) {
        guard let index = rows.firstIndex(where: { $0.identity == identity }) else { return }
        selectedIdentity = identity
        updateTableSelection(index: index)
    }

    func interactionProbeSort(column identifier: String, ascending: Bool) {
        guard let column = tableView.tableColumns.first(where: { $0.identifier.rawValue == identifier }),
              column.sortDescriptorPrototype != nil else { return }
        tableView.sortDescriptors = [NSSortDescriptor(key: identifier, ascending: ascending)]
    }

    func interactionProbeCell(identity: ProcessIdentity, column identifier: String) -> (text: String, help: String?)? {
        guard let row = rows.firstIndex(where: { $0.identity == identity }),
              let column = tableView.tableColumns.firstIndex(where: { $0.identifier.rawValue == identifier }),
              let cell = tableView.view(atColumn: column, row: row, makeIfNecessary: true) else { return nil }
        return (cell.subviews.compactMap { $0 as? NSTextField }.first?.stringValue ?? "", cell.toolTip)
    }

    func interactionProbeIdentityOrder() -> [ProcessIdentity] { rows.map(\.identity) }

    func interactionProbeHeader(identifier: String) -> (title: String, help: String?)? {
        guard let column = tableView.tableColumns.first(where: { $0.identifier.rawValue == identifier }) else { return nil }
        return (column.title, column.headerToolTip)
    }

    func interactionProbeHeaderLayout(identifier: String) -> (width: CGFloat,
                                                               measuredTitleWidth: CGFloat,
                                                               requiredWidth: CGFloat,
                                                               sortKey: String?)? {
        guard let column = tableView.tableColumns.first(where: { $0.identifier.rawValue == identifier }) else { return nil }
        let font = column.headerCell.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let measuredTitleWidth = ProcessListHeaderMetrics.measuredTitleWidth(for: column.title, font: font)
        let requiredWidth = ProcessListHeaderMetrics.minimumReadableWidth(for: [column.title], font: font)
        return (column.width, measuredTitleWidth, requiredWidth, tableView.sortDescriptors.first?.key)
    }

    func interactionProbeCustomizeColumn(identifier: String, width: CGFloat, moveTo destination: Int? = nil) {
        guard let source = tableView.tableColumns.firstIndex(where: { $0.identifier.rawValue == identifier }) else { return }
        tableView.tableColumns[source].width = width
        if let destination {
            let clampedDestination = min(max(destination, 0), max(0, tableView.numberOfColumns - 1))
            if source != clampedDestination {
                tableView.moveColumn(source, toColumn: clampedDestination)
            }
        }
        let notification = Notification(name: NSTableView.columnDidResizeNotification, object: tableView)
        tableViewColumnDidResize(notification)
        if destination != nil {
            tableViewColumnDidMove(Notification(name: NSTableView.columnDidMoveNotification, object: tableView))
        }
    }

    func interactionProbeColumnState() -> [(identifier: String, width: CGFloat)] {
        tableView.tableColumns.map { ($0.identifier.rawValue, $0.width) }
    }

    func interactionProbeColumnVisibility() -> [(identifier: String, isHidden: Bool)] {
        tableView.tableColumns.map { ($0.identifier.rawValue, $0.isHidden) }
    }

    func interactionProbeSetColumnHidden(identifier: String, hidden: Bool) {
        guard let column = tableView.tableColumns.first(where: {
            $0.identifier.rawValue == identifier
        }), identifier != "name" else { return }
        guard column.isHidden != hidden,
              let menu = tableView.headerView?.menu else { return }
        menuNeedsUpdate(menu)
        guard let item = menu.items.first(where: {
            ($0.representedObject as? NSTableColumn)?.identifier.rawValue == identifier
        }), let action = item.action, let target = item.target as? NSObject else { return }
        target.perform(action, with: item)
    }

    /// Builds the same native context menu and invokes the same selector used
    /// by the real right-click path. The identity override only makes the
    /// off-screen regression deterministic when XCTest has a current event.
    func interactionProbeInvokeMenuAction(title: String, identity: ProcessIdentity) -> Bool {
        guard let row = rows.firstIndex(where: { $0.identity == identity }),
              let menu = tableView.menu else { return false }
        selectedIdentity = identity
        updateTableSelection(index: row)
        interactionProbeMenuIdentity = identity
        defer { interactionProbeMenuIdentity = nil }
        menuNeedsUpdate(menu)
        guard let item = menu.items.first(where: { $0.title == title }),
              let action = item.action,
              let target = item.target as? NSObject else { return false }
        target.perform(action, with: item)
        return true
    }

    private var effectiveRowCount: Int {
        layoutProbeRowCount ?? rows.count
    }

    private func applyFilterPresentation(for filter: ProcessScopeFilter) {
        guard let cpuColumn = tableView.tableColumns.first(where: { $0.identifier.rawValue == "cpu" }) else { return }
        if filter == .applications {
            cpuColumn.title = "CPU % 合計"
            cpuColumn.headerToolTip = "アプリ本体自身ではなく、子プロセス込みのCPU合計です。\n\(UIFormat.applicationTotalsExplanation)"
        } else {
            cpuColumn.title = "CPU % 自身"
            cpuColumn.headerToolTip = "CPU列は各行のプロセス自身の値です。親のサブツリー小計はセルのヘルプで参考値として表示します。行や子行と加算しません。欠損値は—です。"
        }
        if let nameColumn = tableView.tableColumns.first(where: { $0.identifier.rawValue == "name" }) {
            nameColumn.headerToolTip = filter == .applications
                ? UIFormat.applicationTotalsExplanation
                : "プロセス名。矢印またはReturnでChainの中心へ移動します。"
        }
        let aggregateColumns: [(String, String)] = [
            ("gpu", "GPU時間率"),
            ("footprint", "Footprint"),
            ("resident", "RSS")
        ]
        for (identifier, metric) in aggregateColumns {
            guard let column = tableView.tableColumns.first(where: { $0.identifier.rawValue == identifier }) else { continue }
            column.headerToolTip = filter == .applications
                ? "アプリ本体と観測中の子プロセスを含む\(metric)の小計です。※は一部欠損です。\n\(UIFormat.applicationTotalsExplanation)"
                : "親行は自身と現在観測中の全子孫の小計です。※は一部プロセスで値を取得できない小計です。\n\(UIFormat.subtreeMarkerExplanation)"
        }
    }

    private func configureTable() {
        tableView.delegate = self
        tableView.dataSource = self
        tableView.rowHeight = 27
        tableView.headerView = NSTableHeaderView()
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.gridStyleMask = [.solidHorizontalGridLineMask]
        tableView.intercellSpacing = NSSize(width: 1, height: 0)
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false
        tableView.selectionHighlightStyle = .regular
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        // Native column values are opaque keyed archives. Enabling autosave
        // here would let AppKit decode them before we can reject corrupt,
        // unknown, or extreme values. Explicit JSON is the sole writer; the
        // native keys remain untouched and are decoded below for migration.
        tableView.autosaveTableColumns = false
        tableView.allowsColumnReordering = true
        tableView.setAccessibilityLabel("プロセス一覧")
        tableView.onHoverRow = { [weak self] row, rect in self?.hover(row: row, rect: rect) }
        tableView.onHoverEnd = { [weak self] in self?.onHoverEnd?() }
        tableView.onActivateRow = { [weak self] row in self?.activate(row: row) }
        tableView.target = self
        tableView.doubleAction = #selector(activateClickedRow(_:))

        for definition in columnDefinitions {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(definition.id))
            column.title = definition.title
            column.width = definition.width
            column.minWidth = max(54, definition.width * 0.6)
            switch definition.id {
            case "cpu":
                column.headerToolTip = "CPU列は各行のプロセス自身の値です。親のサブツリー小計はセルのヘルプで参考値として表示します。行や子行と加算しません。欠損値は—です。"
            case "gpu", "footprint", "resident":
                column.headerToolTip = "親行は自身と現在観測中の全子孫の小計です。※は一部プロセスで値を取得できない小計です。\n\(UIFormat.subtreeMarkerExplanation)"
            default:
                break
            }
            if let key = definition.key {
                column.sortDescriptorPrototype = NSSortDescriptor(key: key.rawValue, ascending: true)
            }
            tableView.addTableColumn(column)
        }
        defaultColumnWidths = Dictionary(uniqueKeysWithValues: tableView.tableColumns.map {
            ($0.identifier.rawValue, Double($0.width))
        })
        applyFilterPresentation(for: .all)

        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu
        let headerMenu = NSMenu()
        headerMenu.delegate = self
        tableView.headerView?.menu = headerMenu
        tableScrollView.documentView = tableView
        tableView.translatesAutoresizingMaskIntoConstraints = true
        // The document frame is managed explicitly below so horizontal
        // scrolling remains available when columns exceed the viewport.
        tableView.autoresizingMask = []
        tableView.frame = NSRect(x: 0, y: 0, width: 1, height: 1)
        tableScrollView.hasVerticalScroller = true
        tableScrollView.hasHorizontalScroller = true
        tableScrollView.autohidesScrollers = false
        tableScrollView.borderType = .bezelBorder
        tableScrollView.drawsBackground = true
        tableScrollView.contentView.drawsBackground = true
        tableScrollView.contentView.backgroundColor = ProcessScopeAppearance.textBackground
        tableView.backgroundColor = ProcessScopeAppearance.textBackground
        tableScrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableScrollView)
        emptyStateLabel.alignment = .center
        emptyStateLabel.textColor = ProcessScopeAppearance.caption
        emptyStateLabel.font = NSFont.systemFont(ofSize: 13)
        emptyStateLabel.setAccessibilityLabel("一覧の状態")
        resetFiltersButton.target = self
        resetFiltersButton.action = #selector(resetFilters(_:))
        resetFiltersButton.bezelStyle = .rounded
        resetFiltersButton.setAccessibilityLabel("検索と絞り込みを解除")
        emptyStateStack.orientation = .vertical
        emptyStateStack.alignment = .centerX
        emptyStateStack.spacing = 10
        emptyStateStack.addArrangedSubview(emptyStateLabel)
        emptyStateStack.addArrangedSubview(resetFiltersButton)
        emptyStateStack.translatesAutoresizingMaskIntoConstraints = false
        emptyStateStack.isHidden = true
        view.addSubview(emptyStateStack)
        NSLayoutConstraint.activate([
            tableScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableScrollView.topAnchor.constraint(equalTo: view.topAnchor),
            tableScrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            emptyStateStack.centerXAnchor.constraint(equalTo: tableScrollView.centerXAnchor),
            emptyStateStack.centerYAnchor.constraint(equalTo: tableScrollView.centerYAnchor),
            emptyStateStack.leadingAnchor.constraint(greaterThanOrEqualTo: tableScrollView.leadingAnchor, constant: 24),
            emptyStateStack.trailingAnchor.constraint(lessThanOrEqualTo: tableScrollView.trailingAnchor, constant: -24)
        ])
    }

    private func updateEmptyState(state: ProcessScopeUIState) {
        let emptyState = ProcessListEmptyState.make(
            hasSnapshot: state.snapshot != nil,
            observedCount: state.snapshot?.processes.count ?? 0,
            displayedCount: rows.count,
            query: state.query,
            filter: state.filter
        )
        tableView.usesAlternatingRowBackgroundColors = emptyState.drawsTableChrome
        tableView.gridStyleMask = emptyState.drawsTableChrome ? [.solidHorizontalGridLineMask] : []
        guard emptyState != .hidden else {
            emptyStateStack.isHidden = true
            return
        }
        emptyStateStack.isHidden = false
        switch emptyState {
        case .waiting:
            emptyStateLabel.stringValue = "初回スナップショットを収集中…"
            resetFiltersButton.isHidden = true
        case .noData:
            emptyStateLabel.stringValue = "プロセスデータがありません"
            resetFiltersButton.isHidden = true
        case .noMatches(canReset: true):
            emptyStateLabel.stringValue = "検索・絞り込みに一致するプロセスはありません"
            resetFiltersButton.isHidden = false
        case .noMatches(canReset: false):
            emptyStateLabel.stringValue = "表示できるプロセスがありません"
            resetFiltersButton.isHidden = true
        case .hidden:
            break
        }
    }

    private func applyColumnPreset(for mode: ProcessResourceMode, resetWidths: Bool = false) {
        let widths = resetWidths
            ? [:]
            : Dictionary(uniqueKeysWithValues: tableView.tableColumns.map {
                ($0.identifier.rawValue, Double($0.width))
            })
        _ = applyColumnState(presetColumnState(for: mode, widthOverrides: widths))
    }

    private func currentColumnPersistenceState() -> ProcessListColumnPersistenceState {
        ProcessListColumnPersistenceState(columns: tableView.tableColumns.map { column in
            ProcessListColumnPersistenceState.Column(
                identifier: column.identifier.rawValue,
                width: Double(column.width),
                isHidden: column.isHidden
            )
        })
    }

    @discardableResult
    private func restoreColumnCustomization() -> Bool {
        guard let data = columnPreferencesDefaults.data(forKey: columnPreferencesKey),
              let saved = try? JSONDecoder().decode(ProcessListColumnPersistenceState.self, from: data),
              isValidColumnState(saved) else { return false }
        return applyColumnState(saved)
    }

    private func nativeColumnLayout() -> ProcessListNativeColumnLayout {
        guard usesNativeColumnAutosave else { return .absent }
        for key in [
            "NSTableView Columns v3 \(columnAutosaveName)",
            "NSTableView Columns \(columnAutosaveName)"
        ] {
            guard let value = columnPreferencesDefaults.object(forKey: key) else { continue }
            guard let data = value as? Data,
                  let state = decodeNativeColumnState(data),
                  isValidColumnState(state) else { return .invalid }
            return .valid(state)
        }
        return .absent
    }

    private func decodeNativeColumnState(_ data: Data) -> ProcessListColumnPersistenceState? {
        guard data.count <= ProcessListColumnPersistenceRules.maximumNativeArchiveBytes,
              let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }

        unarchiver.requiresSecureCoding = true
        unarchiver.decodingFailurePolicy = .setErrorAndReturn
        defer { unarchiver.finishDecoding() }

        let allowedClasses: [AnyClass] = [NSArray.self, NSDictionary.self, NSString.self, NSNumber.self]
        guard let rawColumns = unarchiver.decodeObject(
            of: allowedClasses,
            forKey: "Array"
        ) as? NSArray,
              unarchiver.error == nil,
              rawColumns.count == columnDefinitions.count else { return nil }

        let requiredKeys = Set(["Identifier", "Width", "Hidden"])
        var columns: [ProcessListColumnPersistenceState.Column] = []
        columns.reserveCapacity(rawColumns.count)
        for case let rawColumn as NSDictionary in rawColumns {
            let keys = rawColumn.allKeys.compactMap { $0 as? String }
            guard rawColumn.count == requiredKeys.count,
                  Set(keys) == requiredKeys,
                  let identifier = rawColumn["Identifier"] as? String,
                  let width = rawColumn["Width"] as? NSNumber,
                  let hidden = rawColumn["Hidden"] as? NSNumber,
                  hidden.intValue == 0 || hidden.intValue == 1,
                  hidden.doubleValue == Double(hidden.intValue) else { return nil }
            columns.append(ProcessListColumnPersistenceState.Column(
                identifier: identifier,
                width: width.doubleValue,
                isHidden: hidden.boolValue
            ))
        }
        guard unarchiver.error == nil,
              columns.count == rawColumns.count else { return nil }
        return ProcessListColumnPersistenceState(columns: columns)
    }

    @discardableResult
    private func applyColumnState(_ state: ProcessListColumnPersistenceState) -> Bool {
        guard isValidColumnState(state) else { return false }
        let currentIdentifiers = Set(tableView.tableColumns.map { $0.identifier.rawValue })
        let savedIdentifiers = state.columns.map(\.identifier)
        guard Set(savedIdentifiers) == currentIdentifiers else { return false }

        // A hidden NSTableColumn remembers the width it had when hidden. Make
        // every column visible while restoring so AppKit captures the saved
        // width instead of its minimum width when the hidden flags are applied.
        for column in tableView.tableColumns where column.isHidden {
            column.isHidden = false
        }
        for (destination, entry) in state.columns.enumerated() {
            guard let source = tableView.tableColumns.firstIndex(where: {
                $0.identifier.rawValue == entry.identifier
            }) else { return false }
            if source != destination {
                tableView.moveColumn(source, toColumn: destination)
            }
        }
        for entry in state.columns {
            guard let column = tableView.tableColumns.first(where: {
                $0.identifier.rawValue == entry.identifier
            }) else { return false }
            column.width = max(column.minWidth, CGFloat(entry.width))
        }
        for entry in state.columns {
            guard let column = tableView.tableColumns.first(where: {
                $0.identifier.rawValue == entry.identifier
            }) else { return false }
            column.isHidden = entry.isHidden
        }
        updateDocumentFrame()
        return true
    }

    private func persistColumnCustomization() {
        guard userHasCustomizedColumns else { return }
        let state = currentColumnPersistenceState()
        guard isValidColumnState(state),
              let data = try? JSONEncoder().encode(state) else { return }
        columnPreferencesDefaults.set(data, forKey: columnPreferencesKey)
    }

    private func isValidColumnState(_ state: ProcessListColumnPersistenceState) -> Bool {
        let identifiers = state.columns.map(\.identifier)
        let expected = Set(columnDefinitions.map(\.id))
        guard state.columns.count == columnDefinitions.count,
              Set(identifiers) == expected,
              identifiers.count == Set(identifiers).count else { return false }
        return state.columns.allSatisfy { entry in
            entry.width.isFinite
                && entry.width > 0
                && entry.width <= ProcessListColumnPersistenceRules.maximumWidth
                && !(entry.identifier == "name" && entry.isHidden)
        }
    }

    private func initialColumnState(widthOverrides: [String: Double] = [:]) -> ProcessListColumnPersistenceState {
        ProcessListColumnPersistenceState(columns: columnDefinitions.map { definition in
            ProcessListColumnPersistenceState.Column(
                identifier: definition.id,
                width: widthOverrides[definition.id]
                    ?? defaultColumnWidths[definition.id]
                    ?? Double(max(54, definition.width)),
                isHidden: false
            )
        })
    }

    private func presetColumnState(for mode: ProcessResourceMode,
                                   widthOverrides: [String: Double] = [:]) -> ProcessListColumnPersistenceState {
        let orderedVisible = ProcessResourceColumnPreset.listOrder(for: mode)
        let visible = Set(orderedVisible)
        let hidden = columnDefinitions.map(\.id).filter { !visible.contains($0) }
        let ordered = orderedVisible + hidden
        let widths = Dictionary(uniqueKeysWithValues: columnDefinitions.map { definition in
            (definition.id,
             widthOverrides[definition.id]
                ?? defaultColumnWidths[definition.id]
                ?? Double(max(54, definition.width)))
        })
        return ProcessListColumnPersistenceState(columns: ordered.compactMap { identifier in
            guard let width = widths[identifier] else { return nil }
            return ProcessListColumnPersistenceState.Column(
                identifier: identifier,
                width: width,
                isHidden: !visible.contains(identifier)
            )
        })
    }

    private func isKnownNativeDefault(_ state: ProcessListColumnPersistenceState) -> Bool {
        let legacyWidths = ProcessListColumnPersistenceRules.legacyDefaultWidths
        let knownDefaults = [
            initialColumnState(),
            initialColumnState(widthOverrides: legacyWidths)
        ] + ProcessResourceMode.allCases.flatMap { mode in
            [
                presetColumnState(for: mode),
                presetColumnState(for: mode, widthOverrides: legacyWidths)
            ]
        }
        return knownDefaults.contains { columnStatesMatch(state, $0) }
    }

    private func columnStatesMatch(_ lhs: ProcessListColumnPersistenceState,
                                   _ rhs: ProcessListColumnPersistenceState) -> Bool {
        guard lhs.columns.count == rhs.columns.count else { return false }
        return zip(lhs.columns, rhs.columns).allSatisfy { left, right in
            left.identifier == right.identifier
                && left.isHidden == right.isHidden
                && abs(left.width - right.width) <= ProcessListColumnPersistenceRules.defaultMatchTolerance
        }
    }

    private func updateDocumentFrame() {
        let contentSize = tableScrollView.contentView.bounds.size
        let viewport = NSSize(
            width: max(contentSize.width, tableScrollView.bounds.width - 2),
            height: max(contentSize.height, tableScrollView.bounds.height - 2)
        )
        guard viewport.width > 0, viewport.height > 0 else { return }
        let columnsWidth = tableView.tableColumns.reduce(CGFloat(0)) { total, column in
            column.isHidden ? total : total + column.width
        }
        let header = max(24, tableView.headerView?.frame.height ?? 0)
        let size = ProcessScopeLayoutMetrics.tableDocumentSize(
            viewport: viewport,
            columnsWidth: columnsWidth,
            rowCount: effectiveRowCount,
            rowHeight: tableView.rowHeight,
            headerHeight: header
        )
        if abs(tableView.frame.width - size.width) > 0.5 || abs(tableView.frame.height - size.height) > 0.5 {
            // A document view of an NSScrollView must have an explicit,
            // positive frame.  Relying on an NSStackView's transient width
            // can leave the table at zero width while the clip view still
            // shows its scroller.
            tableView.setFrameOrigin(.zero)
            tableView.setFrameSize(size)
        }
        let clipView = tableScrollView.contentView
        var proposedBounds = clipView.bounds
        proposedBounds.origin.x = min(
            max(0, proposedBounds.origin.x),
            max(0, size.width - proposedBounds.width)
        )
        let constrainedBounds = clipView.constrainBoundsRect(proposedBounds)
        if clipView.bounds.origin != constrainedBounds.origin {
            scrollContent(to: constrainedBounds.origin)
        }
    }

    private func revealFirstRowAndLeadingColumn() {
        guard effectiveRowCount > 0 else { return }
        tableView.scrollRowToVisible(0)
        let clipView = tableScrollView.contentView
        var bounds = clipView.bounds
        bounds.origin.x = 0
        let constrainedBounds = clipView.constrainBoundsRect(bounds)
        scrollContent(to: constrainedBounds.origin)
    }

    /// Programmatic clip-view scrolling does not run the scroll-wheel path
    /// that keeps NSTableView's separate header clip horizontally in sync.
    /// Mirror only the native document x-origin; the header owns its y-axis.
    private func scrollContent(to origin: NSPoint) {
        let contentView = tableScrollView.contentView
        contentView.scroll(to: origin)
        if let headerClipView = tableView.headerView?.superview as? NSClipView {
            var headerOrigin = headerClipView.bounds.origin
            headerOrigin.x = contentView.bounds.origin.x
            headerClipView.scroll(to: headerOrigin)
        }
        tableScrollView.reflectScrolledClipView(contentView)
    }

    private func restoreScrollOrigin(_ origin: NSPoint) {
        var proposedBounds = tableScrollView.contentView.bounds
        proposedBounds.origin = origin
        let constrainedBounds = tableScrollView.contentView.constrainBoundsRect(proposedBounds)
        scrollContent(to: constrainedBounds.origin)
    }

    private func updateTableSelection(index: Int) {
        guard tableView.selectedRow != index else { return }
        isUpdatingSelection = true
        tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        isUpdatingSelection = false
    }

    private func restoreSelection(preferred: ProcessIdentity?, state: ProcessScopeUIState) {
        if let preferred,
           let index = rows.firstIndex(where: { $0.identity == preferred }) {
            selectedIdentity = preferred
            updateTableSelection(index: index)
            return
        }
        if let selected = state.detailIdentity ?? state.navigation.selectedIdentity,
           let index = rows.firstIndex(where: { $0.identity == selected }) {
            selectedIdentity = selected
            updateTableSelection(index: index)
            return
        }

        selectedIdentity = nil
        guard tableView.selectedRow >= 0 else { return }
        isUpdatingSelection = true
        tableView.deselectAll(nil)
        isUpdatingSelection = false
    }

    private func reloadVisibleCells() {
        let visibleRows = tableView.rows(in: tableView.visibleRect)
        guard visibleRows.length > 0, visibleRows.location != NSNotFound,
              tableView.numberOfColumns > 0 else { return }
        // reloadData(forRowIndexes:) tears down the visible cell views and
        // makes NSTableView repeat its row/layout bookkeeping.  Stable row
        // identity/order lets us update the already-visible views in place.
        for row in visibleRows.location..<min(NSMaxRange(visibleRows), rows.count) {
            for column in 0..<tableView.numberOfColumns {
                guard let cell = tableView.view(atColumn: column, row: row, makeIfNecessary: false) else { continue }
                configure(cell: cell, tableColumn: tableView.tableColumns[column], item: rows[row])
            }
        }
    }

    private func pruneDisplayCache(using graph: ProcessGraphIndex?) {
        guard let graph, displayCache.count > graph.records.count + 64 else { return }
        let liveIdentities = Set(graph.records.keys)
        displayCache = displayCache.filter { liveIdentities.contains($0.key) }
    }

    private func formattedText(for item: ProcessScopeRow, column identifier: String) -> String {
        var cache = displayCache[item.identity] ?? ProcessListDisplayCacheEntry()
        let text: String
        switch identifier {
        case "cpu":
            let isApplicationTotal = state?.filter == .applications
            let metric = ProcessListCPUDisplayMetric(
                value: isApplicationTotal ? item.aggregate.cpuPercent : item.record.cpuPercent,
                known: isApplicationTotal ? item.aggregate.cpuKnownCount : (item.record.cpuPercent == nil ? 0 : 1),
                total: isApplicationTotal ? item.aggregate.processCount : 1,
                isApplicationTotal: isApplicationTotal
            )
            text = cache.cpu.value(for: metric) { metric in
                metric.isApplicationTotal
                    ? UIFormat.aggregateCPU(metric.value, known: metric.known, total: metric.total)
                    : UIFormat.cpu(metric.value)
            }
        case "gpu":
            let metric = ProcessDisplayedMetric(value: item.aggregate.gpuPercent, known: item.aggregate.gpuKnownCount, total: item.aggregate.processCount)
            text = cache.gpu.value(for: metric) { UIFormat.aggregateGPU($0.value, known: $0.known, total: $0.total) }
        case "gpuTime":
            text = cache.gpuTime.value(for: item.record.gpuTimeNanoseconds, make: UIFormat.gpuTime)
        case "footprint":
            let metric = ProcessDisplayedMetric(value: item.aggregate.footprintBytes, known: item.aggregate.footprintKnownCount, total: item.aggregate.processCount)
            text = cache.footprint.value(for: metric) { UIFormat.aggregateMemory($0.value, known: $0.known, total: $0.total) }
        case "resident":
            let metric = ProcessDisplayedMetric(value: item.aggregate.residentBytes, known: item.aggregate.residentKnownCount, total: item.aggregate.processCount)
            text = cache.resident.value(for: metric) { UIFormat.aggregateMemory($0.value, known: $0.known, total: $0.total) }
        case "pid":
            text = cache.pid.value(for: item.record.pid, make: UIFormat.pid)
        case "parent":
            let parent = ProcessListParentValue(
                display: item.parentDisplay
            )
            text = cache.parent.value(for: parent) { parent in
                parent.display.text
            }
        case "uptime":
            text = cache.uptime.value(for: item.uptime, make: UIFormat.duration)
        case "children":
            text = cache.children.value(for: item.childCount, make: UIFormat.integer)
        case "start":
            text = cache.start.value(for: item.record.startDate, make: UIFormat.date)
        case "executable":
            text = cache.executable.value(for: item.record.executablePath) { $0 ?? UIFormat.missing }
        case "command":
            text = cache.command.value(for: item.record.commandLine) { $0 ?? UIFormat.missing }
        default:
            text = UIFormat.missing
        }
        displayCache[item.identity] = cache
        return text
    }

    private func rowContext(for state: ProcessScopeUIState) -> ProcessListRowContext {
        ProcessListRowContext(
            query: state.query.trimmingCharacters(in: .whitespacesAndNewlines),
            filter: state.filter.rawValue,
            resourceMode: state.resourceMode.rawValue,
            applicationPIDs: state.applicationPIDs.sorted(),
            applicationIconGeneration: state.applicationIconGeneration,
            excludesOwnProcess: state.excludesOwnProcess,
            pinned: state.pinned,
            sortKey: sortKey.rawValue,
            sortAscending: sortAscending
        )
    }

    private func makeRows(state: ProcessScopeUIState) -> [ProcessScopeRow] {
        var result = state.rows()
        let query = state.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty { result = result.filter { $0.matches(query) } }

        result = result.filter { state.includes($0) }

        return sortedRows(result)
    }

    private func sortedRows(_ rows: [ProcessScopeRow]) -> [ProcessScopeRow] {
        let signatures = Dictionary(uniqueKeysWithValues: rows.map { ($0.identity, sortSignature(for: $0)) })
        let canReuseOrder = lastSortKey == sortKey
            && lastSortAscending == sortAscending
            && lastSortIdentityOrder.count == rows.count
            && lastSortIdentityOrder.allSatisfy { signatures[$0] != nil }
            && rows.allSatisfy { lastSortSignatures[$0.identity] == signatures[$0.identity] }

        if canReuseOrder {
            let rowsByIdentity = Dictionary(uniqueKeysWithValues: rows.map { ($0.identity, $0) })
            return lastSortIdentityOrder.compactMap { rowsByIdentity[$0] }
        }

        let sorted = rows.sorted(by: compare)
        lastSortKey = sortKey
        lastSortAscending = sortAscending
        lastSortIdentityOrder = sorted.map(\.identity)
        lastSortSignatures = Dictionary(uniqueKeysWithValues: sorted.map {
            ($0.identity, signatures[$0.identity]!)
        })
        return sorted
    }

    private func sortSignature(for row: ProcessScopeRow) -> ProcessListSortSignature {
        switch sortKey {
        case .name:
            return .text(row.record.name)
        case .cpu:
            return .optionalDouble(state?.filter == .applications ? row.aggregate.cpuPercent : row.record.cpuPercent)
        case .gpu:
            return .optionalDouble(row.aggregate.gpuPercent)
        case .gpuTime:
            return .optionalUInt64(row.record.gpuTimeNanoseconds)
        case .footprint:
            return .optionalUInt64(row.aggregate.footprintBytes)
        case .resident:
            return .optionalUInt64(row.aggregate.residentBytes)
        case .pid:
            return .integer(Int64(row.record.pid))
        case .parent:
            return .text(row.parentDisplay.text)
        case .user:
            return .text(row.record.user)
        case .start:
            return .date(row.record.startDate)
        case .status:
            return .text(row.record.status)
        case .uptime:
            return .interval(row.uptime)
        case .children:
            return .integer(Int64(row.childCount))
        case .executable:
            return .text(row.record.executablePath ?? "")
        case .command:
            return .text(row.record.commandLine ?? "")
        }
    }

    private func metric<T: BinaryInteger>(_ value: T?) -> Double {
        guard let value else { return -.greatestFiniteMagnitude }
        return Double(value)
    }

    private func metric(_ value: Double?) -> Double {
        value ?? -.greatestFiniteMagnitude
    }

    private func compare(_ lhs: ProcessScopeRow, _ rhs: ProcessScopeRow) -> Bool {
        let result: ComparisonResult
        switch sortKey {
        case .name: result = lhs.record.name.localizedStandardCompare(rhs.record.name)
        case .cpu:
            result = state?.filter == .applications
                ? compareOptional(lhs.aggregate.cpuPercent, rhs.aggregate.cpuPercent)
                : compareOptional(lhs.record.cpuPercent, rhs.record.cpuPercent)
        case .gpu: result = ProcessResourceSortPolicy.gpuComparison(lhs.aggregate.gpuPercent, rhs.aggregate.gpuPercent)
        case .gpuTime: result = compareOptional(lhs.record.gpuTimeNanoseconds, rhs.record.gpuTimeNanoseconds)
        case .footprint: result = compareOptional(lhs.aggregate.footprintBytes, rhs.aggregate.footprintBytes)
        case .resident: result = compareOptional(lhs.aggregate.residentBytes, rhs.aggregate.residentBytes)
        case .pid: result = compareValues(lhs.record.pid, rhs.record.pid)
        case .parent: result = lhs.parentDisplay.text.localizedStandardCompare(rhs.parentDisplay.text)
        case .user: result = lhs.record.user.localizedStandardCompare(rhs.record.user)
        case .start: result = lhs.record.startDate.compare(rhs.record.startDate)
        case .status: result = lhs.record.status.localizedStandardCompare(rhs.record.status)
        case .uptime: result = compareValues(lhs.uptime, rhs.uptime)
        case .children: result = compareValues(lhs.childCount, rhs.childCount)
        case .executable: result = (lhs.record.executablePath ?? "").localizedStandardCompare(rhs.record.executablePath ?? "")
        case .command: result = (lhs.record.commandLine ?? "").localizedStandardCompare(rhs.record.commandLine ?? "")
        }
        if result == .orderedSame {
            if lhs.identity.pid == rhs.identity.pid {
                return lhs.identity.startMicroseconds < rhs.identity.startMicroseconds
            }
            return lhs.identity.pid < rhs.identity.pid
        }
        return sortAscending ? result == .orderedAscending : result == .orderedDescending
    }

    private func compareValues<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
        lhs == rhs ? .orderedSame : (lhs < rhs ? .orderedAscending : .orderedDescending)
    }

    private func compareOptional<T: Comparable>(_ lhs: T?, _ rhs: T?) -> ComparisonResult {
        switch (lhs, rhs) {
        case let (left?, right?): return compareValues(left, right)
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedAscending
        case (_, nil): return .orderedDescending
        }
    }

    // MARK: NSTableViewDataSource/Delegate

    func numberOfRows(in tableView: NSTableView) -> Int { effectiveRowCount }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, rows.indices.contains(row) else { return nil }
        let item = rows[row]
        let identifier = tableColumn.identifier.rawValue
        if identifier == "name" {
            let cell = (tableView.makeView(withIdentifier: tableColumn.identifier, owner: self) as? ProcessArrowCellView)
                ?? ProcessArrowCellView(frame: .zero)
            cell.identifier = tableColumn.identifier
            configure(cell: cell, tableColumn: tableColumn, item: item)
            return cell
        }
        if identifier == "pin" {
            let cell = (tableView.makeView(withIdentifier: tableColumn.identifier, owner: self) as? ProcessPinCellView)
                ?? ProcessPinCellView(frame: .zero)
            cell.identifier = tableColumn.identifier
            configure(cell: cell, tableColumn: tableColumn, item: item)
            return cell
        }

        let cell = (tableView.makeView(withIdentifier: tableColumn.identifier, owner: self) as? ProcessTableCellView)
            ?? ProcessTableCellView(frame: .zero)
        cell.identifier = tableColumn.identifier
        configure(cell: cell, tableColumn: tableColumn, item: item)
        return cell
    }

    private func configure(cell: NSView, tableColumn: NSTableColumn, item: ProcessScopeRow) {
        let identifier = tableColumn.identifier.rawValue
        if let cell = cell as? ProcessArrowCellView, identifier == "name" {
            let isApplicationFilter = state?.filter == .applications
            let name = ProcessListNamePresentation.text(
                name: item.record.name,
                hasSubtreeTotal: item.hasSubtreeTotal,
                showsSubtreeTotalMarker: isApplicationFilter || (state?.resourceMode ?? resourceMode) != .cpu
            )
            let icon = state.flatMap { state in
                state.applicationBundleURL(for: item.identity).flatMap(applicationIconProvider.icon)
            }
            let help = isApplicationFilter
                ? UIFormat.applicationTotalHelp(
                    own: UIFormat.cpu(item.record.cpuPercent),
                    total: UIFormat.aggregateCPU(item.aggregate.cpuPercent, known: item.aggregate.cpuKnownCount, total: item.aggregate.processCount),
                    known: item.aggregate.cpuKnownCount,
                    members: item.aggregate.processCount
                )
                : nil
            cell.configure(name: name, icon: icon, identity: item.identity, help: help) { [weak self] in
                self?.onFocus?(item.identity)
            }
            return
        }
        if let cell = cell as? ProcessPinCellView, identifier == "pin" {
            cell.configure(pinned: item.isPinned, identity: item.identity) { [weak self] in
                self?.onTogglePin?(item.identity)
            }
            return
        }
        guard let cell = cell as? ProcessTableCellView else { return }
        let isApplicationFilter = state?.filter == .applications
        switch identifier {
        case "cpu":
            cell.configure(text: formattedText(for: item, column: identifier), alignment: .right, truncatesMiddle: true,
                           help: isApplicationFilter
                           ? UIFormat.applicationTotalHelp(own: UIFormat.cpu(item.record.cpuPercent), total: UIFormat.aggregateCPU(item.aggregate.cpuPercent, known: item.aggregate.cpuKnownCount, total: item.aggregate.processCount), known: item.aggregate.cpuKnownCount, members: item.aggregate.processCount)
                           : UIFormat.cpuHelp(own: UIFormat.cpu(item.record.cpuPercent), total: UIFormat.aggregateCPU(item.aggregate.cpuPercent, known: item.aggregate.cpuKnownCount, total: item.aggregate.processCount), known: item.aggregate.cpuKnownCount, members: item.aggregate.processCount))
        case "gpu":
            cell.configure(text: formattedText(for: item, column: identifier), alignment: .right, truncatesMiddle: true,
                           help: isApplicationFilter
                           ? UIFormat.applicationAggregateHelp(metric: "GPU時間率", own: UIFormat.gpu(item.record.gpuPercent), total: UIFormat.gpu(item.aggregate.gpuPercent), known: item.aggregate.gpuKnownCount, members: item.aggregate.processCount)
                           : UIFormat.aggregateHelp(metric: "GPU時間率", own: UIFormat.gpu(item.record.gpuPercent), total: UIFormat.gpu(item.aggregate.gpuPercent), known: item.aggregate.gpuKnownCount, members: item.aggregate.processCount))
        case "gpuTime":
            cell.configure(text: formattedText(for: item, column: identifier), alignment: .right)
        case "footprint":
            cell.configure(text: formattedText(for: item, column: identifier), alignment: .right, truncatesMiddle: true,
                           help: isApplicationFilter
                           ? UIFormat.applicationAggregateHelp(metric: "Footprint", own: UIFormat.memory(item.record.footprintBytes), total: UIFormat.memory(item.aggregate.footprintBytes), known: item.aggregate.footprintKnownCount, members: item.aggregate.processCount)
                           : UIFormat.aggregateHelp(metric: "Footprint", own: UIFormat.memory(item.record.footprintBytes), total: UIFormat.memory(item.aggregate.footprintBytes), known: item.aggregate.footprintKnownCount, members: item.aggregate.processCount))
        case "resident":
            cell.configure(text: formattedText(for: item, column: identifier), alignment: .right, truncatesMiddle: true,
                           help: isApplicationFilter
                           ? UIFormat.applicationAggregateHelp(metric: "RSS", own: UIFormat.memory(item.record.residentBytes), total: UIFormat.memory(item.aggregate.residentBytes), known: item.aggregate.residentKnownCount, members: item.aggregate.processCount)
                           : UIFormat.aggregateHelp(metric: "RSS", own: UIFormat.memory(item.record.residentBytes), total: UIFormat.memory(item.aggregate.residentBytes), known: item.aggregate.residentKnownCount, members: item.aggregate.processCount))
        case "pid": cell.configure(text: formattedText(for: item, column: identifier), alignment: .right)
        case "parent": cell.configure(text: formattedText(for: item, column: identifier))
        case "status": cell.configure(text: item.record.status)
        case "uptime": cell.configure(text: formattedText(for: item, column: identifier), alignment: .right)
        case "children": cell.configure(text: formattedText(for: item, column: identifier), alignment: .right)
        case "user": cell.configure(text: item.record.user)
        case "start": cell.configure(text: formattedText(for: item, column: identifier))
        case "executable": cell.configure(text: formattedText(for: item, column: identifier), truncatesMiddle: true)
        case "command": cell.configure(text: formattedText(for: item, column: identifier), truncatesMiddle: true)
        default: cell.configure(text: UIFormat.missing)
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdatingSelection else { return }
        let row = tableView.selectedRow
        guard rows.indices.contains(row) else {
            selectedIdentity = nil
            return
        }
        selectedIdentity = rows[row].identity
        onSelect?(rows[row].identity)
    }

    private func activate(row: Int) {
        guard let identity = ProcessRowActionTarget.identity(at: row, in: rows.map(\.identity)) else { return }
        onFocus?(identity)
    }

    @objc private func activateClickedRow(_ sender: NSTableView) {
        activate(row: sender.clickedRow)
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !isApplyingResourceMode else { return }
        guard let descriptor = tableView.sortDescriptors.first,
              let key = descriptor.key,
              let next = ProcessListSortKey(rawValue: key) else { return }
        sortKey = next
        sortAscending = descriptor.ascending
        guard let state else { return }

        let preservedSelection = selectedIdentity
        let previousRowCount = appliedRowIdentities.count
        let nextRows = makeRows(state: state)
        let nextIdentities = nextRows.map(\.identity)
        let refresh = ProcessListRefreshDecision.make(
            hasAppliedRows: hasAppliedRows,
            oldIdentityOrder: appliedRowIdentities,
            newIdentityOrder: nextIdentities,
            snapshotChanged: false,
            pinStateChanged: false
        )
        rows = nextRows
        appliedRowIdentities = nextIdentities
        lastRowContext = rowContext(for: state)
        pruneDisplayCache(using: state.graph)

        switch refresh {
        case .reloadAll:
            tableView.reloadData()
            if !hasAppliedRows || previousRowCount != nextIdentities.count {
                updateDocumentFrame()
            }
        case .reloadVisible:
            reloadVisibleCells()
        case .keep:
            break
        }
        hasAppliedRows = true
        restoreSelection(preferred: preservedSelection, state: state)
        revealFirstRowAndLeadingColumn()
    }

    // MARK: Context menu / columns

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu === tableView.headerView?.menu {
            for column in tableView.tableColumns where !column.identifier.rawValue.isEmpty {
                let item = NSMenuItem(title: column.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = column
                item.state = column.isHidden ? .off : .on
                item.isEnabled = column.identifier.rawValue != "name"
                menu.addItem(item)
            }
            return
        }
        guard let row = rowAtMenuLocation(), rows.indices.contains(row) else { return }
        let item = rows[row]
        let chain = NSMenuItem(title: "チェーンで表示", action: #selector(showInChain(_:)), keyEquivalent: "")
        chain.target = self
        chain.representedObject = item.identity
        menu.addItem(chain)
        let history = NSMenuItem(title: "履歴を見る", action: #selector(showHistory(_:)), keyEquivalent: "")
        history.target = self
        history.representedObject = item.identity
        menu.addItem(history)
        let details = NSMenuItem(title: "詳細を表示", action: #selector(showDetails(_:)), keyEquivalent: "")
        details.target = self
        details.representedObject = item.identity
        menu.addItem(details)
        menu.addItem(NSMenuItem.separator())
        let copyName = NSMenuItem(title: "名前をコピー", action: #selector(copyName(_:)), keyEquivalent: "")
        copyName.target = self
        copyName.representedObject = item.identity
        menu.addItem(copyName)
        let copyPID = NSMenuItem(title: "PIDをコピー", action: #selector(copyPID(_:)), keyEquivalent: "")
        copyPID.target = self
        copyPID.representedObject = item.identity
        menu.addItem(copyPID)
        let copyPath = NSMenuItem(title: "パスをコピー", action: #selector(copyPath(_:)), keyEquivalent: "")
        copyPath.target = self
        copyPath.representedObject = item.identity
        menu.addItem(copyPath)
        menu.addItem(NSMenuItem.separator())
        let pin = NSMenuItem(title: item.isPinned ? "ピン留めを解除" : "ピン留め", action: #selector(togglePin(_:)), keyEquivalent: "")
        pin.target = self
        pin.representedObject = item.identity
        menu.addItem(pin)
        let finder = NSMenuItem(title: "Finderで表示", action: #selector(showInFinder(_:)), keyEquivalent: "")
        finder.target = self
        finder.representedObject = item.identity
        finder.isEnabled = item.record.executablePath != nil
        menu.addItem(finder)
    }

    private func rowAtMenuLocation() -> Int? {
        if let identity = interactionProbeMenuIdentity {
            return rows.firstIndex(where: { $0.identity == identity })
        }
        guard let event = NSApp.currentEvent else { return tableView.selectedRow >= 0 ? tableView.selectedRow : nil }
        let point = tableView.convert(event.locationInWindow, from: nil)
        return tableView.row(at: point)
    }

    private func identityFrom(_ sender: NSMenuItem) -> ProcessIdentity? {
        sender.representedObject as? ProcessIdentity
    }

    @objc private func toggleColumn(_ sender: NSMenuItem) {
        guard let column = sender.representedObject as? NSTableColumn,
              column.identifier.rawValue != "name" else { return }
        userHasCustomizedColumns = true
        column.isHidden.toggle()
        persistColumnCustomization()
    }

    func tableViewColumnDidMove(_ notification: Notification) {
        if isUserColumnEvent {
            userHasCustomizedColumns = true
            persistColumnCustomization()
        }
    }

    func tableViewColumnDidResize(_ notification: Notification) {
        if isUserColumnEvent {
            userHasCustomizedColumns = true
            persistColumnCustomization()
        }
    }

    private var isUserColumnEvent: Bool {
        // Presets are bracketed by isApplyingResourceMode. Once initial
        // setup is complete, a column delegate notification is a user
        // header operation even when a test or AppKit delivers no current
        // NSEvent object.
        hasCompletedInitialColumnSetup && !isApplyingResourceMode
    }

    @objc private func copyName(_ sender: NSMenuItem) {
        guard let id = identityFrom(sender), let row = rows.first(where: { $0.identity == id }) else { return }
        onCopy?(row.record, row.record.name)
    }

    @objc private func copyPID(_ sender: NSMenuItem) {
        guard let id = identityFrom(sender), let row = rows.first(where: { $0.identity == id }) else { return }
        onCopy?(row.record, UIFormat.pid(row.record.pid))
    }

    @objc private func copyPath(_ sender: NSMenuItem) {
        guard let id = identityFrom(sender), let row = rows.first(where: { $0.identity == id }) else { return }
        onCopy?(row.record, row.record.executablePath ?? "")
    }

    @objc private func togglePin(_ sender: NSMenuItem) {
        if let identity = identityFrom(sender) { onTogglePin?(identity) }
    }

    @objc private func showInFinder(_ sender: NSMenuItem) {
        guard let id = identityFrom(sender), let row = rows.first(where: { $0.identity == id }) else { return }
        onShowInFinder?(row.record)
    }

    @objc private func showInChain(_ sender: NSMenuItem) {
        if let identity = identityFrom(sender) { onFocus?(identity) }
    }

    @objc private func showHistory(_ sender: NSMenuItem) {
        if let identity = identityFrom(sender) { onShowHistory?(identity) }
    }

    @objc private func showDetails(_ sender: NSMenuItem) {
        if let identity = identityFrom(sender) { onShowDetails?(identity) }
    }

    @objc private func resetFilters(_ sender: NSButton) {
        onResetFilters?()
    }

    private func hover(row: Int, rect: NSRect) {
        guard rows.indices.contains(row) else { onHoverEnd?(); return }
        let item = rows[row]
        onHover?(item.identity, rect, tableView)
    }
}
