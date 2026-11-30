import AppKit
import ProcessCore

final class ProcessOutlineCellView: NSTableCellView {
    private let iconView = NSImageView()
    private let valueLabel = NSTextField(labelWithString: "")
    private let arrowButton = NSButton()
    private var arrowAction: (() -> Void)?
    private var configuredIcon: NSImage?
    private var iconAssignmentCount = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance(effectiveAppearance)
    }

    func applyAppearance(_ appearance: NSAppearance) {
        valueLabel.textColor = ProcessScopeAppearance.label
        arrowButton.contentTintColor = ProcessScopeAppearance.controlAccent
    }

    private func configure() {
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.imageAlignment = .alignCenter
        iconView.setAccessibilityElement(false)

        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        valueLabel.lineBreakMode = .byTruncatingMiddle
        valueLabel.cell?.usesSingleLineMode = true
        valueLabel.cell?.wraps = false

        arrowButton.translatesAutoresizingMaskIntoConstraints = false
        arrowButton.bezelStyle = .inline
        arrowButton.isBordered = true
        arrowButton.showsBorderOnlyWhileMouseInside = true
        arrowButton.focusRingType = .default
        arrowButton.image = NSImage(systemSymbolName: "arrow.right", accessibilityDescription: "チェーンの中心へ移動")
        arrowButton.image?.isTemplate = true
        arrowButton.image = arrowButton.image?.withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        arrowButton.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        arrowButton.target = self
        arrowButton.action = #selector(pressed(_:))
        arrowButton.toolTip = "このプロセスをチェーンの中心にする"
        addSubview(iconView)
        addSubview(valueLabel)
        addSubview(arrowButton)
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),
            valueLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 4),
            valueLabel.trailingAnchor.constraint(equalTo: arrowButton.leadingAnchor, constant: -2),
            valueLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            arrowButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            arrowButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            arrowButton.widthAnchor.constraint(equalToConstant: 24)
        ])
    }

    func configure(name: String,
                   icon: NSImage?,
                   identity: ProcessIdentity,
                   help: String? = nil,
                   action: @escaping () -> Void) {
        if !sameIcon(configuredIcon, icon) {
            iconView.image = icon
            configuredIcon = icon
            iconAssignmentCount += 1
        }
        valueLabel.stringValue = name
        valueLabel.textColor = ProcessScopeAppearance.label
        toolTip = help
        valueLabel.toolTip = help
        valueLabel.setAccessibilityHelp(help ?? "")
        arrowAction = action
        arrowButton.setAccessibilityLabel("\(name) (PID \(UIFormat.pid(identity.pid)))をチェーンで表示")
        arrowButton.setAccessibilityValue("単一クリックでチェーンの中心へ移動")
    }

    var configuredIconForTesting: NSImage? { iconView.image }
    var iconAssignmentCountForTesting: Int { iconAssignmentCount }

    private func sameIcon(_ lhs: NSImage?, _ rhs: NSImage?) -> Bool {
        switch (lhs, rhs) {
        case (.none, .none): return true
        case let (.some(lhs), .some(rhs)): return lhs === rhs
        default: return false
        }
    }

    @objc private func pressed(_ sender: NSButton) {
        arrowAction?()
    }
}
