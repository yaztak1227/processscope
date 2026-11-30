import AppKit
import ProcessCore

enum ProcessHistoryLayoutMetrics {
    static let graphContentInset: CGFloat = 10
    static let graphBandSpacing: CGFloat = 8
    static let plotTitleHeight: CGFloat = 14
    static let plotFooterHeight: CGFloat = 25
    static let plotChromeSpacing: CGFloat = 3
    static let minimumPlotHeight: CGFloat = 28
    /// The normal graph height leaves enough room for both plot bands and
    /// their labels without making the history view needlessly tall.
    static let preferredGraphHeight: CGFloat = 178
    /// This floor comes from the graph's own drawing geometry rather than the
    /// enclosing window: two bands, each with title/footer chrome and a 28pt
    /// plot, plus the graph inset and the gap between the bands.
    static let minimumGraphHeight: CGFloat = graphContentInset * 2
        + graphBandSpacing
        + (plotTitleHeight + plotFooterHeight + plotChromeSpacing + minimumPlotHeight) * 2
    static let minimumEventViewportHeight: CGFloat = 80
    static let fixedVerticalBands: CGFloat = 28 + 4 + 8

    static func bandHeight(forGraphHeight height: CGFloat) -> CGFloat {
        max(1, (height - graphContentInset * 2 - graphBandSpacing) / 2)
    }
}

/// The graph's horizontal scale is derived from timestamps in the bounded
/// history buffer. A single observation is padded only to avoid a zero-width
/// axis; it is never stretched to imply that ten minutes were observed.
struct ProcessHistoryTimeAxis: Equatable {
    let minimumDate: Date
    let maximumDate: Date

    init(points: [ProcessHistoryPoint], fallbackEnd: Date) {
        let dates = points.map(\.timestamp)
        guard let minimum = dates.min(), let maximum = dates.max() else {
            maximumDate = fallbackEnd
            minimumDate = fallbackEnd.addingTimeInterval(-600)
            return
        }

        if minimum == maximum {
            minimumDate = minimum.addingTimeInterval(-30)
            maximumDate = maximum.addingTimeInterval(30)
        } else {
            minimumDate = minimum
            maximumDate = maximum
        }
    }

    var span: TimeInterval {
        max(maximumDate.timeIntervalSince(minimumDate), 1)
    }

    func fraction(for date: Date) -> Double {
        min(max(date.timeIntervalSince(minimumDate) / span, 0), 1)
    }
}

/// Fixed bands keep chart chrome out of the plot even at the minimum window
/// height. The footer has one row for the time axis and one for legends.
struct ProcessHistoryPlotLayout: Equatable {
    let titleRect: NSRect
    let plotRect: NSRect
    let minimumValueRect: NSRect
    let maximumValueRect: NSRect
    let timeRect: NSRect
    let legendRect: NSRect

    init(rect: NSRect) {
        let titleHeight = ProcessHistoryLayoutMetrics.plotTitleHeight
        let footerHeight = ProcessHistoryLayoutMetrics.plotFooterHeight
        let axisWidth: CGFloat = 76
        titleRect = NSRect(x: rect.minX, y: rect.maxY - titleHeight, width: rect.width, height: titleHeight)
        plotRect = NSRect(
            x: rect.minX + axisWidth,
            y: rect.minY + footerHeight,
            width: max(1, rect.width - axisWidth),
            height: max(1, rect.height - titleHeight - footerHeight - ProcessHistoryLayoutMetrics.plotChromeSpacing)
        )
        minimumValueRect = NSRect(x: rect.minX, y: plotRect.minY - 6, width: axisWidth - 5, height: 12)
        maximumValueRect = NSRect(x: rect.minX, y: plotRect.maxY - 6, width: axisWidth - 5, height: 12)
        timeRect = NSRect(x: plotRect.minX, y: rect.minY, width: plotRect.width, height: 11)
        legendRect = NSRect(x: plotRect.minX, y: rect.minY + 12, width: plotRect.width, height: 11)
    }

    var regionsDoNotOverlap: Bool {
        !titleRect.intersects(plotRect)
            && !timeRect.intersects(legendRect)
            && !legendRect.intersects(plotRect)
    }
}

struct ProcessHistoryValueScale {
    static func memoryValue(_ bytes: UInt64?) -> Double? {
        bytes.map { Double($0) }
    }

    static func maximumMemory(points: [ProcessHistoryPoint]) -> Double {
        max(1, points.flatMap { [memoryValue($0.footprintBytes), memoryValue($0.residentBytes)] }.compactMap { $0 }.max() ?? 1)
    }

    static func normalizedFraction(value: Double?, maximum: Double) -> Double? {
        guard let value, value.isFinite else { return nil }
        return min(max(value / max(maximum, 1), 0), 1)
    }
}

private final class ProcessHistoryGraphView: NSView {
    var store: ProcessHistoryStore?
    var axisEndDate = Date()
    var status: ProcessHistoryStatus = .ready {
        didSet { needsDisplay = true }
    }
    var identities: [ProcessIdentity] = [] {
        didSet { needsDisplay = true }
    }
    var nameForIdentity: ((ProcessIdentity) -> String)?

    func applyAppearance(_ appearance: NSAppearance) {
        layer?.backgroundColor = ProcessScopeAppearance.cgColor(
            ProcessScopeAppearance.textBackground,
            for: appearance
        )
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance(effectiveAppearance)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let store, !identities.isEmpty else {
            drawMessage(status.emptyMessage)
            return
        }
        let inset = ProcessHistoryLayoutMetrics.graphContentInset
        let spacing = ProcessHistoryLayoutMetrics.graphBandSpacing
        let bounds = self.bounds.insetBy(dx: inset, dy: inset)
        let halfHeight = ProcessHistoryLayoutMetrics.bandHeight(forGraphHeight: self.bounds.height)
        let top = NSRect(x: bounds.minX, y: bounds.midY + spacing / 2, width: bounds.width, height: halfHeight)
        let bottom = NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: halfHeight)
        let allPoints = identities.flatMap { store.points(for: $0) }
        guard !allPoints.isEmpty else {
            drawMessage(status.emptyMessage)
            return
        }
        let axis = ProcessHistoryTimeAxis(points: allPoints, fallbackEnd: axisEndDate)
        drawGrid(in: top, title: "CPU %", maximum: maxCPU(store: store), valueLabel: { UIFormat.cpu($0) }, axis: axis, store: store)
        drawMemoryGrid(in: bottom, store: store, axis: axis)
    }

    private func drawMessage(_ message: String) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: ProcessScopeAppearance.caption,
            .paragraphStyle: paragraph
        ]
        NSString(string: message).draw(in: bounds.insetBy(dx: 20, dy: 20), withAttributes: attributes)
    }

    private func drawGrid(in rect: NSRect,
                          title: String,
                          maximum: Double,
                          valueLabel: (Double) -> String,
                          axis: ProcessHistoryTimeAxis,
                          store: ProcessHistoryStore) {
        let layout = ProcessHistoryPlotLayout(rect: rect)
        let graphRect = layout.plotRect
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .medium),
            .foregroundColor: ProcessScopeAppearance.caption
        ]
        NSString(string: title).draw(in: layout.titleRect, withAttributes: titleAttributes)
        ProcessScopeAppearance.separator.setStroke()
        let grid = NSBezierPath()
        for step in 0...2 {
            let y = graphRect.minY + graphRect.height * CGFloat(step) / 2
            grid.move(to: NSPoint(x: graphRect.minX, y: y))
            grid.line(to: NSPoint(x: graphRect.maxX, y: y))
        }
        grid.stroke()
        drawRightAligned(valueLabel(maximum), in: layout.maximumValueRect, attributes: titleAttributes)
        drawRightAligned(valueLabel(0), in: layout.minimumValueRect, attributes: titleAttributes)
        drawTimeAxis(axis, in: layout.timeRect, attributes: titleAttributes)
        let palette: [NSColor] = [.systemBlue, .systemOrange, .systemGreen, .systemPurple, .systemPink, .systemTeal, .systemIndigo, .systemBrown]

        for (index, identity) in identities.enumerated() {
            let points = store.points(for: identity)
            let color = palette[index % palette.count]
            color.setStroke()
            drawSegments(points: points, in: graphRect, axis: axis, maximum: maximum, value: { point in
                if title.hasPrefix("CPU") { return point.cpuPercent }
                return ProcessHistoryValueScale.memoryValue(point.footprintBytes)
            }, dashed: false)
            let label = nameForIdentity?(identity) ?? "PID \(UIFormat.pid(identity.pid))"
            let labelAttributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 9),
                .foregroundColor: color
            ]
            let labelRect = NSRect(x: layout.legendRect.minX + CGFloat(index * 84), y: layout.legendRect.minY,
                                   width: 80, height: layout.legendRect.height)
            NSString(string: label).draw(in: labelRect, withAttributes: labelAttributes)
        }
    }

    private func drawMemoryGrid(in rect: NSRect, store: ProcessHistoryStore, axis: ProcessHistoryTimeAxis) {
        let layout = ProcessHistoryPlotLayout(rect: rect)
        let graphRect = layout.plotRect
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .medium),
            .foregroundColor: ProcessScopeAppearance.caption
        ]
        NSString(string: "メモリ").draw(in: layout.titleRect, withAttributes: titleAttributes)
        ProcessScopeAppearance.separator.setStroke()
        let grid = NSBezierPath()
        for step in 0...2 {
            let y = graphRect.minY + graphRect.height * CGFloat(step) / 2
            grid.move(to: NSPoint(x: graphRect.minX, y: y))
            grid.line(to: NSPoint(x: graphRect.maxX, y: y))
        }
        grid.stroke()
        let allPoints = identities.flatMap { store.points(for: $0) }
        let maximum = maxMemory(store: store)
        drawRightAligned(UIFormat.memory(UInt64(maximum)), in: layout.maximumValueRect, attributes: titleAttributes)
        drawRightAligned(UIFormat.memory(0), in: layout.minimumValueRect, attributes: titleAttributes)
        drawTimeAxis(axis, in: layout.timeRect, attributes: titleAttributes)
        guard !allPoints.isEmpty else { return }
        let palette: [NSColor] = [.systemBlue, .systemOrange, .systemGreen, .systemPurple, .systemPink, .systemTeal, .systemIndigo, .systemBrown]
        for (index, identity) in identities.enumerated() {
            let color = palette[index % palette.count]
            color.setStroke()
            drawSegments(points: store.points(for: identity), in: graphRect, axis: axis, maximum: maximum, value: { ProcessHistoryValueScale.memoryValue($0.footprintBytes) }, dashed: false)
            drawSegments(points: store.points(for: identity), in: graphRect, axis: axis, maximum: maximum, value: { ProcessHistoryValueScale.memoryValue($0.residentBytes) }, dashed: true)
            let label = nameForIdentity?(identity) ?? "PID \(UIFormat.pid(identity.pid))"
            let labelAttributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 9),
                .foregroundColor: color
            ]
            let labelRect = NSRect(x: layout.legendRect.minX + 160 + CGFloat(index * 84), y: layout.legendRect.minY,
                                   width: 80, height: layout.legendRect.height)
            NSString(string: label).draw(in: labelRect, withAttributes: labelAttributes)
        }
        NSString(string: "実線 Footprint · 破線 RSS").draw(
            in: NSRect(x: layout.legendRect.minX, y: layout.legendRect.minY, width: 156, height: layout.legendRect.height),
            withAttributes: titleAttributes
        )
    }

    private func drawRightAligned(_ text: String,
                                  in rect: NSRect,
                                  attributes: [NSAttributedString.Key: Any]) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .right
        var adjusted = attributes
        adjusted[.paragraphStyle] = paragraph
        NSString(string: text).draw(in: rect, withAttributes: adjusted)
    }

    private func drawTimeAxis(_ axis: ProcessHistoryTimeAxis,
                              in rect: NSRect,
                              attributes: [NSAttributedString.Key: Any]) {
        NSString(string: UIFormat.axisTime(axis.minimumDate)).draw(in: rect, withAttributes: attributes)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .right
        var rightAttributes = attributes
        rightAttributes[.paragraphStyle] = paragraph
        NSString(string: UIFormat.axisTime(axis.maximumDate)).draw(in: rect, withAttributes: rightAttributes)
    }

    private func drawSegments(points: [ProcessHistoryPoint],
                              in rect: NSRect,
                              axis: ProcessHistoryTimeAxis,
                              maximum: Double,
                              value: (ProcessHistoryPoint) -> Double?,
                              dashed: Bool) {
        var path: NSBezierPath?
        for point in points {
            guard let fraction = ProcessHistoryValueScale.normalizedFraction(value: value(point), maximum: maximum) else {
                if dashed { path?.setLineDash([4, 3], count: 2, phase: 0) }
                path?.stroke()
                path = nil
                continue
            }
            let x = rect.minX + rect.width * CGFloat(axis.fraction(for: point.timestamp))
            let y = rect.minY + rect.height * CGFloat(fraction)
            if path == nil { path = NSBezierPath() ; path?.move(to: NSPoint(x: x, y: y)) }
            else { path?.line(to: NSPoint(x: x, y: y)) }
        }
        if dashed { path?.setLineDash([4, 3], count: 2, phase: 0) }
        path?.stroke()
    }

    private func maxCPU(store: ProcessHistoryStore) -> Double {
        max(1, identities.flatMap { store.points(for: $0) }.compactMap(\.cpuPercent).max() ?? 1)
    }

    private func maxMemory(store: ProcessHistoryStore) -> Double {
        ProcessHistoryValueScale.maximumMemory(points: identities.flatMap { store.points(for: $0) })
    }
}

final class ProcessHistoryViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var onResume: (() -> Void)?
    private let graphView = ProcessHistoryGraphView()
    private let targetHeader = NSView()
    private let navigationHost = NSView()
    private let summaryLabel = NSTextField(labelWithString: "")
    private let resumeButton = NSButton(title: "再開", target: nil, action: nil)
    private let eventsScrollView = NSScrollView()
    private let eventsTableView = NSTableView()
    private var graphHeightConstraint: NSLayoutConstraint!
    private var events: [ProcessObservationEvent] = []
    private var identities: [ProcessIdentity] = []
    private var nameByIdentity: [ProcessIdentity: String] = [:]

    override func loadView() {
        view = NSView()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        configureView()
        applyAppearance(view.effectiveAppearance)
    }

    override func viewWillLayout() {
        super.viewWillLayout()
        updateGraphHeightForAvailableSpace()
    }

    func update(snapshot: ProcessSnapshot?,
                graph: ProcessGraphIndex?,
                state: ProcessScopeUIState,
                status: ProcessHistoryStatus = .ready) {
        identities = state.trackedIdentities()
        graphView.store = state.history
        graphView.axisEndDate = snapshot?.timestamp ?? Date()
        graphView.status = status
        graphView.identities = identities
        nameByIdentity = Dictionary(uniqueKeysWithValues: identities.compactMap { id in
            guard let record = graph?.record(for: id) else { return nil }
            return (id, record.name)
        })
        graphView.nameForIdentity = { [weak self] identity in
            self?.nameByIdentity[identity] ?? "PID \(UIFormat.pid(identity.pid))"
        }
        // HistoryStore remains raw; only the UI event stream is filtered by
        // the shared display policy so hidden system launchd cannot reappear.
        events = state.displayedHistoryEvents()
        eventsTableView.reloadData()
        let missing = identities.filter { graph?.record(for: $0) == nil }.count
        let targetText: String
        let target = [state.detailIdentity, state.navigation.selectedIdentity]
            .compactMap { $0 }
            .first { !state.isHiddenIdentity($0) }
        if let target {
            let targetName = graph?.record(for: target)?.name ?? nameByIdentity[target] ?? "不明"
            targetText = "対象: \(targetName) (PID \(UIFormat.pid(target.pid)))"
        } else {
            targetText = "対象: —"
        }
        summaryLabel.stringValue = "\(targetText) · 追跡 \(identities.count)/8件 · 10分 · \(status.summary)\(missing > 0 ? " · 現在なし \(missing)" : "")"
        summaryLabel.toolTip = "対象は履歴の中心です。状態: \(status.summary)。値を取得できない欠落点は線で接続しません。メモリは実線がFootprint、破線がRSSです。"
        summaryLabel.setAccessibilityHelp(summaryLabel.toolTip ?? "")
        resumeButton.isHidden = status != .paused
        resumeButton.isEnabled = status == .paused
        resumeButton.contentTintColor = resumeButton.isEnabled
            ? ProcessScopeAppearance.label
            : ProcessScopeAppearance.disabled
        graphView.needsDisplay = true
    }

    func layoutProbeValues() -> (graphWidth: CGFloat,
                                 graphHeight: CGFloat,
                                 clipWidth: CGFloat,
                                 clipHeight: CGFloat,
                                 tableWidth: CGFloat,
                                 tableHeight: CGFloat,
                                 visibleRows: Int,
                                 rowCount: Int) {
        let visibleRows = eventsTableView.rows(in: eventsTableView.visibleRect)
        return (
            graphView.frame.width,
            graphView.frame.height,
            eventsScrollView.frame.width,
            eventsScrollView.frame.height,
            eventsTableView.frame.width,
            eventsTableView.frame.height,
            visibleRows.length,
            events.count
        )
    }

    func footerCounts() -> (trackedCount: Int, eventCount: Int) {
        (identities.count, events.count)
    }

    var interactionProbeSummaryText: String {
        summaryLabel.stringValue
    }

    /// Hosts the shared target navigation controls beside the persistent
    /// history target summary, without adding another toolbar row.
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

    func navigationScrollOrigin() -> NSPoint {
        eventsScrollView.contentView.bounds.origin
    }

    func restoreNavigationScroll(to origin: NSPoint) {
        eventsScrollView.contentView.scroll(to: origin)
        eventsScrollView.reflectScrolledClipView(eventsScrollView.contentView)
    }

    func applyAppearance(_ appearance: NSAppearance) {
        let dataBackground = ProcessScopeAppearance.resolvedColor(ProcessScopeAppearance.textBackground, for: appearance)
        summaryLabel.textColor = ProcessScopeAppearance.caption
        resumeButton.contentTintColor = resumeButton.isEnabled
            ? ProcessScopeAppearance.label
            : ProcessScopeAppearance.disabled
        graphView.applyAppearance(appearance)
        eventsScrollView.backgroundColor = dataBackground
        eventsScrollView.contentView.backgroundColor = dataBackground
        eventsTableView.backgroundColor = dataBackground
        eventsTableView.needsDisplay = true
    }

    private func configureView() {
        summaryLabel.font = NSFont.systemFont(ofSize: 11)
        summaryLabel.textColor = ProcessScopeAppearance.caption
        summaryLabel.lineBreakMode = .byTruncatingMiddle
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false
        targetHeader.translatesAutoresizingMaskIntoConstraints = false
        navigationHost.translatesAutoresizingMaskIntoConstraints = false
        navigationHost.setAccessibilityRole(.group)
        navigationHost.setAccessibilityLabel("対象ナビゲーション")
        resumeButton.contentTintColor = ProcessScopeAppearance.label

        resumeButton.bezelStyle = .texturedRounded
        resumeButton.isBordered = true
        resumeButton.target = self
        resumeButton.action = #selector(resumeMonitoring(_:))
        resumeButton.setAccessibilityLabel("監視を再開")
        resumeButton.setAccessibilityHelp("一時停止を解除して、次の観測から監視を再開します。")
        resumeButton.translatesAutoresizingMaskIntoConstraints = false
        resumeButton.isHidden = true

        graphView.wantsLayer = true
        graphView.translatesAutoresizingMaskIntoConstraints = false

        eventsTableView.delegate = self
        eventsTableView.dataSource = self
        eventsTableView.rowHeight = 24
        eventsTableView.headerView = NSTableHeaderView()
        eventsTableView.usesAlternatingRowBackgroundColors = true
        eventsTableView.gridStyleMask = [.solidHorizontalGridLineMask]
        for (id, title, width) in [("time", "時刻", 145), ("process", "プロセス", 190), ("message", "観測イベント", 420)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = CGFloat(width)
            eventsTableView.addTableColumn(column)
        }
        eventsScrollView.documentView = eventsTableView
        eventsScrollView.hasVerticalScroller = true
        eventsScrollView.autohidesScrollers = false
        eventsScrollView.borderType = .bezelBorder
        eventsScrollView.drawsBackground = true
        eventsScrollView.contentView.drawsBackground = true
        eventsScrollView.contentView.backgroundColor = ProcessScopeAppearance.textBackground
        eventsTableView.backgroundColor = ProcessScopeAppearance.textBackground
        eventsScrollView.translatesAutoresizingMaskIntoConstraints = false

        targetHeader.addSubview(summaryLabel)
        targetHeader.addSubview(resumeButton)
        targetHeader.addSubview(navigationHost)
        for subview in [targetHeader, graphView, eventsScrollView] { view.addSubview(subview) }
        NSLayoutConstraint.activate([
            targetHeader.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            targetHeader.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            targetHeader.topAnchor.constraint(equalTo: view.topAnchor),
            targetHeader.heightAnchor.constraint(equalToConstant: 28),
            summaryLabel.leadingAnchor.constraint(equalTo: targetHeader.leadingAnchor, constant: 4),
            summaryLabel.trailingAnchor.constraint(equalTo: resumeButton.leadingAnchor, constant: -4),
            summaryLabel.centerYAnchor.constraint(equalTo: targetHeader.centerYAnchor),
            resumeButton.trailingAnchor.constraint(equalTo: navigationHost.leadingAnchor, constant: -4),
            resumeButton.centerYAnchor.constraint(equalTo: targetHeader.centerYAnchor),
            resumeButton.widthAnchor.constraint(equalToConstant: 52),
            resumeButton.heightAnchor.constraint(equalToConstant: 22),
            navigationHost.trailingAnchor.constraint(equalTo: targetHeader.trailingAnchor, constant: -4),
            navigationHost.centerYAnchor.constraint(equalTo: targetHeader.centerYAnchor),
            navigationHost.widthAnchor.constraint(equalToConstant: 64),
            navigationHost.heightAnchor.constraint(equalToConstant: 28),
            graphView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            graphView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            graphView.topAnchor.constraint(equalTo: targetHeader.bottomAnchor, constant: 4),
            graphView.heightAnchor.constraint(greaterThanOrEqualToConstant: ProcessHistoryLayoutMetrics.minimumGraphHeight),
            eventsScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            eventsScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            eventsScrollView.topAnchor.constraint(equalTo: graphView.bottomAnchor, constant: 8),
            eventsScrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: ProcessHistoryLayoutMetrics.minimumEventViewportHeight),
            eventsScrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        graphHeightConstraint = graphView.heightAnchor.constraint(
            equalToConstant: ProcessHistoryLayoutMetrics.preferredGraphHeight
        )
        // Keep 178pt in ordinary layout, while letting `fittingSize` be based
        // on the graph's intrinsic drawing floor. AppKit's named fitting-size
        // boundary documents that distinction more clearly than priority 1.
        graphHeightConstraint.priority = .fittingSizeCompression
        graphHeightConstraint.isActive = true
    }

    private func updateGraphHeightForAvailableSpace() {
        guard graphHeightConstraint != nil else { return }
        let available = view.bounds.height - ProcessHistoryLayoutMetrics.fixedVerticalBands
            - ProcessHistoryLayoutMetrics.minimumEventViewportHeight
        let height = min(
            ProcessHistoryLayoutMetrics.preferredGraphHeight,
            max(ProcessHistoryLayoutMetrics.minimumGraphHeight, available)
        )
        if abs(graphHeightConstraint.constant - height) > 0.5 {
            graphHeightConstraint.constant = height
        }
    }

    @objc private func resumeMonitoring(_ sender: NSButton) {
        onResume?()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { events.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, events.indices.contains(row) else { return nil }
        let event = events[row]
        let cell = (tableView.makeView(withIdentifier: tableColumn.identifier, owner: self) as? ProcessTableCellView)
            ?? ProcessTableCellView(frame: .zero)
        cell.identifier = tableColumn.identifier
        switch tableColumn.identifier.rawValue {
        case "time": cell.configure(text: UIFormat.date(event.timestamp))
        case "process": cell.configure(text: "\(event.name) (PID \(UIFormat.pid(event.identity.pid)))")
        default: cell.configure(text: event.message)
        }
        return cell
    }
}
