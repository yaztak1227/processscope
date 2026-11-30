import AppKit
import ProcessCore

/// NSTableView does not send row-level hover callbacks itself.  These tiny
/// subclasses keep tracking local to the visible view and cancel on scroll or
/// exit; the controller supplies a 350 ms delay and one reusable popover.
final class ProcessHoverTableView: NSTableView {
    var onHoverRow: ((Int, NSRect) -> Void)?
    var onHoverEnd: (() -> Void)?
    var onActivateRow: ((Int) -> Void)?
    private var trackingArea: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        guard row >= 0, row < numberOfRows else {
            onHoverEnd?()
            return
        }
        onHoverRow?(row, rect(ofRow: row))
    }

    override func mouseExited(with event: NSEvent) {
        onHoverEnd?()
    }

    override func scrollWheel(with event: NSEvent) {
        onHoverEnd?()
        super.scrollWheel(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            onActivateRow?(selectedRow)
            return
        }
        super.keyDown(with: event)
    }
}

final class ProcessHoverOutlineView: NSOutlineView {
    var onHoverRow: ((Int, NSRect) -> Void)?
    var onHoverEnd: (() -> Void)?
    var onActivateRow: ((Int) -> Void)?
    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        guard row >= 0, row < numberOfRows else {
            onHoverEnd?()
            return
        }
        onHoverRow?(row, rect(ofRow: row))
    }

    override func mouseExited(with event: NSEvent) {
        onHoverEnd?()
    }

    override func scrollWheel(with event: NSEvent) {
        onHoverEnd?()
        super.scrollWheel(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            onActivateRow?(selectedRow)
            return
        }
        super.keyDown(with: event)
    }
}

final class ProcessPreviewController: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private(set) var presentedIdentity: ProcessIdentity?
    private let titleLabel = NSTextField(labelWithString: "")
    private let metricsLabel = NSTextField(wrappingLabelWithString: "")
    private let parentLabel = NSTextField(wrappingLabelWithString: "")
    private let pathLabel = NSTextField(wrappingLabelWithString: "")
    private let freshnessLabel = NSTextField(labelWithString: "")
    private let containerView = NSView()

    override init() {
        super.init()
        let content = NSStackView(views: [titleLabel, metricsLabel, parentLabel, pathLabel, freshnessLabel])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = ProcessScopeAppearance.Spacing.control
        content.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        content.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        for label in [metricsLabel, parentLabel, pathLabel, freshnessLabel] {
            label.font = NSFont.systemFont(ofSize: 11)
            label.textColor = ProcessScopeAppearance.secondaryLabel
            label.lineBreakMode = .byTruncatingMiddle
            label.maximumNumberOfLines = 3
        }
        freshnessLabel.font = NSFont.systemFont(ofSize: 10)

        let controller = NSViewController()
        containerView.wantsLayer = true
        containerView.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            content.topAnchor.constraint(equalTo: containerView.topAnchor),
            content.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
            containerView.widthAnchor.constraint(equalToConstant: 310)
        ])
        controller.view = containerView

        popover.contentViewController = controller
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        if let defaultAppearance = NSAppearance(named: .aqua) {
            applyAppearance(defaultAppearance)
        }
    }

    func applyAppearance(_ appearance: NSAppearance) {
        containerView.appearance = appearance
        containerView.layer?.backgroundColor = ProcessScopeAppearance.cgColor(
            ProcessScopeAppearance.textBackground,
            for: appearance
        )
        titleLabel.textColor = ProcessScopeAppearance.label
        [metricsLabel, parentLabel, pathLabel, freshnessLabel].forEach {
            $0.textColor = ProcessScopeAppearance.secondaryLabel
        }
    }

    func show(record: ProcessRecord,
              aggregate: ProcessAggregate,
              parentDisplay: ProcessScopeParentDisplay,
              childCount: Int,
              snapshotDate: Date,
              relativeTo rect: NSRect,
              of view: NSView) {
        titleLabel.stringValue = "\(record.name)  (PID \(UIFormat.pid(record.pid)))"
        metricsLabel.stringValue = "自身: CPU \(UIFormat.cpu(record.cpuPercent)) · GPU \(UIFormat.gpu(record.gpuPercent)) · Footprint \(UIFormat.memory(record.footprintBytes)) · RSS \(UIFormat.memory(record.residentBytes))\n小計: CPU \(UIFormat.aggregateCPU(aggregate.cpuPercent, known: aggregate.cpuKnownCount, total: aggregate.processCount)) · GPU \(UIFormat.aggregateGPU(aggregate.gpuPercent, known: aggregate.gpuKnownCount, total: aggregate.processCount)) · Footprint \(UIFormat.aggregateMemory(aggregate.footprintBytes, known: aggregate.footprintKnownCount, total: aggregate.processCount)) · RSS \(UIFormat.aggregateMemory(aggregate.residentBytes, known: aggregate.residentKnownCount, total: aggregate.processCount))\n\(UIFormat.resourceTotalsTooltip)"
        parentLabel.stringValue = "親: \(parentDisplay.text)  ·  子 \(childCount)"
        pathLabel.stringValue = "実行ファイル: \(record.executablePath ?? UIFormat.missing)"
        freshnessLabel.stringValue = "\(UIFormat.date(snapshotDate)) のスナップショット（参照のみ）"

        if popover.isShown {
            popover.close()
        }
        presentedIdentity = record.identity
        popover.show(relativeTo: rect, of: view, preferredEdge: .maxY)
    }

    func close() {
        presentedIdentity = nil
        if popover.isShown { popover.close() }
    }

    func popoverDidClose(_ notification: Notification) {
        presentedIdentity = nil
        // Keep the controller and its content alive for reuse.
    }

    var interactionProbeIsShown: Bool { popover.isShown }
}
