import AppKit
import ProcessCore

/// Name cell shared by the table and outline views.  The arrow is an action
/// affordance, while row selection remains a separate gesture.
final class ProcessArrowCellView: NSTableCellView {
    private let iconView = NSImageView()
    private let valueLabel = NSTextField(labelWithString: "")
    private let arrowButton = NSButton()
    private var arrowAction: (() -> Void)?
    private var configuredName: String?
    private var configuredIdentity: ProcessIdentity?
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
        valueLabel.textColor = configuredName == UIFormat.missing
            ? ProcessScopeAppearance.secondaryLabel
            : ProcessScopeAppearance.label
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
        arrowButton.setButtonType(.momentaryPushIn)
        arrowButton.target = self
        arrowButton.action = #selector(arrowPressed(_:))
        arrowButton.toolTip = "このプロセスをチェーンの中心にする"

        addSubview(iconView)
        addSubview(valueLabel)
        addSubview(arrowButton)
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),
            valueLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 4),
            valueLabel.trailingAnchor.constraint(equalTo: arrowButton.leadingAnchor, constant: -3),
            valueLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            arrowButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            arrowButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            arrowButton.widthAnchor.constraint(equalToConstant: 24)
        ])
    }

    func configure(name: String,
                   icon: NSImage?,
                   identity: ProcessIdentity,
                   help: String? = nil,
                   action: @escaping () -> Void) {
        let nameChanged = configuredName != name
        let identityChanged = configuredIdentity != identity
        if !sameIcon(configuredIcon, icon) {
            iconView.image = icon
            configuredIcon = icon
            iconAssignmentCount += 1
        }
        toolTip = help
        valueLabel.toolTip = help
        valueLabel.setAccessibilityHelp(help ?? "")
        if nameChanged {
            valueLabel.stringValue = name
            valueLabel.textColor = name == UIFormat.missing ? ProcessScopeAppearance.secondaryLabel : ProcessScopeAppearance.label
            configuredName = name
        }
        if identityChanged || arrowAction == nil {
            arrowAction = action
            configuredIdentity = identity
        }
        if nameChanged || identityChanged {
            arrowButton.setAccessibilityLabel("\(name) (PID \(UIFormat.pid(identity.pid)))をチェーンで表示")
            arrowButton.setAccessibilityValue("単一クリックでチェーンの中心へ移動")
        }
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

    @objc private func arrowPressed(_ sender: NSButton) {
        arrowAction?()
    }
}
