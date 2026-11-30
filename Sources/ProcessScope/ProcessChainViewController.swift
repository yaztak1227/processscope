import AppKit
import ProcessCore

private final class ProcessBreadcrumbButton: NSButton {
    var identity: ProcessIdentity?
}

private final class ProcessChainNode: NSObject {
    let record: ProcessRecord
    let aggregate: ProcessAggregate
    let parent: ProcessRecord?
    let childCount: Int
    let hasChildren: Bool
    let snapshotDate: Date
    var children: [ProcessChainNode] = []
    var childrenLoaded = false

    init(record: ProcessRecord,
         aggregate: ProcessAggregate,
         parent: ProcessRecord?,
         childCount: Int,
         hasChildren: Bool,
         snapshotDate: Date) {
        self.record = record
        self.aggregate = aggregate
        self.parent = parent
        self.childCount = childCount
        self.hasChildren = hasChildren
        self.snapshotDate = snapshotDate
    }

    var identity: ProcessIdentity { record.identity }
}

final class ProcessChainViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
    typealias IdentityHandler = (ProcessIdentity) -> Void
    typealias VoidHandler = () -> Void

    var onFocus: IdentityHandler?
    var onSelect: IdentityHandler?
    var onHover: ((ProcessIdentity, NSRect, NSView) -> Void)?
    var onHoverEnd: VoidHandler?

    /// Replaced by the window controller so list and Chain share the same
    /// bundleURL cache.  The default keeps isolated probes self-contained.
    var applicationIconProvider = ProcessApplicationIconProvider()

    private let breadcrumbScrollView = NSScrollView()
    private let breadcrumbStack = NSStackView()
    private let targetHeader = NSView()
    private let navigationHost = NSView()
    private let targetLabel = NSTextField(labelWithString: "")
    private let summaryLabel = NSTextField(labelWithString: "")
    private let outlineScrollView = NSScrollView()
    private let outlineView = ProcessHoverOutlineView()
    private var rootNode: ProcessChainNode?
    private var nodesByIdentity: [ProcessIdentity: ProcessChainNode] = [:]
    private var expandedIdentities = Set<ProcessIdentity>()
    private var state: ProcessScopeUIState?
    private var graph: ProcessGraphIndex?
    private var snapshotDate: Date?
    private var appliedResourceMode: ProcessResourceMode?

    override func loadView() {
        view = NSView()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        configureView()
        applyAppearance(view.effectiveAppearance)
    }

    func update(snapshot: ProcessSnapshot?, graph: ProcessGraphIndex?, state: ProcessScopeUIState) {
        self.state = state
        self.graph = graph
        snapshotDate = snapshot?.timestamp
        if appliedResourceMode != state.resourceMode {
            applyColumnOrder(for: state.resourceMode)
            appliedResourceMode = state.resourceMode
        }
        rebuildBreadcrumbs()

        guard let graph,
              let focus = state.navigation.selectedIdentity,
              let record = graph.record(for: focus),
              !ProcessScopeDisplayPolicy.isGenuineSystemLaunchd(record) else {
            rootNode = nil
            nodesByIdentity.removeAll(keepingCapacity: true)
            targetLabel.stringValue = "対象プロセスを選択してください"
            summaryLabel.stringValue = ""
            summaryLabel.toolTip = nil
            summaryLabel.setAccessibilityValue("")
            targetLabel.toolTip = graph == nil
                ? "初回スナップショットを収集中…"
                : "表示対象のプロセスを選択してください。"
            targetLabel.setAccessibilityHelp(targetLabel.toolTip ?? "")
            outlineView.reloadData()
            return
        }

        let previousRootIdentity = rootNode?.identity
        let isNewCenter = previousRootIdentity != focus
        let preservedScrollOrigin = isNewCenter ? nil : navigationScrollOrigin()
        targetLabel.stringValue = "対象: \(record.name)  (PID \(UIFormat.pid(record.pid)))"
        let aggregate = state.aggregate(for: record.identity)
        let ownCPU = UIFormat.cpu(record.cpuPercent)
        let ownGPU = UIFormat.gpu(record.gpuPercent)
        let ownFootprint = UIFormat.memory(record.footprintBytes)
        let ownRSS = UIFormat.memory(record.residentBytes)
        let totalCPU = UIFormat.aggregateCPU(aggregate.cpuPercent, known: aggregate.cpuKnownCount, total: aggregate.processCount)
        let totalGPU = UIFormat.aggregateGPU(aggregate.gpuPercent, known: aggregate.gpuKnownCount, total: aggregate.processCount)
        let totalFootprint = UIFormat.aggregateMemory(aggregate.footprintBytes, known: aggregate.footprintKnownCount, total: aggregate.processCount)
        let totalRSS = UIFormat.aggregateMemory(aggregate.residentBytes, known: aggregate.residentKnownCount, total: aggregate.processCount)
        let summary = UIFormat.chainSummaryText(
            ownCPU: ownCPU,
            ownGPU: ownGPU,
            ownFootprint: ownFootprint,
            ownRSS: ownRSS,
            totalCPU: totalCPU,
            totalGPU: totalGPU,
            totalFootprint: totalFootprint,
            totalRSS: totalRSS,
            members: aggregate.processCount
        )
        let summaryHelp = UIFormat.chainSummaryHelp(
            ownCPU: ownCPU,
            ownGPU: ownGPU,
            ownFootprint: ownFootprint,
            ownRSS: ownRSS,
            totalCPU: totalCPU,
            totalGPU: totalGPU,
            totalFootprint: totalFootprint,
            totalRSS: totalRSS,
            members: aggregate.processCount
        )
        summaryLabel.stringValue = summary
        summaryLabel.toolTip = summaryHelp
        summaryLabel.setAccessibilityValue(summary)
        targetLabel.toolTip = "\(summaryHelp)\n名前横の → またはReturnで対象を移動。左の三角で枝を開閉します。"
        targetLabel.setAccessibilityHelp(targetLabel.toolTip ?? "")
        nodesByIdentity.removeAll(keepingCapacity: true)
        expandedIdentities.insert(focus)
        rootNode = makeNode(record: record, graph: graph, snapshotDate: snapshot?.timestamp ?? Date())
        outlineView.reloadData()
        restoreExpandedItems()
        if isNewCenter {
            revealFirstRowAndLeadingColumn()
        } else if let preservedScrollOrigin {
            restoreScrollOrigin(preservedScrollOrigin)
        }
    }

    func invalidateHover() {
        onHoverEnd?()
    }

    func interactionProbeIsExpanded(_ identity: ProcessIdentity) -> Bool {
        expandedIdentities.contains(identity)
    }

    func interactionProbeSummary() -> (text: String, help: String?, frame: NSRect, requiredSize: NSSize, isFullyVisible: Bool) {
        view.layoutSubtreeIfNeeded()
        let constrainedWidth = max(1, summaryLabel.bounds.width)
        let requiredRect = summaryLabel.attributedStringValue.boundingRect(
            with: NSSize(width: constrainedWidth, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let requiredSize = requiredRect.integral.size
        let isFullyVisible = requiredSize.width <= summaryLabel.bounds.width + 0.5
            && requiredSize.height <= summaryLabel.bounds.height + 0.5
        return (summaryLabel.stringValue, summaryLabel.toolTip, summaryLabel.frame, requiredSize, isFullyVisible)
    }

    func footerNodeCount() -> Int {
        outlineView.numberOfRows
    }

    /// Hosts the shared target navigation controls beside the chain target
    /// heading. The list deliberately has no permanent navigation row; its
    /// menu and keyboard shortcuts remain available there.
    func installNavigationStack(_ navigationView: NSView) {
        guard navigationView.superview !== navigationHost else { return }
        navigationView.removeFromSuperview()
        navigationHost.subviews.forEach { $0.removeFromSuperview() }
        navigationView.translatesAutoresizingMaskIntoConstraints = false
        navigationHost.addSubview(navigationView)
        NSLayoutConstraint.activate([
            navigationView.leadingAnchor.constraint(equalTo: navigationHost.leadingAnchor),
            navigationView.trailingAnchor.constraint(equalTo: navigationHost.trailingAnchor),
            navigationView.topAnchor.constraint(equalTo: navigationHost.topAnchor),
            navigationView.bottomAnchor.constraint(equalTo: navigationHost.bottomAnchor)
        ])
    }

    func navigationExpandedIdentities() -> Set<ProcessIdentity> {
        expandedIdentities
    }

    func navigationScrollOrigin() -> NSPoint {
        outlineScrollView.contentView.bounds.origin
    }

    func restoreNavigationContext(expandedIdentities: Set<ProcessIdentity>, scrollOrigin: NSPoint) {
        self.expandedIdentities = expandedIdentities.filter { identity in
            guard let graph,
                  let record = graph.record(for: identity) else { return false }
            return !ProcessScopeDisplayPolicy.isGenuineSystemLaunchd(record)
        }
        if rootNode != nil {
            outlineView.reloadData()
            restoreExpandedItems()
        }
        restoreScrollOrigin(scrollOrigin)
    }

    func applyAppearance(_ appearance: NSAppearance) {
        let dataBackground = ProcessScopeAppearance.resolvedColor(ProcessScopeAppearance.textBackground, for: appearance)
        breadcrumbScrollView.backgroundColor = dataBackground
        breadcrumbScrollView.contentView.backgroundColor = dataBackground
        outlineScrollView.backgroundColor = dataBackground
        outlineScrollView.contentView.backgroundColor = dataBackground
        outlineView.backgroundColor = dataBackground
        targetLabel.textColor = ProcessScopeAppearance.label
        summaryLabel.textColor = ProcessScopeAppearance.secondaryLabel
        for subview in breadcrumbStack.arrangedSubviews {
            if let label = subview as? NSTextField {
                label.textColor = ProcessScopeAppearance.secondaryLabel
            } else if let button = subview as? NSButton {
                button.contentTintColor = ProcessScopeAppearance.label
            }
        }
        outlineView.needsDisplay = true
    }

    func layoutProbeValues() -> (clipWidth: CGFloat,
                                 clipHeight: CGFloat,
                                 tableWidth: CGFloat,
                                 tableHeight: CGFloat,
                                 visibleRows: Int,
                                 rowCount: Int) {
        let visibleRows = outlineView.rows(in: outlineView.visibleRect)
        return (
            outlineScrollView.contentView.bounds.width,
            outlineScrollView.contentView.bounds.height,
            outlineView.frame.width,
            outlineView.frame.height,
            visibleRows.length,
            outlineView.numberOfRows
        )
    }

    func interactionProbeCell(identity: ProcessIdentity, column identifier: String) -> (text: String, help: String?)? {
        guard let node = nodesByIdentity[identity] else { return nil }
        if outlineView.row(forItem: node) < 0, let rootNode {
            ensureChildren(for: rootNode)
            outlineView.expandItem(rootNode)
        }
        let row = outlineView.row(forItem: node)
        guard row >= 0,
              let column = outlineView.tableColumns.firstIndex(where: { $0.identifier.rawValue == identifier }),
              let cell = outlineView.view(atColumn: column, row: row, makeIfNecessary: true) else { return nil }
        return (cell.subviews.compactMap { $0 as? NSTextField }.first?.stringValue ?? "", cell.toolTip)
    }

    func interactionProbeSetExpanded(_ expanded: Bool, identity: ProcessIdentity) {
        guard let node = nodesByIdentity[identity] else { return }
        if expanded { ensureChildren(for: node); outlineView.expandItem(node) }
        else { outlineView.collapseItem(node) }
    }

    /// AppKit-backed interaction hooks used by the chain navigation regression
    /// test. These exercise the real outline activation and clip view without
    /// starting sampling or synthesizing a second snapshot.
    func interactionProbeScroll(to origin: NSPoint) {
        restoreScrollOrigin(origin)
    }

    func interactionProbeActivate(identity: ProcessIdentity) {
        guard let node = nodesByIdentity[identity] else { return }
        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return }
        activate(row: row)
    }

    func interactionProbeNavigationValues() -> (origin: NSPoint,
                                                rowCount: Int,
                                                nameHeaderVisible: Bool,
                                                nameCellVisible: Bool) {
        settleOutlineLayout()
        let contentView = outlineScrollView.contentView
        let clipBounds = contentView.bounds
        let nameColumn = outlineView.column(withIdentifier: NSUserInterfaceItemIdentifier("name"))
        let cellVisible: Bool = {
            guard nameColumn >= 0 else { return false }
            let rect = outlineView.convert(outlineView.rect(ofColumn: nameColumn), to: contentView)
            return !rect.intersection(clipBounds).isEmpty
        }()
        let headerVisible: Bool = {
            guard nameColumn >= 0,
                  let headerView = outlineView.headerView,
                  let headerClipView = headerView.superview else { return false }
            let rect = headerView.headerRect(ofColumn: nameColumn)
            let converted = headerView.convert(rect, to: headerClipView)
            return !converted.intersection(headerClipView.bounds).isEmpty
        }()
        return (contentView.bounds.origin, outlineView.numberOfRows, headerVisible, cellVisible)
    }

    private func configureView() {
        targetLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        targetLabel.lineBreakMode = .byTruncatingMiddle
        targetLabel.translatesAutoresizingMaskIntoConstraints = false
        summaryLabel.font = NSFont.systemFont(ofSize: 10)
        summaryLabel.textColor = ProcessScopeAppearance.secondaryLabel
        summaryLabel.lineBreakMode = .byWordWrapping
        summaryLabel.maximumNumberOfLines = 2
        summaryLabel.cell?.usesSingleLineMode = false
        summaryLabel.cell?.wraps = true
        summaryLabel.cell?.truncatesLastVisibleLine = false
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false
        targetHeader.translatesAutoresizingMaskIntoConstraints = false
        navigationHost.translatesAutoresizingMaskIntoConstraints = false
        navigationHost.setAccessibilityRole(.group)
        navigationHost.setAccessibilityLabel("対象ナビゲーション")

        breadcrumbStack.orientation = .horizontal
        breadcrumbStack.spacing = 2
        breadcrumbStack.alignment = .centerY
        breadcrumbStack.translatesAutoresizingMaskIntoConstraints = false
        breadcrumbScrollView.documentView = breadcrumbStack
        breadcrumbScrollView.hasHorizontalScroller = true
        breadcrumbScrollView.hasVerticalScroller = false
        breadcrumbScrollView.autohidesScrollers = true
        breadcrumbScrollView.borderType = .bezelBorder
        breadcrumbScrollView.translatesAutoresizingMaskIntoConstraints = false

        outlineView.delegate = self
        outlineView.dataSource = self
        outlineView.headerView = NSTableHeaderView()
        outlineView.rowHeight = 28
        outlineView.usesAlternatingRowBackgroundColors = true
        outlineView.selectionHighlightStyle = .regular
        outlineView.autosaveTableColumns = true
        outlineView.autosaveName = "ProcessScope.ProcessChain"
        outlineView.setAccessibilityLabel("プロセスチェーン")
        outlineView.onHoverRow = { [weak self] row, rect in self?.hover(row: row, rect: rect) }
        outlineView.onHoverEnd = { [weak self] in self?.onHoverEnd?() }
        outlineView.onActivateRow = { [weak self] row in self?.activate(row: row) }
        outlineView.target = self
        outlineView.doubleAction = #selector(activateClickedRow(_:))

        let name = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        name.title = "プロセス / 子孫"
        name.width = 280
        let cpu = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("cpu"))
        cpu.title = "CPU % 自身"
        cpu.width = 105
        let gpu = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("gpu"))
        gpu.title = "GPU % 小計"
        gpu.width = 90
        let memory = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("memory"))
        memory.title = "Footprint 小計"
        memory.width = 120
        let rss = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("rss"))
        rss.title = "RSS 小計"
        rss.width = 105
        let status = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("status"))
        status.title = "状態"
        status.width = 90
        let uptime = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("uptime"))
        uptime.title = "稼働時間"
        uptime.width = 95
        let children = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("children"))
        children.title = "子数"
        children.width = 60
        for column in [name, cpu, gpu, memory, rss, status, uptime, children] {
            column.minWidth = max(50, column.width * 0.6)
            outlineView.addTableColumn(column)
        }
        cpu.headerToolTip = "CPU列は各行のプロセス自身の値です。親のサブツリー小計はセルのヘルプで参考値として表示します。行や子行と加算しません。欠損値は—です。"
        for column in [gpu, memory, rss] {
            column.headerToolTip = "親行は自身と現在観測中の全子孫の小計です。※は一部プロセスで値を取得できない小計です。\n\(UIFormat.subtreeMarkerExplanation)"
        }
        outlineView.outlineTableColumn = name

        outlineScrollView.documentView = outlineView
        outlineScrollView.hasVerticalScroller = true
        outlineScrollView.hasHorizontalScroller = true
        outlineScrollView.autohidesScrollers = false
        outlineScrollView.borderType = .bezelBorder
        outlineScrollView.translatesAutoresizingMaskIntoConstraints = false

        targetHeader.addSubview(targetLabel)
        targetHeader.addSubview(summaryLabel)
        targetHeader.addSubview(navigationHost)
        for subview in [breadcrumbScrollView, targetHeader, outlineScrollView] {
            view.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            breadcrumbScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            breadcrumbScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            breadcrumbScrollView.topAnchor.constraint(equalTo: view.topAnchor),
            breadcrumbScrollView.heightAnchor.constraint(equalToConstant: 28),
            targetHeader.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            targetHeader.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            targetHeader.topAnchor.constraint(equalTo: breadcrumbScrollView.bottomAnchor, constant: 3),
            targetHeader.heightAnchor.constraint(equalToConstant: 44),
            targetLabel.leadingAnchor.constraint(equalTo: targetHeader.leadingAnchor, constant: 4),
            targetLabel.trailingAnchor.constraint(equalTo: navigationHost.leadingAnchor, constant: -8),
            targetLabel.topAnchor.constraint(equalTo: targetHeader.topAnchor, constant: 1),
            targetLabel.heightAnchor.constraint(equalToConstant: 15),
            summaryLabel.leadingAnchor.constraint(equalTo: targetHeader.leadingAnchor, constant: 4),
            summaryLabel.trailingAnchor.constraint(equalTo: navigationHost.leadingAnchor, constant: -8),
            summaryLabel.topAnchor.constraint(equalTo: targetLabel.bottomAnchor, constant: -1),
            summaryLabel.bottomAnchor.constraint(equalTo: targetHeader.bottomAnchor, constant: -1),
            navigationHost.trailingAnchor.constraint(equalTo: targetHeader.trailingAnchor, constant: -4),
            navigationHost.centerYAnchor.constraint(equalTo: targetHeader.centerYAnchor),
            navigationHost.widthAnchor.constraint(equalToConstant: 64),
            navigationHost.heightAnchor.constraint(equalToConstant: 28),
            outlineScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            outlineScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            outlineScrollView.topAnchor.constraint(equalTo: targetHeader.bottomAnchor, constant: 3),
            outlineScrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func applyColumnOrder(for mode: ProcessResourceMode) {
        for (destination, identifier) in ProcessResourceColumnPreset.chainOrder(for: mode).enumerated() {
            guard let source = outlineView.tableColumns.firstIndex(where: { $0.identifier.rawValue == identifier }),
                  source != destination else { continue }
            outlineView.moveColumn(source, toColumn: destination)
        }
    }

    private func rebuildBreadcrumbs() {
        breadcrumbStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let graph,
              let identity = state?.navigation.selectedIdentity,
              let selected = graph.record(for: identity),
              !ProcessScopeDisplayPolicy.isGenuineSystemLaunchd(selected) else {
            let label = NSTextField(labelWithString: "親パンくず: —")
            label.textColor = ProcessScopeAppearance.secondaryLabel
            breadcrumbStack.addArrangedSubview(label)
            return
        }
        let ancestorDisplay = ProcessScopeDisplayPolicy.ancestorDisplay(of: selected.identity, in: graph)
        var records = ancestorDisplay.records
        records.append(selected)
        var hasBreadcrumb = false
        if ancestorDisplay.crossedSystemBoundary {
            let boundary = NSTextField(labelWithString: "システム直下")
            boundary.textColor = ProcessScopeAppearance.secondaryLabel
            breadcrumbStack.addArrangedSubview(boundary)
            hasBreadcrumb = true
        }
        for record in records {
            if hasBreadcrumb {
                let separator = NSTextField(labelWithString: "›")
                separator.textColor = ProcessScopeAppearance.secondaryLabel
                breadcrumbStack.addArrangedSubview(separator)
            }
            let button = ProcessBreadcrumbButton(title: record.name, target: self, action: #selector(breadcrumbPressed(_:)))
            button.bezelStyle = .inline
            button.isBordered = false
            button.font = NSFont.systemFont(ofSize: 12, weight: record.identity == selected.identity ? .semibold : .regular)
            button.toolTip = "PID \(UIFormat.pid(record.pid)) をチェーンの中心にする"
            button.identity = record.identity
            breadcrumbStack.addArrangedSubview(button)
            hasBreadcrumb = true
        }
        breadcrumbStack.setFrameSize(NSSize(width: max(1, breadcrumbStack.fittingSize.width), height: 26))
    }

    private func makeNode(record: ProcessRecord,
                          graph: ProcessGraphIndex,
                          snapshotDate: Date) -> ProcessChainNode {
        let children = ProcessScopeDisplayPolicy.visibleChildren(of: record.identity, in: graph)
        let node = ProcessChainNode(
            record: record,
            aggregate: state?.aggregate(for: record.identity) ?? graph.aggregate(of: record.identity),
            parent: graph.record(pid: record.parentPID),
            childCount: children.count,
            hasChildren: !children.isEmpty,
            snapshotDate: snapshotDate
        )
        nodesByIdentity[record.identity] = node
        return node
    }

    private func restoreExpandedItems() {
        guard let rootNode else { return }
        ensureChildren(for: rootNode)
        outlineView.expandItem(rootNode)
        restoreExpandedChildren(of: rootNode)
    }

    private func restoreExpandedChildren(of node: ProcessChainNode) {
        for child in node.children where expandedIdentities.contains(child.identity) {
            ensureChildren(for: child)
            outlineView.expandItem(child)
            restoreExpandedChildren(of: child)
        }
    }

    private func settleOutlineLayout() {
        view.layoutSubtreeIfNeeded()
        outlineScrollView.layoutSubtreeIfNeeded()
        outlineView.layoutSubtreeIfNeeded()
    }

    private func revealFirstRowAndLeadingColumn() {
        guard outlineView.numberOfRows > 0 else {
            restoreScrollOrigin(.zero)
            return
        }
        settleOutlineLayout()
        outlineView.scrollRowToVisible(0)
        settleOutlineLayout()
        restoreScrollOrigin(.zero)
    }

    /// Programmatic clip-view scrolling does not run the scroll-wheel path
    /// that keeps NSTableView's separate header clip horizontally in sync.
    /// Mirror only the native document x-origin; the header owns its y-axis.
    private func scrollContent(to origin: NSPoint) {
        let contentView = outlineScrollView.contentView
        var proposedBounds = contentView.bounds
        proposedBounds.origin = origin
        let constrainedBounds = contentView.constrainBoundsRect(proposedBounds)
        contentView.scroll(to: constrainedBounds.origin)
        if let headerClipView = outlineView.headerView?.superview as? NSClipView {
            var headerOrigin = headerClipView.bounds.origin
            headerOrigin.x = contentView.bounds.origin.x
            headerClipView.scroll(to: headerOrigin)
        }
        outlineScrollView.reflectScrolledClipView(contentView)
    }

    private func restoreScrollOrigin(_ origin: NSPoint) {
        settleOutlineLayout()
        scrollContent(to: origin)
        // A reload/expand can cause NSTableView to adjust its clip view during
        // the following layout pass. Re-clamp once after that pass so the
        // saved context, rather than a raw pre-layout scroll, wins.
        settleOutlineLayout()
        let actual = outlineScrollView.contentView.bounds.origin
        var proposedBounds = outlineScrollView.contentView.bounds
        proposedBounds.origin = actual
        let constrainedBounds = outlineScrollView.contentView.constrainBoundsRect(proposedBounds)
        if actual != constrainedBounds.origin {
            scrollContent(to: constrainedBounds.origin)
        } else {
            // Keep the native header clip synchronized even when AppKit did
            // not change the document origin during the second layout pass.
            scrollContent(to: actual)
        }
    }

    private func ensureChildren(for node: ProcessChainNode) {
        guard !node.childrenLoaded, let graph else { return }
        node.childrenLoaded = true
        for child in ProcessScopeDisplayPolicy.visibleChildren(of: node.identity, in: graph) {
            guard child.identity != node.identity else { continue }
            let childNode = makeNode(record: child, graph: graph, snapshotDate: node.snapshotDate)
            node.children.append(childNode)
        }
    }

    // MARK: Outline data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let item = item as? ProcessChainNode else { return rootNode == nil ? 0 : 1 }
        ensureChildren(for: item)
        return item.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? ProcessChainNode)?.hasChildren == true
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let node = item as? ProcessChainNode { return node.children[index] }
        return rootNode ?? ProcessChainNode(record: ProcessRecord(identity: ProcessIdentity(pid: 0, startMicroseconds: 0), parentPID: 0, name: UIFormat.missing, user: UIFormat.missing, cpuPercent: nil, footprintBytes: nil, residentBytes: nil, threadCount: nil, startDate: Date(), executablePath: nil, commandLine: nil, status: UIFormat.missing), aggregate: ProcessAggregate(), parent: nil, childCount: 0, hasChildren: false, snapshotDate: Date())
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? ProcessChainNode, let tableColumn else { return nil }
        let identifier = tableColumn.identifier.rawValue
        if identifier == "name" {
            let cell = (outlineView.makeView(withIdentifier: tableColumn.identifier, owner: self) as? ProcessOutlineCellView)
                ?? ProcessOutlineCellView(frame: .zero)
            cell.identifier = tableColumn.identifier
            let name = ProcessListNamePresentation.text(
                name: node.record.name,
                hasSubtreeTotal: node.aggregate.processCount > 1,
                showsSubtreeTotalMarker: (state?.resourceMode ?? .overview) != .cpu
            )
            let icon = state?.applicationBundleURL(for: node.identity).flatMap(applicationIconProvider.icon)
            cell.configure(name: name, icon: icon, identity: node.identity) { [weak self] in self?.onFocus?(node.identity) }
            return cell
        }
        let cell = (outlineView.makeView(withIdentifier: tableColumn.identifier, owner: self) as? ProcessTableCellView)
            ?? ProcessTableCellView(frame: .zero)
        cell.identifier = tableColumn.identifier
        switch identifier {
        case "cpu": cell.configure(text: UIFormat.cpu(node.record.cpuPercent), alignment: .right, truncatesMiddle: true, help: UIFormat.cpuHelp(own: UIFormat.cpu(node.record.cpuPercent), total: UIFormat.aggregateCPU(node.aggregate.cpuPercent, known: node.aggregate.cpuKnownCount, total: node.aggregate.processCount), known: node.aggregate.cpuKnownCount, members: node.aggregate.processCount))
        case "gpu": cell.configure(text: UIFormat.aggregateGPU(node.aggregate.gpuPercent, known: node.aggregate.gpuKnownCount, total: node.aggregate.processCount), alignment: .right, truncatesMiddle: true, help: UIFormat.aggregateHelp(metric: "GPU時間率", own: UIFormat.gpu(node.record.gpuPercent), total: UIFormat.gpu(node.aggregate.gpuPercent), known: node.aggregate.gpuKnownCount, members: node.aggregate.processCount))
        case "memory": cell.configure(text: UIFormat.aggregateMemory(node.aggregate.footprintBytes, known: node.aggregate.footprintKnownCount, total: node.aggregate.processCount), alignment: .right, truncatesMiddle: true, help: UIFormat.aggregateHelp(metric: "Footprint", own: UIFormat.memory(node.record.footprintBytes), total: UIFormat.memory(node.aggregate.footprintBytes), known: node.aggregate.footprintKnownCount, members: node.aggregate.processCount))
        case "rss": cell.configure(text: UIFormat.aggregateMemory(node.aggregate.residentBytes, known: node.aggregate.residentKnownCount, total: node.aggregate.processCount), alignment: .right, truncatesMiddle: true, help: UIFormat.aggregateHelp(metric: "RSS", own: UIFormat.memory(node.record.residentBytes), total: UIFormat.memory(node.aggregate.residentBytes), known: node.aggregate.residentKnownCount, members: node.aggregate.processCount))
        case "status": cell.configure(text: node.record.status)
        case "uptime": cell.configure(text: UIFormat.duration(max(0, node.snapshotDate.timeIntervalSince(node.record.startDate))), alignment: .right)
        case "children": cell.configure(text: UIFormat.integer(node.childCount), alignment: .right)
        default: cell.configure(text: UIFormat.missing)
        }
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard let node = outlineView.item(atRow: outlineView.selectedRow) as? ProcessChainNode else { return }
        onSelect?(node.identity)
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        if let node = notification.userInfo?["NSObject"] as? ProcessChainNode {
            expandedIdentities.insert(node.identity)
        }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        if let node = notification.userInfo?["NSObject"] as? ProcessChainNode {
            expandedIdentities.remove(node.identity)
        }
    }

    @objc private func breadcrumbPressed(_ sender: NSButton) {
        guard let identity = (sender as? ProcessBreadcrumbButton)?.identity else { return }
        onFocus?(identity)
    }

    private func activate(row: Int) {
        guard let node = outlineView.item(atRow: row) as? ProcessChainNode else { return }
        onFocus?(node.identity)
    }

    @objc private func activateClickedRow(_ sender: NSOutlineView) {
        activate(row: sender.clickedRow)
    }

    private func hover(row: Int, rect: NSRect) {
        guard let node = outlineView.item(atRow: row) as? ProcessChainNode else {
            onHoverEnd?()
            return
        }
        onHover?(node.identity, rect, outlineView)
    }
}
