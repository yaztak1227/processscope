import XCTest
@testable import ProcessScope
import ProcessCore
import AppKit

final class ProcessNavigationTests: XCTestCase {
    func testUIContextHistorySeparatesTargetTabAndDetailAndBranchesForwardState() {
        let center = ProcessIdentity(pid: 101, startMicroseconds: 1)
        let next = ProcessIdentity(pid: 202, startMicroseconds: 2)
        let selected = ProcessIdentity(pid: 303, startMicroseconds: 3)
        let list = ProcessScopeNavigationKey(identity: center, selectedTab: .list, detailIdentity: selected)
        let chain = ProcessScopeNavigationKey(identity: center, selectedTab: .chain, detailIdentity: center)
        let historyTab = ProcessScopeNavigationKey(identity: next, selectedTab: .history, detailIdentity: next)

        var navigation = ProcessScopeNavigationHistory()
        navigation.reset(list)
        XCTAssertFalse(navigation.canGoBack)
        XCTAssertFalse(navigation.append(list))
        XCTAssertTrue(navigation.append(chain))
        XCTAssertTrue(navigation.append(historyTab))
        XCTAssertTrue(navigation.canGoBack)

        XCTAssertTrue(navigation.goBack())
        XCTAssertEqual(navigation.currentKey, chain)
        XCTAssertTrue(navigation.goBack())
        XCTAssertEqual(navigation.currentKey, list)
        XCTAssertTrue(navigation.goForward())
        XCTAssertEqual(navigation.currentKey, chain)

        let branch = ProcessScopeNavigationKey(identity: selected, selectedTab: .list, detailIdentity: selected)
        XCTAssertTrue(navigation.append(branch))
        XCTAssertFalse(navigation.canGoForward)
        XCTAssertEqual(navigation.currentKey, branch)
    }

    func testSelectionAndChainCenterRemainSeparate() {
        let center = ProcessIdentity(pid: 401, startMicroseconds: 4)
        let selected = ProcessIdentity(pid: 402, startMicroseconds: 5)
        let state = ProcessScopeUIState()

        state.navigation.focus(center)
        state.detailIdentity = selected
        state.navigation.selectedTab = .chain

        XCTAssertEqual(state.navigation.selectedIdentity, center)
        XCTAssertEqual(state.detailIdentity, selected)
    }

    func testListQueryIsRetainedWhenTheVisibleScopeChanges() {
        let state = ProcessScopeUIState()
        state.query = "launchd"
        state.navigation.selectedTab = .chain

        state.showList(for: .applications)

        XCTAssertEqual(state.query, "launchd")
        XCTAssertEqual(state.navigation.selectedTab, .list)
        XCTAssertEqual(state.filter, .applications)
    }

    func testFooterUsesCurrentScopeMeaningAndLastSampleWithoutUsingFallbackCount() {
        let sampleDate = Date(timeIntervalSinceReferenceDate: 1_234)
        let snapshot = ProcessSnapshot(
            processes: [],
            timestamp: sampleDate,
            collectionMilliseconds: 1
        )

        let list = ProcessFooterPresentation.make(
            snapshot: snapshot,
            displayedCount: 99,
            paused: false,
            scope: .list(displayedCount: 2, observedCount: 5),
            samplingState: .monitoring,
            lastSampleDate: sampleDate
        )
        XCTAssertTrue(list.statusText.contains("一覧 2/5件"))
        XCTAssertFalse(list.statusText.contains("表示 99"))
        XCTAssertTrue(list.statusText.contains(UIFormat.axisTime(sampleDate)))
        XCTAssertTrue(list.statusHelp.contains("一覧 表示 2 / 観測 5 件"))
        XCTAssertTrue(list.statusHelp.contains("最終採取"))

        let chain = ProcessFooterPresentation.make(
            snapshot: snapshot,
            displayedCount: 0,
            paused: false,
            scope: .chain(nodeCount: 7),
            samplingState: .waitingForSample,
            lastSampleDate: sampleDate
        )
        XCTAssertTrue(chain.statusText.contains("次サンプル待ち"))
        XCTAssertTrue(chain.statusText.contains("チェーン 7ノード"))
        XCTAssertTrue(chain.statusHelp.contains("再表示後の次サンプル待ち"))
        XCTAssertTrue(chain.statusHelp.contains("チェーン 表示 7 ノード"))
        XCTAssertFalse(chain.statusText.contains("一覧"))

        let history = ProcessFooterPresentation.make(
            snapshot: snapshot,
            displayedCount: 0,
            paused: true,
            scope: .history(trackedCount: 3, eventCount: 11),
            samplingState: .paused,
            lastSampleDate: sampleDate
        )
        XCTAssertTrue(history.statusText.contains("停止中"))
        XCTAssertTrue(history.statusText.contains("履歴 追跡3/イベント11"))
        XCTAssertTrue(history.statusHelp.contains("一時停止中"))
        XCTAssertTrue(history.statusHelp.contains("履歴 追跡 3 件 / イベント 11 件"))
    }

    func testHistoryStatusSeparatesPauseWaitMissingDisappearanceAndNoEvents() {
        XCTAssertEqual(ProcessHistoryStatus.make(
            isPaused: true,
            hasSnapshot: true,
            awaitingSample: false,
            trackedCount: 1,
            missingCount: 1,
            hasDisappearanceEvent: true,
            eventCount: 4
        ), .paused)
        XCTAssertEqual(ProcessHistoryStatus.make(
            isPaused: false,
            hasSnapshot: false,
            awaitingSample: false,
            trackedCount: 1,
            missingCount: 1,
            hasDisappearanceEvent: false,
            eventCount: 0
        ), .waitingForSample)
        XCTAssertEqual(ProcessHistoryStatus.make(
            isPaused: false,
            hasSnapshot: true,
            awaitingSample: false,
            trackedCount: 2,
            missingCount: 2,
            hasDisappearanceEvent: false,
            eventCount: 0
        ), .allMissing)
        XCTAssertEqual(ProcessHistoryStatus.make(
            isPaused: false,
            hasSnapshot: true,
            awaitingSample: false,
            trackedCount: 1,
            missingCount: 1,
            hasDisappearanceEvent: true,
            eventCount: 1
        ), .disappeared)
        XCTAssertEqual(ProcessHistoryStatus.make(
            isPaused: false,
            hasSnapshot: true,
            awaitingSample: false,
            trackedCount: 1,
            missingCount: 0,
            hasDisappearanceEvent: false,
            eventCount: 0
        ), .noEvents)
    }

    func testNoMatchStateRemovesTableChromeAndKeepsResetAction() {
        XCTAssertFalse(ProcessListEmptyState.noMatches(canReset: true).drawsTableChrome)
        XCTAssertFalse(ProcessListEmptyState.noMatches(canReset: false).drawsTableChrome)
        XCTAssertTrue(ProcessListEmptyState.hidden.drawsTableChrome)
        XCTAssertTrue(ProcessListNamePresentation.text(name: "A very long process name", hasSubtreeTotal: true).hasSuffix("[計]"))
    }

    @MainActor
    func testPausedChainActivationUpdatesRealFooterAndRevealsNameColumn() throws {
        let fixture = makeChainFixture()
        let controller = ProcessScopeViewController()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer {
            window.orderOut(nil)
            window.close()
            window.contentViewController = nil
        }
        window.contentViewController = controller
        controller.interactionProbeLoad(snapshot: fixture.snapshot, focus: fixture.root.identity, paused: true)
        window.layoutIfNeeded()
        controller.view.layoutSubtreeIfNeeded()

        XCTAssertEqual(controller.interactionProbeChainValues().rowCount, 33)
        XCTAssertEqual(controller.interactionProbeChainValues().origin.x, 0, accuracy: 0.5)

        // This calls the same Chain row activation closure used by the name
        // arrow/Return and double-click paths; no second snapshot is supplied.
        controller.interactionProbeActivateChain(identity: fixture.child.identity)
        window.layoutIfNeeded()
        controller.view.layoutSubtreeIfNeeded()

        let values = controller.interactionProbeChainValues()
        XCTAssertEqual(values.rowCount, 1)
        XCTAssertEqual(values.origin.x, 0, accuracy: 0.5)
        XCTAssertTrue(values.nameHeaderVisible, "the name header must remain inside the clip after a new center")
        XCTAssertTrue(values.nameCellVisible, "the target name cell must remain inside the clip after a new center")
        XCTAssertTrue(controller.interactionProbeFooterStatusText().contains("チェーン 1ノード"))
        XCTAssertFalse(controller.interactionProbeFooterStatusText().contains("一覧"))

        // Tab changes use the same latest snapshot while paused; the footer
        // must follow the current tab without waiting for a new sample.
        controller.interactionProbeSelectTab(.history)
        XCTAssertTrue(controller.interactionProbeFooterStatusText().contains("履歴"))
        XCTAssertFalse(controller.interactionProbeFooterStatusText().contains("一覧"))
    }

    @MainActor
    func testPausedContextMenuHistoryUpdatesFooterThroughTheNativeCallback() {
        let fixture = makeChainFixture()
        let controller = ProcessScopeViewController()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer {
            window.orderOut(nil)
            window.close()
            window.contentViewController = nil
        }
        window.contentViewController = controller
        controller.interactionProbeLoad(snapshot: fixture.snapshot, focus: fixture.root.identity, paused: true)
        controller.interactionProbeSelectTab(.list)
        let sampleDate = controller.interactionProbeLatestSnapshotTimestamp

        XCTAssertTrue(controller.interactionProbeFooterStatusText().contains("一覧"))
        XCTAssertTrue(controller.interactionProbeInvokeListMenuAction(
            title: "履歴を見る",
            identity: fixture.child.identity
        ))

        let footer = controller.interactionProbeFooterStatusText()
        XCTAssertTrue(footer.contains("停止中"))
        XCTAssertTrue(footer.contains("履歴 追跡1/イベント0"))
        XCTAssertFalse(footer.contains("一覧"))
        XCTAssertTrue(controller.interactionProbeHistorySummaryText.contains("対象: child0 (PID 2000)"))
        XCTAssertTrue(controller.interactionProbeHistorySummaryText.contains("停止中"))
        XCTAssertEqual(controller.interactionProbeLatestSnapshotTimestamp, sampleDate,
                       "context-menu navigation must not collect another snapshot")
    }

    @MainActor
    func testChainNavigationRestoresZeroAndNonZeroSavedOrigins() throws {
        let fixture = makeChainFixture()

        func makeController() -> (ProcessScopeViewController, NSWindow) {
            let controller = ProcessScopeViewController()
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                styleMask: [.titled, .resizable],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentViewController = controller
            controller.interactionProbeLoad(snapshot: fixture.snapshot, focus: fixture.root.identity, paused: true)
            window.layoutIfNeeded()
            controller.view.layoutSubtreeIfNeeded()
            return (controller, window)
        }

        do {
            let (controller, window) = makeController()
            defer {
                window.orderOut(nil)
                window.close()
                window.contentViewController = nil
            }

            controller.interactionProbeActivateChain(identity: fixture.child.identity)
            controller.interactionProbeScrollChain(to: NSPoint(x: 150, y: 0))
            let childOrigin = controller.interactionProbeChainValues().origin
            XCTAssertGreaterThan(childOrigin.x, 0)

            controller.navigateBack()
            window.layoutIfNeeded()
            let parentAfterBack = controller.interactionProbeChainValues().origin
            XCTAssertEqual(parentAfterBack.x, 0, accuracy: 0.5, "Back must restore the parent context's saved leading origin")

            controller.navigateForward()
            window.layoutIfNeeded()
            let childAfterForward = controller.interactionProbeChainValues().origin
            XCTAssertEqual(childAfterForward.x, childOrigin.x, accuracy: 0.5)
        }

        do {
            let (controller, window) = makeController()
            defer {
                window.orderOut(nil)
                window.close()
                window.contentViewController = nil
            }

            controller.interactionProbeScrollChain(to: NSPoint(x: 120, y: 0))
            let parentOrigin = controller.interactionProbeChainValues().origin
            XCTAssertGreaterThan(parentOrigin.x, 0)
            controller.interactionProbeRefreshVisibleTab()
            XCTAssertEqual(
                controller.interactionProbeChainValues().origin.x,
                parentOrigin.x,
                accuracy: 0.5,
                "same-center refresh must preserve the user's horizontal origin"
            )

            controller.interactionProbeActivateChain(identity: fixture.child.identity)
            controller.interactionProbeScrollChain(to: NSPoint(x: 160, y: 0))
            let childOrigin = controller.interactionProbeChainValues().origin
            XCTAssertGreaterThan(childOrigin.x, 0)

            controller.navigateBack()
            window.layoutIfNeeded()
            XCTAssertEqual(
                controller.interactionProbeChainValues().origin.x,
                parentOrigin.x,
                accuracy: 0.5,
                "Back must restore a non-zero parent context rather than forcing x=0"
            )

            controller.navigateForward()
            window.layoutIfNeeded()
            XCTAssertEqual(
                controller.interactionProbeChainValues().origin.x,
                childOrigin.x,
                accuracy: 0.5,
                "Forward must restore the child context's saved origin"
            )
        }
    }

    private struct ChainFixture {
        let snapshot: ProcessSnapshot
        let root: ProcessRecord
        let child: ProcessRecord
    }

    private func makeChainFixture() -> ChainFixture {
        let now = Date(timeIntervalSinceReferenceDate: 10_000)
        func record(_ pid: Int32, parent: Int32, name: String) -> ProcessRecord {
            ProcessRecord(
                identity: ProcessIdentity(pid: pid, startMicroseconds: UInt64(pid)),
                parentPID: parent,
                name: name,
                user: "tester",
                cpuPercent: 1,
                footprintBytes: 100,
                residentBytes: 600,
                threadCount: 1,
                startDate: now,
                executablePath: "/tmp/\(name)",
                commandLine: name,
                status: "running"
            )
        }

        let root = record(1000, parent: 0, name: "parent")
        let children = (0..<32).map { index in
            record(2000 + Int32(index), parent: root.pid, name: "child\(index)")
        }
        let child = children[0]
        return ChainFixture(
            snapshot: ProcessSnapshot(
                processes: [root] + children,
                timestamp: now,
                collectionMilliseconds: 1
            ),
            root: root,
            child: child
        )
    }
}
