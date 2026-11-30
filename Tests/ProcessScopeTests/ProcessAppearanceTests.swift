import AppKit
import XCTest
@testable import ProcessScope

final class ProcessAppearanceTests: XCTestCase {
    func testSemanticColorsResolveToRequestedThemes() throws {
        let light = try XCTUnwrap(NSAppearance(named: .aqua))
        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))

        XCTAssertEqual(ProcessScopeAppearance.theme(for: light), .light)
        XCTAssertEqual(ProcessScopeAppearance.theme(for: dark), .dark)

        let lightLabel = ProcessScopeAppearance.resolvedColor(ProcessScopeAppearance.label, for: light)
        let darkLabel = ProcessScopeAppearance.resolvedColor(ProcessScopeAppearance.label, for: dark)
        let lightBackground = ProcessScopeAppearance.resolvedColor(ProcessScopeAppearance.textBackground, for: light)
        let darkBackground = ProcessScopeAppearance.resolvedColor(ProcessScopeAppearance.textBackground, for: dark)

        XCTAssertGreaterThanOrEqual(
            ProcessScopeAppearance.contrastRatio(
                foreground: lightLabel,
                background: lightBackground,
                for: light
            ),
            4.5
        )
        XCTAssertGreaterThanOrEqual(
            ProcessScopeAppearance.contrastRatio(
                foreground: darkLabel,
                background: darkBackground,
                for: dark
            ),
            4.5
        )
        let opaqueBlackRatio = ProcessScopeAppearance.contrastRatio(
            foreground: .black,
            background: lightBackground,
            for: light
        )
        let translucentBlackRatio = ProcessScopeAppearance.contrastRatio(
            foreground: NSColor.black.withAlphaComponent(0.5),
            background: lightBackground,
            for: light
        )
        XCTAssertGreaterThan(translucentBlackRatio, 1)
        XCTAssertLessThan(translucentBlackRatio, opaqueBlackRatio)
        XCTAssertNotEqual(rgb(lightLabel), rgb(darkLabel))
        XCTAssertNotEqual(rgb(lightBackground), rgb(darkBackground))
    }

    func testSecondaryLabelCaptionContrastIsMeasuredAfterAlphaResolution() throws {
        let cases: [(String, NSAppearance.Name)] = [("light", .aqua), ("dark", .darkAqua)]
        for (name, appearanceName) in cases {
            let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
            let background = ProcessScopeAppearance.resolvedColor(ProcessScopeAppearance.textBackground, for: appearance)
            let secondary = ProcessScopeAppearance.contrastRatio(
                foreground: ProcessScopeAppearance.secondaryLabel,
                background: background,
                for: appearance
            )
            let caption = ProcessScopeAppearance.contrastRatio(
                foreground: ProcessScopeAppearance.caption,
                background: background,
                for: appearance
            )
            print("ProcessScopeAppearance \(name) secondaryLabel/caption contrast=\(secondary)")
            print("ProcessScopeAppearance \(name) readable caption contrast=\(caption)")
            XCTAssertGreaterThan(secondary, 1, "resolved secondary caption contrast must be measurable")
            XCTAssertGreaterThanOrEqual(caption, 4.5, "important captions use the readable semantic color")
        }
    }

    private func rgb(_ color: NSColor) -> [CGFloat] {
        [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent]
    }

    func testAppearanceValidationResultRequiresAllStateChecks() {
        let passing = ProcessScopeAppearanceValidationResult(
            lightTheme: .light,
            darkTheme: .dark,
            returnedLightTheme: .light,
            queryPreserved: true,
            selectionPreserved: true,
            expansionPreserved: true,
            scrollPreserved: true,
            historyPreserved: true,
            pausePreserved: true
        )
        XCTAssertTrue(passing.passed)

        let failing = ProcessScopeAppearanceValidationResult(
            lightTheme: .light,
            darkTheme: .dark,
            returnedLightTheme: .light,
            queryPreserved: true,
            selectionPreserved: false,
            expansionPreserved: true,
            scrollPreserved: true,
            historyPreserved: true,
            pausePreserved: true
        )
        XCTAssertFalse(failing.passed)
    }
}
