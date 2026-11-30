import AppKit
import ProcessCore

final class ProcessPinCellView: NSTableCellView {
    private let button = NSButton()
    private var actionHandler: (() -> Void)?
    private var configuredPinned: Bool?
    private var configuredIdentity: ProcessIdentity?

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
        button.contentTintColor = configuredPinned == true
            ? ProcessScopeAppearance.controlAccent
            : ProcessScopeAppearance.secondaryLabel
    }

    private func configure() {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.bezelStyle = .inline
        button.isBordered = true
        button.showsBorderOnlyWhileMouseInside = true
        button.focusRingType = .default
        button.font = NSFont.systemFont(ofSize: 13)
        button.target = self
        button.action = #selector(pressed(_:))
        addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: centerXAnchor),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
            button.widthAnchor.constraint(equalToConstant: 24),
            button.heightAnchor.constraint(equalToConstant: 22)
        ])
    }

    func configure(pinned: Bool,
                   identity: ProcessIdentity? = nil,
                   action: @escaping () -> Void) {
        let identityChanged: Bool
        if let identity {
            identityChanged = configuredIdentity != identity
            configuredIdentity = identity
        } else {
            identityChanged = true
            configuredIdentity = nil
        }
        if identityChanged || actionHandler == nil {
            actionHandler = action
        }
        if configuredPinned != pinned {
            button.title = ""
            let symbol = pinned ? "pin.fill" : "pin"
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.image?.isTemplate = true
            button.image = button.image?.withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
            button.toolTip = pinned ? "ピン留めを解除" : "ピン留め（最大8件）"
            button.setAccessibilityLabel(pinned ? "ピン留めを解除" : "ピン留め")
            button.setAccessibilityValue(pinned ? "ピン留め済み" : "ピン留めなし")
            button.contentTintColor = pinned ? ProcessScopeAppearance.controlAccent : ProcessScopeAppearance.secondaryLabel
            configuredPinned = pinned
        }
    }

    @objc private func pressed(_ sender: NSButton) {
        actionHandler?()
    }
}
