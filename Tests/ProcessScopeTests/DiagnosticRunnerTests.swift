import AppKit
import XCTest
@testable import ProcessScope

final class DiagnosticRunnerTests: XCTestCase {
    func testAppearanceArgumentsLaunchGUIWithoutPersistingASetting() {
        assertAppearance("light", expected: .aqua)
        assertAppearance("dark", expected: .darkAqua)
    }

    func testNoAppearanceArgumentKeepsSystemAppearance() {
        switch DiagnosticRunner.run(arguments: ["ProcessScope"]) {
        case let .launchGUI(appearance): XCTAssertNil(appearance)
        case .exit: XCTFail("plain launch should start the GUI")
        }
    }

    func testUIValidationFlagLaunchesGUIWithoutBecomingAProductSetting() {
        switch DiagnosticRunner.run(arguments: ["ProcessScope", "--ui-validation"]) {
        case let .launchGUI(appearance): XCTAssertNil(appearance)
        case .exit: XCTFail("UI validation flag should only enable the GUI validation menu")
        }
    }

    private func assertAppearance(_ value: String,
                                  expected: NSAppearance.Name,
                                  file: StaticString = #filePath,
                                  line: UInt = #line) {
        switch DiagnosticRunner.run(arguments: ["ProcessScope", "--appearance", value]) {
        case let .launchGUI(appearance): XCTAssertEqual(appearance, expected, file: file, line: line)
        case .exit: XCTFail("appearance launch should start the GUI", file: file, line: line)
        }
    }
}
