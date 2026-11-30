import AppKit

final class HostMetersView: NSView {
    private let statusLabel = NSTextField(labelWithString: "初回サンプルを収集中…")
    private let stack = NSStackView()
    private let cpu = HostMeterView(color: .systemBlue)
    private let memory = HostMeterView(color: .systemPurple)
    private let gpu = HostMeterView(color: .systemGreen)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .systemFont(ofSize: 10)
        statusLabel.textColor = ProcessScopeAppearance.caption
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setAccessibilityLabel("監視状態")
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.distribution = .fillEqually
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        [cpu, memory, gpu].forEach(stack.addArrangedSubview)
        addSubview(statusLabel)
        addSubview(stack)
        NSLayoutConstraint.activate([
            statusLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            statusLabel.widthAnchor.constraint(equalToConstant: 230),
            stack.leadingAnchor.constraint(equalTo: statusLabel.trailingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            cpu.widthAnchor.constraint(equalTo: memory.widthAnchor),
            memory.widthAnchor.constraint(equalTo: gpu.widthAnchor),
            cpu.widthAnchor.constraint(greaterThanOrEqualToConstant: 118)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Mac全体の使用率")
        applyAppearance(effectiveAppearance)
    }

    required init?(coder: NSCoder) { nil }

    func apply(_ presentation: ProcessFooterPresentation) {
        if statusLabel.stringValue != presentation.statusText {
            statusLabel.stringValue = presentation.statusText
        }
        statusLabel.toolTip = presentation.statusHelp
        statusLabel.setAccessibilityValue(presentation.statusText)
        statusLabel.setAccessibilityHelp(presentation.statusHelp)
        toolTip = presentation.toolTip
        cpu.apply(presentation.cpu)
        memory.apply(presentation.memory)
        gpu.apply(presentation.gpu)
    }

    func showNotice(_ message: String) {
        statusLabel.stringValue = message
        statusLabel.toolTip = message
        statusLabel.setAccessibilityHelp(message)
        setAccessibilityValue(message)
    }

    var meterBarWidths: [CGFloat] { [cpu.barWidth, memory.barWidth, gpu.barWidth] }

    /// Read-only AppKit probe for tests that must observe the actual footer
    /// label after a navigation update, rather than only its pure presentation.
    var interactionProbeStatusText: String { statusLabel.stringValue }

    func applyAppearance(_ appearance: NSAppearance) {
        statusLabel.textColor = ProcessScopeAppearance.caption
        cpu.applyAppearance(appearance)
        memory.applyAppearance(appearance)
        gpu.applyAppearance(appearance)
    }
}

private final class HostMeterView: NSView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "—")
    private let bar: HostMeterBar

    init(color: NSColor) {
        bar = HostMeterBar(color: color)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 10, weight: .medium)
        titleLabel.textColor = ProcessScopeAppearance.caption
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        valueLabel.alignment = .right
        [titleLabel, bar, valueLabel].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            addSubview($0)
        }
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.widthAnchor.constraint(equalToConstant: 34),
            bar.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 5),
            bar.centerYAnchor.constraint(equalTo: centerYAnchor),
            bar.heightAnchor.constraint(equalToConstant: 5),
            valueLabel.leadingAnchor.constraint(equalTo: bar.trailingAnchor, constant: 5),
            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            valueLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            valueLabel.widthAnchor.constraint(equalToConstant: 42)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.valueIndicator)
    }

    required init?(coder: NSCoder) { nil }

    func apply(_ meter: ProcessFooterPresentation.Meter) {
        if titleLabel.stringValue != meter.title { titleLabel.stringValue = meter.title }
        if valueLabel.stringValue != meter.valueText { valueLabel.stringValue = meter.valueText }
        bar.setPercent(meter.percent)
        toolTip = meter.help
        setAccessibilityLabel("Mac全体の\(meter.title)使用率")
        setAccessibilityValue(meter.valueText)
        setAccessibilityHelp(meter.help)
    }

    var barWidth: CGFloat { bar.frame.width }

    func applyAppearance(_ appearance: NSAppearance) {
        titleLabel.textColor = ProcessScopeAppearance.caption
        valueLabel.textColor = ProcessScopeAppearance.label
        bar.applyAppearance(appearance)
    }
}

private final class HostMeterBar: NSView {
    private let color: NSColor
    private var percent: Double?
    private var resolvedColor: NSColor
    private var resolvedTrackColor: NSColor = .quaternaryLabelColor

    init(color: NSColor) {
        self.color = color
        resolvedColor = color
        super.init(frame: .zero)
        wantsLayer = true
        applyAppearance(effectiveAppearance)
    }

    required init?(coder: NSCoder) { nil }

    func setPercent(_ value: Double?) {
        let valid = value.flatMap { $0.isFinite && (0...100).contains($0) ? $0 : nil }
        guard valid != percent else { return }
        percent = valid
        needsDisplay = true
    }

    func applyAppearance(_ appearance: NSAppearance) {
        resolvedColor = ProcessScopeAppearance.resolvedColor(color, for: appearance)
        resolvedTrackColor = ProcessScopeAppearance.resolvedColor(.quaternaryLabelColor, for: appearance)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: 2.5, yRadius: 2.5)
        resolvedTrackColor.setFill()
        path.fill()
        guard let percent else { return }
        let width = bounds.width * CGFloat(percent / 100)
        guard width > 0 else { return }
        resolvedColor.setFill()
        NSBezierPath(roundedRect: NSRect(x: bounds.minX, y: bounds.minY, width: width, height: bounds.height), xRadius: 2.5, yRadius: 2.5).fill()
    }
}
