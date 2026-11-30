import XCTest
@testable import ProcessScope
import ProcessCore

final class ProcessInteractionTests: XCTestCase {
    func testPinLimitFeedbackPreservesEightPinsAndExplainsLimit() {
        let state = ProcessScopeUIState()
        let identities = (0..<9).map { offset in
            ProcessIdentity(pid: Int32(1_000 + offset), startMicroseconds: UInt64(offset + 1))
        }

        for identity in identities.prefix(8) {
            XCTAssertEqual(state.togglePin(identity), .pinned)
        }
        XCTAssertEqual(state.pinned.count, 8)

        XCTAssertEqual(state.togglePin(identities[8]), .limitReached)
        XCTAssertEqual(state.pinned.count, 8)
        XCTAssertTrue(ProcessPinFeedback.limitReached.contains("8件"))
        XCTAssertTrue(ProcessPinFeedback.limitReached.contains("解除"))

        XCTAssertEqual(state.togglePin(identities[0]), .unpinned)
        XCTAssertEqual(state.pinned.count, 7)
        XCTAssertEqual(state.togglePin(identities[8]), .pinned)
        XCTAssertEqual(state.pinned.count, 8)
    }
}
