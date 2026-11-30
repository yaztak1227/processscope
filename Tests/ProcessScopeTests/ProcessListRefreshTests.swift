import XCTest
@testable import ProcessScope
import ProcessCore

final class ProcessListRefreshTests: XCTestCase {
    private func identity(_ pid: Int32) -> ProcessIdentity {
        ProcessIdentity(pid: pid, startMicroseconds: UInt64(pid))
    }

    func testInitialOrChangedIdentityOrderRequiresFullReload() {
        let old = [identity(1), identity(2)]
        let changed = [identity(2), identity(1)]

        XCTAssertEqual(
            ProcessListRefreshDecision.make(
                hasAppliedRows: false,
                oldIdentityOrder: [],
                newIdentityOrder: old,
                snapshotChanged: true,
                pinStateChanged: false
            ),
            .reloadAll
        )
        XCTAssertEqual(
            ProcessListRefreshDecision.make(
                hasAppliedRows: true,
                oldIdentityOrder: old,
                newIdentityOrder: changed,
                snapshotChanged: true,
                pinStateChanged: false
            ),
            .reloadAll
        )
    }

    func testStableRowsRefreshOnlyVisibleCellsWhenSnapshotChanges() {
        let rows = [identity(1), identity(2)]

        XCTAssertEqual(
            ProcessListRefreshDecision.make(
                hasAppliedRows: true,
                oldIdentityOrder: rows,
                newIdentityOrder: rows,
                snapshotChanged: true,
                pinStateChanged: false
            ),
            .reloadVisible
        )
    }

    func testSelectionOnlyUpdateDoesNotReloadTableCells() {
        let rows = [identity(1), identity(2)]

        XCTAssertEqual(
            ProcessListRefreshDecision.make(
                hasAppliedRows: true,
                oldIdentityOrder: rows,
                newIdentityOrder: rows,
                snapshotChanged: false,
                pinStateChanged: false
            ),
            .keep
        )
    }

    func testPinChangeRefreshesVisibleCellsWithoutRebuildingRows() {
        let rows = [identity(1), identity(2)]

        XCTAssertEqual(
            ProcessListRefreshDecision.make(
                hasAppliedRows: true,
                oldIdentityOrder: rows,
                newIdentityOrder: rows,
                snapshotChanged: false,
                pinStateChanged: true
            ),
            .reloadVisible
        )
    }

    func testPIDFormattingDoesNotAddGroupingSeparators() {
        XCTAssertEqual(UIFormat.pid(12_345), "12345")
        XCTAssertEqual(UIFormat.pid(-12_345), "-12345")
        XCTAssertEqual(UIFormat.integer(nil), UIFormat.missing)
    }

    @MainActor
    func testExplicitMetricAndSortRevealTopWhileSnapshotRefreshPreservesScrollAndSelection() throws {
        var records: [ProcessRecord] = []
        for index in 1...40 {
            let pid = Int32(index)
            let record = ProcessRecord(
                identity: identity(pid),
                parentPID: 0,
                name: String(format: "process-%02d", index),
                user: "tester",
                cpuPercent: Double(index),
                footprintBytes: UInt64(index) * 1_024,
                residentBytes: UInt64(index) * 512,
                threadCount: 1,
                startDate: Date(timeIntervalSinceReferenceDate: 1),
                executablePath: nil,
                commandLine: nil,
                status: "running",
                gpuPercent: Double(index),
                gpuTimeNanoseconds: UInt64(index) * 1_000
            )
            records.append(record)
        }
        let firstSnapshot = ProcessSnapshot(
            processes: records,
            timestamp: Date(timeIntervalSinceReferenceDate: 10),
            collectionMilliseconds: 1
        )
        let state = ProcessScopeUIState()
        state.snapshot = firstSnapshot
        state.graph = ProcessGraphIndex(snapshot: firstSnapshot)
        state.excludesOwnProcess = false

        let controller = ProcessListViewController()
        controller.view.frame = NSRect(x: 0, y: 0, width: 360, height: 220)
        controller.view.layoutSubtreeIfNeeded()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 220),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = controller
        window.layoutIfNeeded()
        controller.update(snapshot: firstSnapshot, graph: state.graph, state: state)
        controller.view.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()

        func assertFirstRowBelowHeader(_ context: String, file: StaticString = #filePath, line: UInt = #line) {
            let geometry = controller.interactionProbeGeometry()
            XCTAssertLessThanOrEqual(
                geometry.rowZeroInWindow.maxY,
                geometry.headerInWindow.minY + 0.5,
                "row 0 must be fully below the fixed header (\(context)): \(geometry)",
                file: file,
                line: line
            )
            XCTAssertGreaterThanOrEqual(
                geometry.rowZeroInWindow.minY,
                geometry.contentFrame.minY - 0.5,
                "row 0 must remain inside the content viewport (\(context)): \(geometry)",
                file: file,
                line: line
            )
            assertNameColumnAligned(context, file: file, line: line)
        }

        func assertNameColumnAligned(_ context: String, file: StaticString = #filePath, line: UInt = #line) {
            let geometry = controller.interactionProbeGeometry()
            XCTAssertEqual(
                geometry.nameColumnInWindow.minX,
                geometry.nameHeaderInWindow.minX,
                accuracy: 0.5,
                "name column body/header must stay horizontally aligned (\(context))",
                file: file,
                line: line
            )
        }
        assertFirstRowBelowHeader("startup")

        let retainedIdentity = identity(20)
        controller.interactionProbeSelect(retainedIdentity)
        controller.interactionProbeScroll(to: NSPoint(x: 120, y: 420))
        XCTAssertGreaterThan(controller.interactionProbeValues().origin.y, 0)

        for mode in [ProcessResourceMode.cpu, .gpu, .memory] {
            controller.setResourceMode(mode)
            controller.view.layoutSubtreeIfNeeded()
            window.layoutIfNeeded()
            assertFirstRowBelowHeader("\(mode) resource mode")
        }
        var values = controller.interactionProbeValues()
        XCTAssertEqual(values.origin.x, 0, accuracy: 0.5, "explicit resource mode changes reveal the leading column")
        XCTAssertEqual(values.visibleRows.location, 0)
        XCTAssertEqual(values.selectedIdentity, retainedIdentity)

        controller.interactionProbeScroll(to: NSPoint(x: 90, y: 360))
        let refreshOrigin = controller.interactionProbeValues().origin
        XCTAssertGreaterThan(refreshOrigin.y, 0)
        controller.setResourceMode(.memory)
        let sameModeValues = controller.interactionProbeValues()
        XCTAssertEqual(sameModeValues.origin.x, refreshOrigin.x, accuracy: 0.5)
        XCTAssertEqual(sameModeValues.origin.y, refreshOrigin.y, accuracy: 0.5)
        assertNameColumnAligned("same resource mode")

        let refreshedSnapshot = ProcessSnapshot(
            processes: records,
            timestamp: Date(timeIntervalSinceReferenceDate: 12),
            collectionMilliseconds: 1
        )
        state.snapshot = refreshedSnapshot
        state.graph = ProcessGraphIndex(snapshot: refreshedSnapshot)
        controller.update(snapshot: refreshedSnapshot, graph: state.graph, state: state)
        controller.view.layoutSubtreeIfNeeded()
        values = controller.interactionProbeValues()
        XCTAssertEqual(values.origin.x, refreshOrigin.x, accuracy: 0.5)
        XCTAssertEqual(values.origin.y, refreshOrigin.y, accuracy: 0.5)
        XCTAssertEqual(values.selectedIdentity, retainedIdentity)
        assertNameColumnAligned("ordinary snapshot refresh")

        controller.interactionProbeSort(column: "name", ascending: false)
        controller.view.layoutSubtreeIfNeeded()
        values = controller.interactionProbeValues()
        XCTAssertEqual(values.origin.x, 0, accuracy: 0.5)
        XCTAssertEqual(values.visibleRows.location, 0)
        XCTAssertEqual(values.selectedIdentity, retainedIdentity)
        assertFirstRowBelowHeader("explicit name sort")

        window.setContentSize(NSSize(width: 480, height: 300))
        window.layoutIfNeeded()
        controller.view.layoutSubtreeIfNeeded()
        assertFirstRowBelowHeader("window resize")
    }
}
