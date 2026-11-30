import AppKit

/// A small, reusable NSTableView cell.  Keeping the label in one view lets the
/// table reuse cells even when the process list is large.
final class ProcessTableCellView: NSTableCellView {
    private let valueLabel: NSTextField
    private var configuredText: String?
    private var configuredAlignment: NSTextAlignment?
    private var configuredTruncatesMiddle = false
    private var hasConfiguredTruncation = false
    private var configuredMissing: Bool?

    override init(frame frameRect: NSRect) {
        valueLabel = NSTextField(labelWithString: "")
        super.init(frame: frameRect)

        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.cell?.usesSingleLineMode = true
        valueLabel.cell?.wraps = false
        addSubview(valueLabel)

        NSLayoutConstraint.activate([
            valueLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            valueLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        valueLabel = NSTextField(labelWithString: "")
        super.init(coder: coder)

        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(valueLabel)
        NSLayoutConstraint.activate([
            valueLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            valueLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance(effectiveAppearance)
    }

    func applyAppearance(_ appearance: NSAppearance) {
        valueLabel.textColor = configuredMissing == true
            ? ProcessScopeAppearance.secondaryLabel
            : ProcessScopeAppearance.label
    }

    func configure(text: String, alignment: NSTextAlignment = .left, truncatesMiddle: Bool = false, help: String? = nil) {
        if configuredText != text {
            valueLabel.stringValue = text
            configuredText = text
        }
        if configuredAlignment != alignment {
            valueLabel.alignment = alignment
            configuredAlignment = alignment
        }
        if !hasConfiguredTruncation || configuredTruncatesMiddle != truncatesMiddle {
            valueLabel.lineBreakMode = truncatesMiddle ? .byTruncatingMiddle : .byTruncatingTail
            configuredTruncatesMiddle = truncatesMiddle
            hasConfiguredTruncation = true
        }
        let isMissing = text == UIFormat.missing
        if configuredMissing != isMissing {
            valueLabel.textColor = isMissing ? ProcessScopeAppearance.secondaryLabel : ProcessScopeAppearance.label
            configuredMissing = isMissing
        }
        toolTip = help
        valueLabel.toolTip = help
        if let help { setAccessibilityHelp(help) }
    }
}
