import AppKit

/// Semantic visual tokens for the AppKit surface.  The colors remain dynamic
/// NSColors; layer-backed surfaces must resolve them again when the effective
/// appearance changes.
enum ProcessScopeAppearance {
    enum Theme: String, Codable, Equatable {
        case light
        case dark
        case system
    }

    static var windowBackground: NSColor { .windowBackgroundColor }
    static var controlBackground: NSColor { .controlBackgroundColor }
    static var textBackground: NSColor { .textBackgroundColor }
    static var label: NSColor { .labelColor }
    static var secondaryLabel: NSColor { .secondaryLabelColor }
    /// Important small UI text must remain readable on the data background;
    /// the native secondary label is below 4.5:1 in light appearance here.
    static var caption: NSColor { .labelColor }
    static var separator: NSColor { .separatorColor }
    static var controlAccent: NSColor { .controlAccentColor }
    static var selected: NSColor { NSColor.selectedControlColor.withAlphaComponent(0.18) }
    static var focus: NSColor { .keyboardFocusIndicatorColor }
    static var disabled: NSColor { .disabledControlTextColor }

    enum Radius {
        static let control: CGFloat = 6
        static let panel: CGFloat = 8
    }

    enum Spacing {
        static let compact: CGFloat = 2
        static let control: CGFloat = 4
        static let section: CGFloat = 8
    }

    static func theme(for appearance: NSAppearance) -> Theme {
        switch appearance.bestMatch(from: [.aqua, .darkAqua]) {
        case .some(.aqua): return .light
        case .some(.darkAqua): return .dark
        default: return .system
        }
    }

    static func resolvedColor(_ color: NSColor, for appearance: NSAppearance) -> NSColor {
        var resolved = color
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.deviceRGB) ?? color
        }
        return resolved
    }

    static func cgColor(_ color: NSColor, for appearance: NSAppearance) -> CGColor {
        resolvedColor(color, for: appearance).cgColor
    }

    static func contrastRatio(foreground: NSColor,
                              background: NSColor,
                              for appearance: NSAppearance) -> CGFloat {
        let foreground = resolvedColor(foreground, for: appearance)
        let background = resolvedColor(background, for: appearance)
        guard let foregroundRGB = rgbComponents(of: foreground),
              let backgroundRGB = rgbComponents(of: background) else {
            return 1
        }
        let opaqueBackground = composite(backgroundRGB, over: (1, 1, 1, 1))
        let opaqueForeground = composite(
            foregroundRGB,
            over: (opaqueBackground.0, opaqueBackground.1, opaqueBackground.2, 1)
        )
        let foregroundLuminance = relativeLuminance(opaqueForeground)
        let backgroundLuminance = relativeLuminance(opaqueBackground)
        let lighter = max(foregroundLuminance, backgroundLuminance)
        let darker = min(foregroundLuminance, backgroundLuminance)
        return (lighter + 0.05) / (darker + 0.05)
    }

    private static func rgbComponents(of color: NSColor) -> (CGFloat, CGFloat, CGFloat, CGFloat)? {
        let color = color.usingColorSpace(.deviceRGB) ?? color
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return (red, green, blue, alpha)
    }

    private static func composite(_ color: (CGFloat, CGFloat, CGFloat, CGFloat),
                                  over backdrop: (CGFloat, CGFloat, CGFloat, CGFloat)) -> (CGFloat, CGFloat, CGFloat) {
        let remainingAlpha = 1 - color.3
        return (
            color.0 * color.3 + backdrop.0 * remainingAlpha,
            color.1 * color.3 + backdrop.1 * remainingAlpha,
            color.2 * color.3 + backdrop.2 * remainingAlpha
        )
    }

    private static func relativeLuminance(_ components: (CGFloat, CGFloat, CGFloat)) -> CGFloat {
        func linear(_ value: CGFloat) -> CGFloat {
            value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(components.0)
            + 0.7152 * linear(components.1)
            + 0.0722 * linear(components.2)
    }
}

/// Root view used to forward AppKit's effective-appearance change to the
/// controller.  This does not force a product appearance and has no timer.
final class ProcessScopeAppearanceRootView: NSView {
    var onEffectiveAppearanceChange: ((NSAppearance) -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onEffectiveAppearanceChange?(effectiveAppearance)
    }
}

struct ProcessScopeAppearanceValidationResult: Codable, Equatable {
    let lightTheme: ProcessScopeAppearance.Theme
    let darkTheme: ProcessScopeAppearance.Theme
    let returnedLightTheme: ProcessScopeAppearance.Theme
    let queryPreserved: Bool
    let selectionPreserved: Bool
    let expansionPreserved: Bool
    let scrollPreserved: Bool
    let historyPreserved: Bool
    let pausePreserved: Bool

    var passed: Bool {
        lightTheme == .light
            && darkTheme == .dark
            && returnedLightTheme == .light
            && queryPreserved
            && selectionPreserved
            && expansionPreserved
            && scrollPreserved
            && historyPreserved
            && pausePreserved
    }
}
