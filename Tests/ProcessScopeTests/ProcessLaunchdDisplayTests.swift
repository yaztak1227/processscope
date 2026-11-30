import AppKit
import XCTest
@testable import ProcessScope
import ProcessCore

final class ProcessLaunchdDisplayTests: XCTestCase {
    private func record(_ pid: Int32,
                        parent: Int32,
                        name: String,
                        path: String? = nil,
                        command: String? = nil,
                        cpu: Double? = 0,
                        footprint: UInt64? = 1,
                        resident: UInt64? = 1) -> ProcessRecord {
        ProcessRecord(
            identity: ProcessIdentity(pid: pid, startMicroseconds: UInt64(pid) + 10),
            parentPID: parent,
            name: name,
            user: "tester",
            cpuPercent: cpu,
            footprintBytes: footprint,
            residentBytes: resident,
            threadCount: 1,
            startDate: Date(timeIntervalSinceReferenceDate: 1),
            executablePath: path,
            commandLine: command,
            status: "running"
        )
    }

    private func launchdFixture() -> (snapshot: ProcessSnapshot,
                                      launchd: ProcessRecord,
                                      app: ProcessRecord,
                                      child: ProcessRecord,
                                      grandchild: ProcessRecord,
                                      lookalike: ProcessRecord,
                                      namedLaunchdApp: ProcessRecord) {
        let launchd = record(1, parent: 0, name: "launchd", path: "/sbin/launchd", cpu: 40)
        let app = record(100, parent: 1, name: "ExampleApp", path: "/Applications/Example.app/Contents/MacOS/Example", cpu: 2)
        let child = record(101, parent: 100, name: "ExampleChild", path: "/tmp/example-child", command: "/tmp/example-child --parent /sbin/launchd", cpu: 3)
        let grandchild = record(102, parent: 101, name: "ExampleGrandchild", path: "/tmp/example-grandchild", cpu: 4)
        let lookalike = record(200, parent: 1, name: "launchd-helper", path: "/Applications/launchd-helper.app/Contents/MacOS/launchd-helper")
        let namedLaunchdApp = record(201, parent: 200, name: "launchd", path: "/Applications/launchd.app/Contents/MacOS/launchd")
        let snapshot = ProcessSnapshot(
            processes: [launchd, app, child, grandchild, lookalike, namedLaunchdApp],
            timestamp: Date(timeIntervalSinceReferenceDate: 100),
            collectionMilliseconds: 1
        )
        return (snapshot, launchd, app, child, grandchild, lookalike, namedLaunchdApp)
    }

    private func state(for snapshot: ProcessSnapshot) -> ProcessScopeUIState {
        let state = ProcessScopeUIState()
        state.snapshot = snapshot
        state.graph = ProcessGraphIndex(snapshot: snapshot)
        state.excludesOwnProcess = false
        return state
    }

    private func allSubviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap(allSubviews(of:))
    }

    private func waitUntil(_ predicate: @escaping () -> Bool,
                           file: StaticString = #filePath,
                           line: UInt = #line) {
        let deadline = Date().addingTimeInterval(1)
        while !predicate(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        XCTAssertTrue(predicate(), file: file, line: line)
    }

    func testGenuineLaunchdPolicyDoesNotUseNameAlone() {
        let canonical = record(77, parent: 0, name: "anything", path: "/sbin/./launchd")
        let parentNormalized = record(76, parent: 0, name: "anything", path: "/sbin/helpers/../launchd")
        let pidOne = record(1, parent: 0, name: "launchd")
        let pidOneLookalike = record(1, parent: 0, name: "launchd-helper")
        let namedApp = record(78, parent: 0, name: "launchd", path: "/Applications/launchd.app/Contents/MacOS/launchd")
        let unavailableName = record(79, parent: 0, name: "launchd")

        XCTAssertTrue(ProcessScopeDisplayPolicy.isGenuineSystemLaunchd(canonical))
        XCTAssertTrue(ProcessScopeDisplayPolicy.isGenuineSystemLaunchd(parentNormalized))
        XCTAssertTrue(ProcessScopeDisplayPolicy.isGenuineSystemLaunchd(pidOne))
        XCTAssertFalse(ProcessScopeDisplayPolicy.isGenuineSystemLaunchd(pidOneLookalike))
        XCTAssertFalse(ProcessScopeDisplayPolicy.isGenuineSystemLaunchd(namedApp))
        XCTAssertFalse(ProcessScopeDisplayPolicy.isGenuineSystemLaunchd(unavailableName))
    }

    func testListFiltersLaunchdAcrossModesFiltersSearchAndPinsButKeepsRawGraph() throws {
        let fixture = launchdFixture()
        let state = state(for: fixture.snapshot)
        let graph = try XCTUnwrap(state.graph)

        XCTAssertEqual(fixture.snapshot.processes.count, 6)
        XCTAssertEqual(graph.records.count, 6)
        XCTAssertEqual(state.aggregate(for: fixture.launchd.identity).processCount, 6)
        XCTAssertEqual(state.rows().count, 5)
        XCTAssertNil(state.rows().first { $0.identity == fixture.launchd.identity })

        let appRow = try XCTUnwrap(state.rows().first { $0.identity == fixture.app.identity })
        XCTAssertEqual(appRow.rawParent?.identity, fixture.launchd.identity)
        XCTAssertNil(appRow.parent)
        XCTAssertEqual(appRow.parentDisplay.kind, .systemBoundary)
        XCTAssertEqual(appRow.parentDisplay.text, "システム直下")
        XCTAssertFalse(appRow.matches("launchd"), "hidden parent name must not make a child match")
        XCTAssertTrue(state.rows().contains { $0.identity == fixture.child.identity })
        XCTAssertTrue(state.rows().contains { $0.identity == fixture.grandchild.identity })
        XCTAssertTrue(state.rows().contains { $0.identity == fixture.lookalike.identity })
        XCTAssertTrue(state.rows().contains { $0.identity == fixture.namedLaunchdApp.identity })

        for mode in ProcessResourceMode.allCases {
            state.resourceMode = mode
            for filter in ProcessScopeFilter.allCases {
                state.filter = filter
                state.query = ""
                XCTAssertFalse(state.rows().contains { $0.identity == fixture.launchd.identity }, "hidden row in \(mode)/\(filter)")
            }
        }

        state.filter = .pinned
        state.pinned = [fixture.launchd.identity, fixture.child.identity]
        XCTAssertEqual(state.pinned, [fixture.child.identity], "a hidden pin must not consume the eight-pin UI budget")
        XCTAssertEqual(state.displayedProcessCount(), 1)
        XCTAssertEqual(state.trackedIdentities(), [fixture.child.identity])

        state.filter = .all
        state.query = "launchd"
        XCTAssertFalse(state.rows().contains { $0.identity == fixture.launchd.identity })
        XCTAssertTrue(state.displayedProcessCount() >= 2, "lookalike and raw child command remain searchable")
        XCTAssertEqual(state.snapshot?.processes.count, 6)

        state.pinned = []
        XCTAssertEqual(state.togglePin(fixture.launchd.identity), .hiddenTarget)
        XCTAssertTrue(state.pinned.isEmpty)
    }

    func testUnavailableParentIsDistinctFromHiddenSystemBoundary() throws {
        let fixture = launchdFixture()
        let orphan = record(300, parent: 999, name: "OrphanProcess", path: "/tmp/orphan")
        let snapshot = ProcessSnapshot(
            processes: fixture.snapshot.processes + [orphan],
            timestamp: fixture.snapshot.timestamp,
            collectionMilliseconds: fixture.snapshot.collectionMilliseconds
        )
        let state = state(for: snapshot)
        let orphanRow = try XCTUnwrap(state.rows().first { $0.identity == orphan.identity })

        XCTAssertEqual(orphanRow.parentDisplay.kind, .unavailable)
        XCTAssertEqual(orphanRow.parentDisplay.text, "— (PID 999)")
        XCTAssertFalse(orphanRow.parentDisplay.text.contains("システム直下"))
        XCTAssertTrue(orphanRow.parentDisplay.text.contains("999"))
    }

    @MainActor
    func testRootApplyClosesPresentedAndQueuedHoverWhenIdentityBecomesLaunchd() throws {
        let target = record(901, parent: 0, name: "PreviewTarget")
        let disappearingTarget = record(902, parent: 0, name: "DisappearingPreviewTarget")
        let initial = ProcessSnapshot(
            processes: [target, disappearingTarget],
            timestamp: Date(timeIntervalSinceReferenceDate: 200),
            collectionMilliseconds: 1
        )
        let hidden = record(901, parent: 0, name: "PreviewTarget", path: "/sbin/launchd")
        let next = ProcessSnapshot(
            processes: [hidden, disappearingTarget],
            timestamp: Date(timeIntervalSinceReferenceDate: 201),
            collectionMilliseconds: 1
        )
        let disappeared = ProcessSnapshot(
            processes: [hidden],
            timestamp: Date(timeIntervalSinceReferenceDate: 202),
            collectionMilliseconds: 1
        )
        let controller = ProcessScopeViewController()
        controller.interactionProbeLoad(snapshot: initial, focus: target.identity, paused: true)

        let anchorWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 220),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        anchorWindow.isReleasedWhenClosed = false
        let anchorView = NSView(frame: NSRect(x: 80, y: 80, width: 180, height: 40))
        let anchorContentView = try XCTUnwrap(anchorWindow.contentView)
        anchorContentView.addSubview(anchorView)
        defer {
            controller.interactionProbeApply(snapshot: disappeared)
            anchorWindow.orderOut(nil)
            anchorWindow.close()
        }

        NSApplication.shared.activate(ignoringOtherApps: true)
        anchorWindow.makeKeyAndOrderFront(nil)
        anchorWindow.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(anchorWindow.isVisible)
        XCTAssertNotNil(anchorView.window)

        let hoverRect = anchorView.bounds
        controller.interactionProbeScheduleHover(
            identity: target.identity,
            rect: hoverRect,
            anchorView: anchorView
        )
        waitUntil {
            controller.interactionProbePreviewIdentity == target.identity
                && controller.interactionProbePreviewIsShown
        }

        // An ordinary refresh of the same valid identity must not close the
        // already visible popover on every sampling tick.
        controller.interactionProbeApply(snapshot: initial)
        XCTAssertEqual(controller.interactionProbePreviewIdentity, target.identity)
        XCTAssertTrue(controller.interactionProbePreviewIsShown)

        // Keep a second hover work item pending while the first popover is
        // shown. The root apply must invalidate both without relying on a
        // mouse event or a new timer.
        controller.interactionProbeScheduleHover(
            identity: target.identity,
            rect: hoverRect,
            anchorView: anchorView
        )
        controller.interactionProbeApply(snapshot: next)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))

        XCTAssertNil(controller.interactionProbePreviewIdentity)
        XCTAssertFalse(controller.interactionProbePreviewIsShown)
        RunLoop.current.run(until: Date().addingTimeInterval(0.45))
        XCTAssertNil(controller.interactionProbePreviewIdentity)
        XCTAssertFalse(controller.interactionProbePreviewIsShown)

        // A process disappearing from the next graph follows the same stale
        // UI rule. Keep another delayed work item queued to prove it cannot
        // revive after the root apply.
        controller.interactionProbeScheduleHover(
            identity: disappearingTarget.identity,
            rect: hoverRect,
            anchorView: anchorView
        )
        waitUntil {
            controller.interactionProbePreviewIdentity == disappearingTarget.identity
                && controller.interactionProbePreviewIsShown
        }
        controller.interactionProbeScheduleHover(
            identity: disappearingTarget.identity,
            rect: hoverRect,
            anchorView: anchorView
        )
        controller.interactionProbeApply(snapshot: disappeared)
        RunLoop.current.run(until: Date().addingTimeInterval(0.45))
        XCTAssertNil(controller.interactionProbePreviewIdentity)
        XCTAssertFalse(controller.interactionProbePreviewIsShown)
    }

    @MainActor
    func testRootBackAndForwardCallbacksDoNotRestoreHiddenDestinations() {
        let backTarget = record(910, parent: 0, name: "BackTarget")
        let backCurrent = record(911, parent: 910, name: "BackCurrent")
        let backInitial = ProcessSnapshot(
            processes: [backTarget, backCurrent],
            timestamp: Date(timeIntervalSinceReferenceDate: 300),
            collectionMilliseconds: 1
        )
        let hiddenBackTarget = record(910, parent: 0, name: "BackTarget", path: "/sbin/launchd")
        let backHidden = ProcessSnapshot(
            processes: [hiddenBackTarget, backCurrent],
            timestamp: Date(timeIntervalSinceReferenceDate: 301),
            collectionMilliseconds: 1
        )
        let backController = ProcessScopeViewController()
        let backWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        backWindow.isReleasedWhenClosed = false
        backWindow.contentViewController = backController
        defer {
            backWindow.close()
            backWindow.contentViewController = nil
        }
        backController.interactionProbeLoad(snapshot: backInitial, focus: backTarget.identity, paused: true)
        backController.interactionProbeActivateChain(identity: backCurrent.identity)
        XCTAssertEqual(backController.interactionProbeNavigationIdentity, backCurrent.identity)
        XCTAssertTrue(backController.canNavigateBack)

        backController.interactionProbeApply(snapshot: backHidden)
        XCTAssertFalse(backController.canNavigateBack)
        backController.navigateBack()
        XCTAssertEqual(backController.interactionProbeNavigationIdentity, backCurrent.identity)
        XCTAssertEqual(backController.interactionProbeDetailIdentity, backCurrent.identity)

        let forwardCurrent = record(920, parent: 0, name: "ForwardCurrent")
        let forwardTarget = record(921, parent: 920, name: "ForwardTarget")
        let forwardInitial = ProcessSnapshot(
            processes: [forwardCurrent, forwardTarget],
            timestamp: Date(timeIntervalSinceReferenceDate: 400),
            collectionMilliseconds: 1
        )
        let hiddenForwardTarget = record(921, parent: 920, name: "ForwardTarget", path: "/sbin/launchd")
        let forwardHidden = ProcessSnapshot(
            processes: [forwardCurrent, hiddenForwardTarget],
            timestamp: Date(timeIntervalSinceReferenceDate: 401),
            collectionMilliseconds: 1
        )
        let forwardController = ProcessScopeViewController()
        let forwardWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        forwardWindow.isReleasedWhenClosed = false
        forwardWindow.contentViewController = forwardController
        defer {
            forwardWindow.close()
            forwardWindow.contentViewController = nil
        }
        forwardController.interactionProbeLoad(snapshot: forwardInitial, focus: forwardCurrent.identity, paused: true)
        forwardController.interactionProbeActivateChain(identity: forwardTarget.identity)
        forwardController.navigateBack()
        XCTAssertEqual(forwardController.interactionProbeNavigationIdentity, forwardCurrent.identity)
        XCTAssertTrue(forwardController.canNavigateForward)

        forwardController.interactionProbeApply(snapshot: forwardHidden)
        XCTAssertFalse(forwardController.canNavigateForward)
        forwardController.navigateForward()
        XCTAssertEqual(forwardController.interactionProbeNavigationIdentity, forwardCurrent.identity)
        XCTAssertEqual(forwardController.interactionProbeDetailIdentity, forwardCurrent.identity)
    }

    @MainActor
    func testListAndChainCellsHideLaunchdAndUseSystemBoundary() throws {
        let fixture = launchdFixture()
        let state = state(for: fixture.snapshot)
        state.navigation.focus(fixture.app.identity)
        let snapshot = try XCTUnwrap(state.snapshot)

        let list = ProcessListViewController()
        let chain = ProcessChainViewController()
        let host = NSViewController()
        host.view = NSView(frame: NSRect(x: 0, y: 0, width: 960, height: 520))
        list.view.frame = NSRect(x: 0, y: 260, width: 960, height: 260)
        chain.view.frame = NSRect(x: 0, y: 0, width: 960, height: 260)
        host.view.addSubview(list.view)
        host.view.addSubview(chain.view)
        let window = NSWindow(contentRect: host.view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = host

        list.update(snapshot: snapshot, graph: state.graph, state: state)
        chain.update(snapshot: snapshot, graph: state.graph, state: state)
        window.layoutIfNeeded()
        list.view.layoutSubtreeIfNeeded()
        chain.view.layoutSubtreeIfNeeded()

        XCTAssertNil(list.interactionProbeCell(identity: fixture.launchd.identity, column: "name"))
        XCTAssertEqual(list.interactionProbeCell(identity: fixture.app.identity, column: "parent")?.text, "システム直下")
        XCTAssertEqual(list.interactionProbeCell(identity: fixture.child.identity, column: "name")?.text, "ExampleChild  [計]")

        chain.interactionProbeSetExpanded(true, identity: fixture.app.identity)
        chain.interactionProbeSetExpanded(true, identity: fixture.child.identity)
        XCTAssertNil(chain.interactionProbeCell(identity: fixture.launchd.identity, column: "name"))
        XCTAssertNotNil(chain.interactionProbeCell(identity: fixture.app.identity, column: "name"))
        XCTAssertNotNil(chain.interactionProbeCell(identity: fixture.child.identity, column: "name"))
        XCTAssertNotNil(chain.interactionProbeCell(identity: fixture.grandchild.identity, column: "name"))

        let buttonTitles = allSubviews(of: chain.view).compactMap { ($0 as? NSButton)?.title }
        XCTAssertFalse(buttonTitles.contains("launchd"))
        XCTAssertTrue(allSubviews(of: chain.view).compactMap { ($0 as? NSTextField)?.stringValue }.contains("システム直下"))

        // A stale/direct hidden center is rendered as a generic empty state;
        // the core navigation identity itself is left untouched.
        state.navigation.focus(fixture.launchd.identity)
        chain.update(snapshot: snapshot, graph: state.graph, state: state)
        XCTAssertEqual(state.navigation.selectedIdentity, fixture.launchd.identity)
        XCTAssertEqual(chain.footerNodeCount(), 0)
        XCTAssertTrue(allSubviews(of: chain.view).compactMap { ($0 as? NSTextField)?.stringValue }.contains("対象プロセスを選択してください"))
    }

    func testHistoryDisplayFiltersLaunchdEventsWithoutChangingRawStore() throws {
        let fixture = launchdFixture()
        let state = state(for: fixture.snapshot)
        state.history.setTrackedIdentities([fixture.app.identity])
        state.history.ingest(fixture.snapshot)
        let next = ProcessSnapshot(
            processes: Array(fixture.snapshot.processes.dropFirst()),
            timestamp: fixture.snapshot.timestamp.addingTimeInterval(1),
            collectionMilliseconds: 1
        )
        state.history.ingest(next)

        let rawLaunchdEvent = try XCTUnwrap(state.history.events.first { $0.identity == fixture.launchd.identity })
        XCTAssertEqual(rawLaunchdEvent.name, "launchd")
        XCTAssertFalse(state.displayedHistoryEvents().contains { $0.identity == fixture.launchd.identity })
        XCTAssertTrue(state.displayedHistoryEvents().isEmpty)

        state.pinned = [fixture.app.identity]
        let history = ProcessHistoryViewController()
        history.update(snapshot: fixture.snapshot, graph: state.graph, state: state)
        XCTAssertEqual(history.footerCounts().eventCount, 0)
        XCTAssertEqual(history.footerCounts().trackedCount, 1)
    }
}
