import AppKit
import XCTest
@testable import ProcessScope
import ProcessCore

final class ProcessApplicationTotalsTests: XCTestCase {
    private func record(_ pid: Int32,
                        parent: Int32 = 0,
                        name: String? = nil,
                        cpu: Double? = nil,
                        gpu: Double? = nil,
                        footprint: UInt64? = nil,
                        resident: UInt64? = nil,
                        startMicroseconds: UInt64? = nil) -> ProcessRecord {
        ProcessRecord(
            identity: ProcessIdentity(pid: pid, startMicroseconds: startMicroseconds ?? UInt64(pid)),
            parentPID: parent,
            name: name ?? "p\(pid)",
            user: "tester",
            cpuPercent: cpu,
            footprintBytes: footprint,
            residentBytes: resident,
            threadCount: 1,
            startDate: Date(timeIntervalSinceReferenceDate: 100),
            executablePath: "/tmp/p\(pid)",
            commandLine: nil,
            status: "running",
            gpuPercent: gpu
        )
    }

    private func state(records: [ProcessRecord]) -> ProcessScopeUIState {
        let state = ProcessScopeUIState()
        let snapshot = ProcessSnapshot(
            processes: records,
            timestamp: Date(timeIntervalSinceReferenceDate: 200),
            collectionMilliseconds: 1
        )
        state.snapshot = snapshot
        state.graph = ProcessGraphIndex(snapshot: snapshot)
        state.excludesOwnProcess = false
        return state
    }

    @MainActor
    private func host(list: ProcessListViewController,
                      chain: ProcessChainViewController? = nil) -> NSWindow {
        let host = NSViewController()
        host.view = NSView(frame: NSRect(x: 0, y: 0, width: 1020, height: 560))
        if let chain {
            list.view.frame = NSRect(x: 0, y: 280, width: 1020, height: 280)
            chain.view.frame = NSRect(x: 0, y: 0, width: 1020, height: 280)
            host.view.addSubview(chain.view)
        } else {
            list.view.frame = host.view.bounds
        }
        host.view.addSubview(list.view)
        let window = NSWindow(contentRect: host.view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = host
        return window
    }

    @MainActor
    func testApplicationFilterUsesAggregateCPUAndSynchronizesHeaderMarkerHelpSortAndCache() throws {
        let root = record(100, name: "Same", cpu: 16, gpu: 1, footprint: 100, resident: 100)
        let child = record(101, parent: 100, name: "Helper", cpu: 30, gpu: 2, footprint: 200, resident: 200)
        let independent = record(200, name: "Same", cpu: 10, gpu: 1, footprint: 100, resident: 100)
        let independentChild = record(201, parent: 200, name: "Worker", cpu: 20, gpu: 2, footprint: 200, resident: 200)
        let independentLeaf = record(202, parent: 201, name: "Leaf", cpu: 30, gpu: 3, footprint: 300, resident: 300)
        let state = state(records: [root, child, independent, independentChild, independentLeaf])
        state.applicationPIDs = [root.pid, independent.pid]
        state.filter = .applications
        state.resourceMode = .cpu

        let list = ProcessListViewController()
        let window = host(list: list)
        list.setResourceMode(.cpu)
        let snapshot = try XCTUnwrap(state.snapshot)
        list.update(snapshot: snapshot, graph: state.graph, state: state)
        window.layoutIfNeeded()
        list.view.layoutSubtreeIfNeeded()

        XCTAssertEqual(list.interactionProbeIdentityOrder(), [independent.identity, root.identity], "app CPU sort must use root subtree totals")
        XCTAssertEqual(list.interactionProbeCell(identity: root.identity, column: "cpu")?.text, "46.0%")
        XCTAssertTrue(list.interactionProbeCell(identity: root.identity, column: "cpu")?.help?.contains("子プロセス込み合計 46.0%") == true)
        XCTAssertTrue(list.interactionProbeCell(identity: root.identity, column: "name")?.text.contains("[計]") == true)
        XCTAssertTrue(list.interactionProbeCell(identity: root.identity, column: "name")?.help?.contains("子プロセスを含む1行の合計") == true)
        XCTAssertEqual(list.interactionProbeHeader(identifier: "cpu")?.title, "CPU % 合計")
        XCTAssertTrue(list.interactionProbeHeader(identifier: "cpu")?.help?.contains("子プロセス込み") == true)

        state.filter = .all
        list.update(snapshot: snapshot, graph: state.graph, state: state)
        XCTAssertEqual(list.interactionProbeCell(identity: root.identity, column: "cpu")?.text, "16.0%")
        XCTAssertFalse(list.interactionProbeCell(identity: root.identity, column: "name")?.text.contains("[計]") == true)
        XCTAssertEqual(list.interactionProbeHeader(identifier: "cpu")?.title, "CPU % 自身")

        state.filter = .applications
        list.update(snapshot: snapshot, graph: state.graph, state: state)
        XCTAssertEqual(list.interactionProbeCell(identity: root.identity, column: "cpu")?.text, "46.0%", "switching back must not retain the own-value cache")
        XCTAssertEqual(list.interactionProbeHeader(identifier: "cpu")?.title, "CPU % 合計")

        state.resourceMode = .overview
        list.setResourceMode(.overview)
        list.update(snapshot: snapshot, graph: state.graph, state: state)
        XCTAssertFalse(list.interactionProbeCell(identity: root.identity, column: "gpu")?.help?.contains("CPU列は行自身") == true)
        XCTAssertFalse(list.interactionProbeCell(identity: root.identity, column: "footprint")?.help?.contains("CPU列は行自身") == true)
        XCTAssertFalse(list.interactionProbeCell(identity: root.identity, column: "resident")?.help?.contains("CPU列は行自身") == true)

        state.query = "p100"
        list.update(snapshot: snapshot, graph: state.graph, state: state)
        XCTAssertEqual(list.interactionProbeIdentityOrder(), [root.identity])
    }

    func testApplicationIndexDropsNestedAppRootsKeepsSameNameInstancesAndHandlesCycleMissingParent() throws {
        let outer = record(300, name: "Twin", cpu: 1)
        let nested = record(301, parent: 300, name: "Twin", cpu: 2)
        let independent = record(400, name: "Twin", cpu: 3)
        let missingParent = record(500, parent: 999, name: "Missing", cpu: 4)
        let cycleA = record(600, parent: 601, name: "Cycle", cpu: 5)
        let cycleB = record(601, parent: 600, name: "Cycle", cpu: 6)
        let cycleTail = record(602, parent: 600, name: "CycleTail", cpu: 7)
        let state = state(records: [outer, nested, independent, missingParent, cycleA, cycleB, cycleTail])
        state.applicationPIDs = [outer.pid, nested.pid, independent.pid, missingParent.pid, cycleA.pid, cycleB.pid, cycleTail.pid]
        state.filter = .applications

        let visible = state.rows().filter { state.includes($0) }
        let visibleIDs = Set(visible.map(\.identity))
        XCTAssertTrue(visibleIDs.contains(outer.identity))
        XCTAssertFalse(visibleIDs.contains(nested.identity), "nested app roots must be folded into the outer app row")
        XCTAssertTrue(visibleIDs.contains(independent.identity), "same-name independent instance must remain")
        XCTAssertTrue(visibleIDs.contains(missingParent.identity))
        XCTAssertTrue(visibleIDs.contains(cycleA.identity))
        XCTAssertFalse(visibleIDs.contains(cycleB.identity), "the non-representative cycle app must not duplicate the total row")
        XCTAssertFalse(visibleIDs.contains(cycleTail.identity), "an app tail entering the cycle shares the representative owner")
        XCTAssertEqual(state.applicationFilterRootIdentities.count, visibleIDs.count)
        XCTAssertLessThanOrEqual(state.applicationFilterIndexWorkUnits, state.graph?.records.count ?? Int.max)

        let graph = try XCTUnwrap(state.graph)
        let index = ProcessApplicationPresentationIndex(
            graph: graph,
            applicationIdentities: Set(state.applicationPIDs.compactMap { graph.record(pid: $0)?.identity })
        )
        XCTAssertEqual(index.owner(of: cycleA.identity), cycleA.identity)
        XCTAssertEqual(index.owner(of: cycleB.identity), cycleA.identity)
        XCTAssertEqual(index.owner(of: cycleTail.identity), cycleA.identity)
    }

    func testApplicationIndexVisitsOnlyAppAncestorsNotUnrelatedRecords() {
        let appRoot = record(8_000, name: "UsefulApp", cpu: 1)
        let appChild = record(8_001, parent: appRoot.pid, name: "UsefulApp", cpu: 2)
        let unrelated = (0..<5_000).map { offset in
            record(Int32(10_000 + offset), name: "Daemon(offset)", cpu: 0)
        }
        let state = state(records: [appRoot, appChild] + unrelated)
        state.applicationPIDs = [appRoot.pid, appChild.pid]

        XCTAssertEqual(state.applicationFilterRootIdentities, [appRoot.identity])
        XCTAssertLessThanOrEqual(state.applicationFilterIndexWorkUnits, 2, "unrelated records must not be walked")
        XCTAssertLessThan(state.applicationFilterIndexWorkUnits, unrelated.count / 100)
    }

    func testRunningCandidateAndPIDUpdatesRebuildApplicationIndexOnce() {
        let root = record(8_100, name: "CandidateApp")
        let state = state(records: [root])
        let before = state.applicationFilterRebuildCountForTesting
        state.setRunningApplicationCandidates([
            ProcessApplicationCandidate(
                pid: root.pid,
                launchDate: root.startDate,
                bundleURL: URL(fileURLWithPath: "/Applications/CandidateApp.app"),
                executableURL: nil
            )
        ])

        XCTAssertEqual(state.applicationFilterRebuildCountForTesting, before + 1)
    }

    func testAppRowsRemainWhenStrictIconMetadataIsUnavailableAndTerminatedCandidatesAreExcluded() throws {
        let root = record(650, name: "VisibleApp", cpu: 12)
        let child = record(651, parent: 650, name: "Worker", cpu: 8)
        let state = state(records: [root, child])
        let invalidIconCandidate = ProcessApplicationCandidate(
            pid: root.pid,
            launchDate: Date(timeIntervalSinceReferenceDate: 1),
            bundleURL: nil,
            executableURL: nil
        )
        state.setRunningApplicationCandidates([invalidIconCandidate])
        state.filter = .applications

        let visible = state.rows().filter { state.includes($0) }
        XCTAssertEqual(visible.map(\.identity), [root.identity], "strict icon rejection must not remove the app row")
        XCTAssertNil(state.applicationBundleURL(for: root.identity))

        state.setRunningApplicationCandidates([
            ProcessApplicationCandidate(
                pid: root.pid,
                launchDate: nil,
                bundleURL: URL(fileURLWithPath: "/Applications/VisibleApp.app"),
                executableURL: URL(fileURLWithPath: "/tmp/VisibleApp"),
                isTerminated: true
            )
        ])
        XCTAssertTrue(state.applicationPIDs.isEmpty)
        XCTAssertTrue(state.rows().filter { state.includes($0) }.isEmpty)
    }

    @MainActor
    func testApplicationAggregatePreservesPartialMissingZeroAndOver100Formatting() throws {
        let partialRoot = record(700, cpu: nil, gpu: nil, footprint: nil, resident: nil)
        let partialChild = record(701, parent: 700, cpu: 30, gpu: nil, footprint: 100, resident: 100)
        let allMissingRoot = record(710, cpu: nil)
        let allMissingChild = record(711, parent: 710, cpu: nil)
        let zeroRoot = record(720, cpu: 0)
        let zeroChild = record(721, parent: 720, cpu: 0)
        let highRoot = record(730, cpu: 150)
        let highChild = record(731, parent: 730, cpu: 0)
        let state = state(records: [partialRoot, partialChild, allMissingRoot, allMissingChild, zeroRoot, zeroChild, highRoot, highChild])
        state.applicationPIDs = [700, 710, 720, 730]
        state.filter = .applications
        state.resourceMode = .cpu

        let list = ProcessListViewController()
        let window = host(list: list)
        list.setResourceMode(.cpu)
        let snapshot = try XCTUnwrap(state.snapshot)
        list.update(snapshot: snapshot, graph: state.graph, state: state)
        window.layoutIfNeeded()
        list.view.layoutSubtreeIfNeeded()

        XCTAssertEqual(list.interactionProbeCell(identity: partialRoot.identity, column: "cpu")?.text, "30.0%※")
        XCTAssertEqual(list.interactionProbeCell(identity: allMissingRoot.identity, column: "cpu")?.text, UIFormat.missing)
        XCTAssertEqual(list.interactionProbeCell(identity: zeroRoot.identity, column: "cpu")?.text, "0.0%")
        XCTAssertEqual(list.interactionProbeCell(identity: highRoot.identity, column: "cpu")?.text, "150.0%")
    }

    @MainActor
    func testChainSummaryIsPermanentAcrossModesAndCollapse() throws {
        let root = record(800, name: "GenericParent", cpu: 10, gpu: 1, footprint: 100, resident: 100)
        let child = record(801, parent: 800, cpu: 20, gpu: 2, footprint: nil, resident: 200)
        let leaf = record(802, parent: 801, cpu: 30, gpu: 3, footprint: 300, resident: 300)
        let state = state(records: [root, child, leaf])
        state.navigation.focus(root.identity)
        let chain = ProcessChainViewController()
        let window = host(list: ProcessListViewController(), chain: chain)
        let snapshot = try XCTUnwrap(state.snapshot)

        for mode in ProcessResourceMode.allCases {
            state.resourceMode = mode
            chain.update(snapshot: snapshot, graph: state.graph, state: state)
            window.layoutIfNeeded()
            let summary = chain.interactionProbeSummary()
            XCTAssertTrue(summary.text.contains("自身 CPU 10.0%"), "own value missing in \(mode)")
            XCTAssertTrue(summary.text.contains("子孫込み合計 (3件) CPU 60.0%"), "total value missing in \(mode)")
            XCTAssertTrue(summary.text.contains(UIFormat.aggregateMemory(400, known: 2, total: 3)))
            XCTAssertTrue(summary.help?.contains("さらに加算しません") == true)
            XCTAssertGreaterThan(summary.frame.width, 0)
            XCTAssertGreaterThan(summary.frame.height, 0)
            XCTAssertTrue(summary.text.contains("\n"), "own and total must use separate compact lines")
            XCTAssertTrue(summary.text.hasSuffix("RSS \(UIFormat.aggregateMemory(600, known: 3, total: 3))"))
            XCTAssertTrue(summary.isFullyVisible, "the minimum-window summary must not truncate its total line")
            XCTAssertLessThanOrEqual(summary.requiredSize.height, summary.frame.height + 0.5)
            XCTAssertEqual(chain.interactionProbeCell(identity: root.identity, column: "cpu")?.text, "10.0%")
        }

        let beforeCollapse = chain.interactionProbeSummary().text
        chain.interactionProbeSetExpanded(false, identity: root.identity)
        XCTAssertEqual(chain.footerNodeCount(), 1)
        XCTAssertEqual(chain.interactionProbeSummary().text, beforeCollapse)
        chain.interactionProbeSetExpanded(true, identity: root.identity)
        XCTAssertEqual(chain.footerNodeCount(), 2)
    }
}
