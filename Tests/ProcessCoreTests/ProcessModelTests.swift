import Foundation
import XCTest
@testable import ProcessCore

final class ProcessModelTests: XCTestCase {
    func testGraphIndexDeduplicatesAndDoesNotInferAmbiguousParents() {
        let root = makeRecord(pid: 1, start: 1, parent: 0, name: "root",
                              cpu: 1, footprint: 10, resident: nil)
        let child = makeRecord(pid: 2, start: 2, parent: 1, name: "child",
                               cpu: nil, footprint: 20, resident: 30)
        let duplicateChild = makeRecord(pid: 2, start: 2, parent: 12, name: "duplicate",
                                        cpu: 99, footprint: 999, resident: 999)
        let grandchild = makeRecord(pid: 3, start: 3, parent: 2, name: "grandchild",
                                    cpu: 3, footprint: nil, resident: 40)
        let missingParent = makeRecord(pid: 4, start: 4, parent: 999, name: "orphan",
                                       cpu: 4, footprint: 40, resident: 50)
        let cycleA = makeRecord(pid: 5, start: 5, parent: 6, name: "cycle-a")
        let cycleB = makeRecord(pid: 6, start: 6, parent: 5, name: "cycle-b")
        let reusedOld = makeRecord(pid: 10, start: 10, parent: 0, name: "old")
        let reusedNew = makeRecord(pid: 10, start: 20, parent: 0, name: "new")
        let alternateParent = makeRecord(pid: 12, start: 12, parent: 0, name: "alternate")
        let ambiguousChild = makeRecord(pid: 11, start: 11, parent: 10, name: "ambiguous")

        let snapshot = makeSnapshot([
            root, child, duplicateChild, grandchild, missingParent,
            cycleA, cycleB, reusedOld, reusedNew, alternateParent, ambiguousChild
        ])
        let index = ProcessGraphIndex(snapshot: snapshot)

        XCTAssertEqual(index.records.count, 10)
        XCTAssertEqual(index.record(for: child.identity)?.name, "child")
        XCTAssertEqual(index.record(pid: root.pid)?.identity, root.identity)
        XCTAssertNil(index.record(pid: reusedOld.pid))

        XCTAssertEqual(index.children(of: root.identity).map(\.identity), [child.identity])
        XCTAssertEqual(index.ancestors(of: grandchild.identity).map(\.identity),
                       [child.identity, root.identity])
        XCTAssertEqual(index.ancestors(of: missingParent.identity).map(\.identity), [])
        XCTAssertEqual(index.ancestors(of: cycleA.identity).map(\.identity), [cycleB.identity])
        XCTAssertEqual(index.descendants(of: root.identity).map(\.identity),
                       [child.identity, grandchild.identity])
        XCTAssertEqual(index.descendants(of: cycleA.identity).map(\.identity), [cycleB.identity])
        XCTAssertEqual(index.children(of: reusedOld.identity).map(\.identity), [])
        XCTAssertEqual(index.children(of: reusedNew.identity).map(\.identity), [])
        XCTAssertEqual(index.children(of: alternateParent.identity).map(\.identity), [])

        let aggregate = index.aggregate(of: root.identity)
        XCTAssertEqual(aggregate.processCount, 3)
        XCTAssertEqual(aggregate.cpuKnownCount, 2)
        XCTAssertEqual(aggregate.footprintKnownCount, 2)
        XCTAssertEqual(aggregate.residentKnownCount, 2)
        XCTAssertEqual(aggregate.cpuPercent, 4)
        XCTAssertEqual(aggregate.footprintBytes, 30)
        XCTAssertEqual(aggregate.residentBytes, 70)

        let missingAggregate = index.aggregate(of: ProcessIdentity(pid: 123, startMicroseconds: 1))
        XCTAssertEqual(missingAggregate.processCount, 0)
        XCTAssertNil(missingAggregate.cpuPercent)
    }

    func testAggregateReportsAllMissingMetricsAsNil() {
        let root = makeRecord(pid: 30, start: 30, parent: 0, name: "missing-root")
        let child = makeRecord(pid: 31, start: 31, parent: 30, name: "missing-child")
        let index = ProcessGraphIndex(snapshot: makeSnapshot([root, child]))

        let aggregate = index.aggregate(of: root.identity)
        XCTAssertEqual(aggregate.processCount, 2)
        XCTAssertEqual(aggregate.cpuKnownCount, 0)
        XCTAssertEqual(aggregate.footprintKnownCount, 0)
        XCTAssertEqual(aggregate.residentKnownCount, 0)
        XCTAssertNil(aggregate.cpuPercent)
        XCTAssertNil(aggregate.footprintBytes)
        XCTAssertNil(aggregate.residentBytes)
    }

    func testSubtreeAggregateExactTotalsPartialCoverageCyclesAndExclusion() {
        let root = makeRecord(pid: 100, start: 1, parent: 0, name: "root", cpu: 10, gpu: 1, footprint: 1_000, resident: 100)
        let child = makeRecord(pid: 101, start: 2, parent: 100, name: "child", cpu: 20, gpu: 2, footprint: 2_000, resident: 200)
        let leaf = makeRecord(pid: 102, start: 3, parent: 101, name: "leaf", cpu: 30, gpu: 3, footprint: 3_000, resident: 300)
        let sibling = makeRecord(pid: 103, start: 4, parent: 100, name: "sibling", cpu: nil, gpu: 0, footprint: nil, resident: 0)
        let index = ProcessGraphIndex(snapshot: makeSnapshot([root, child, leaf]))

        let rootTotal = index.aggregate(of: root.identity)
        XCTAssertEqual(rootTotal.processCount, 3)
        XCTAssertEqual(rootTotal.cpuPercent, 60)
        XCTAssertEqual(rootTotal.gpuPercent, 6)
        XCTAssertEqual(rootTotal.footprintBytes, 6_000)
        XCTAssertEqual(rootTotal.residentBytes, 600)
        XCTAssertEqual(rootTotal.cpuKnownCount, 3)
        XCTAssertEqual(rootTotal.gpuKnownCount, 3)
        XCTAssertEqual(rootTotal.footprintKnownCount, 3)
        XCTAssertEqual(index.aggregate(of: child.identity).cpuPercent, 50)
        XCTAssertEqual(index.aggregate(of: child.identity).gpuPercent, 5)
        XCTAssertEqual(index.aggregate(of: child.identity).residentBytes, 500)
        XCTAssertEqual(index.aggregate(of: leaf.identity).cpuPercent, 30)
        XCTAssertLessThanOrEqual(index.subtreeAggregates.workUnits, 2 * index.records.count)

        let branchIndex = ProcessGraphIndex(snapshot: makeSnapshot([root, child, leaf, sibling]))
        XCTAssertEqual(branchIndex.aggregate(of: root.identity).cpuKnownCount, 3)
        XCTAssertEqual(branchIndex.aggregate(of: root.identity).gpuKnownCount, 4, "known zero remains known")
        let excluded = branchIndex.makeSubtreeAggregates(excluding: [child.identity])
        XCTAssertEqual(excluded[root.identity].processCount, 3)
        XCTAssertEqual(excluded[root.identity].cpuPercent, 40, "excluded identity does not cut traversal to its leaf")
        XCTAssertEqual(excluded[root.identity].residentBytes, 400)

        let cycleA = makeRecord(pid: 201, start: 1, parent: 202, name: "a", cpu: 1, resident: 10)
        let cycleB = makeRecord(pid: 202, start: 2, parent: 201, name: "b", cpu: 2, resident: 20)
        let attached = makeRecord(pid: 203, start: 3, parent: 201, name: "attached", cpu: 4, resident: 40)
        let cycleIndex = ProcessGraphIndex(snapshot: makeSnapshot([cycleA, cycleB, attached]))
        for identity in [cycleA.identity, cycleB.identity] {
            XCTAssertEqual(cycleIndex.aggregate(of: identity).processCount, 3)
            XCTAssertEqual(cycleIndex.aggregate(of: identity).cpuPercent, 7)
            XCTAssertEqual(cycleIndex.aggregate(of: identity).residentBytes, 70)
        }
    }

    func testSubtreeAggregateRebuildHandlesExitReparentAndPIDReuse() {
        let root = makeRecord(pid: 300, start: 1, parent: 0, name: "root", cpu: 1)
        let oldChild = makeRecord(pid: 301, start: 2, parent: 300, name: "old", cpu: 10)
        XCTAssertEqual(ProcessGraphIndex(snapshot: makeSnapshot([root, oldChild])).aggregate(of: root.identity).cpuPercent, 11)

        let reused = makeRecord(pid: 301, start: 9, parent: 999, name: "reused", cpu: 20)
        let after = ProcessGraphIndex(snapshot: makeSnapshot([root, reused]))
        XCTAssertEqual(after.aggregate(of: root.identity).processCount, 1)
        XCTAssertEqual(after.aggregate(of: root.identity).cpuPercent, 1)
        XCTAssertEqual(after.aggregate(of: reused.identity).cpuPercent, 20)
        XCTAssertEqual(after.subtreeAggregates.count, 2)
    }

    func testNavigationStateSupportsBranchingAndFiftyEntryLimit() {
        let first = ProcessIdentity(pid: 1, startMicroseconds: 1)
        let second = ProcessIdentity(pid: 2, startMicroseconds: 2)
        let third = ProcessIdentity(pid: 3, startMicroseconds: 3)
        let branch = ProcessIdentity(pid: 4, startMicroseconds: 4)

        var state = ProcessNavigationState()
        XCTAssertEqual(state.selectedTab, .list)
        XCTAssertNil(state.selectedIdentity)
        XCTAssertFalse(state.canGoBack)
        XCTAssertFalse(state.canGoForward)

        state.focus(first)
        state.focus(first)
        state.focus(second)
        state.focus(third)
        XCTAssertEqual(state.selectedIdentity, third)
        XCTAssertTrue(state.canGoBack)
        XCTAssertFalse(state.canGoForward)

        state.goBack()
        XCTAssertEqual(state.selectedIdentity, second)
        state.goBack()
        XCTAssertEqual(state.selectedIdentity, first)
        XCTAssertFalse(state.canGoBack)
        XCTAssertTrue(state.canGoForward)
        state.goForward()
        XCTAssertEqual(state.selectedIdentity, second)

        state.focus(branch)
        XCTAssertEqual(state.selectedIdentity, branch)
        XCTAssertFalse(state.canGoForward)
        state.goForward()
        XCTAssertEqual(state.selectedIdentity, branch)

        for value in 0..<51 {
            state.focus(ProcessIdentity(pid: Int32(100 + value), startMicroseconds: UInt64(value)))
        }
        XCTAssertEqual(state.selectedIdentity?.pid, 150)
        for _ in 0..<49 {
            state.goBack()
        }
        XCTAssertEqual(state.selectedIdentity?.pid, 101)
        XCTAssertFalse(state.canGoBack)
    }

    func testHistoryTracksMissingValuesGapsParentChangesAndPIDReuse() {
        let first = ProcessIdentity(pid: 42, startMicroseconds: 100)
        let reused = ProcessIdentity(pid: 42, startMicroseconds: 200)
        let start = Date(timeIntervalSince1970: 10_000)
        let store = ProcessHistoryStore()
        store.setTrackedIdentities([first, first, reused])

        let firstRecord = makeRecord(identity: first, parent: 1, name: "first",
                                     cpu: 1, footprint: 10, resident: 20)
        store.ingest(makeSnapshot([firstRecord], date: start))
        XCTAssertTrue(store.events.isEmpty)
        XCTAssertEqual(store.points(for: first).count, 1)
        XCTAssertEqual(store.points(for: reused).count, 1)
        XCTAssertEqual(store.points(for: reused).first?.cpuPercent, nil)

        let changed = makeRecord(identity: first, parent: 2, name: "first",
                                 cpu: nil, footprint: 30, resident: nil)
        let reusedRecord = makeRecord(identity: reused, parent: 1, name: "reused",
                                      cpu: 5, footprint: 50, resident: 60)
        store.ingest(makeSnapshot([changed, reusedRecord],
                                  date: start.addingTimeInterval(1)))
        XCTAssertEqual(store.events.count, 2)
        XCTAssertTrue(store.events.contains { $0.identity == first && $0.message.contains("親PID") })
        XCTAssertTrue(store.events.contains { $0.identity == reused && $0.message.contains("新たに") })

        store.ingest(makeSnapshot([], date: start.addingTimeInterval(2)))
        XCTAssertTrue(store.events.contains { $0.identity == first && $0.message.contains("消失") })
        XCTAssertTrue(store.events.contains { $0.identity == reused && $0.message.contains("消失") })
        XCTAssertEqual(store.points(for: first).last?.cpuPercent, nil)

        let countBeforeGap = store.events.count
        store.markGap(at: start.addingTimeInterval(3))
        XCTAssertEqual(store.points(for: first).last?.timestamp,
                       start.addingTimeInterval(3))
        XCTAssertNil(store.points(for: first).last?.footprintBytes)

        // A resumed sample establishes a fresh observation baseline, so a
        // parent change during the stopped interval is not reconstructed.
        store.ingest(makeSnapshot([
            makeRecord(identity: first, parent: 999, name: "first",
                       cpu: 8, footprint: 80, resident: 90)
        ], date: start.addingTimeInterval(4)))
        XCTAssertEqual(store.events.count, countBeforeGap)
        XCTAssertEqual(store.points(for: first).last?.cpuPercent, 8)
        XCTAssertEqual(store.points(for: reused).last?.cpuPercent, nil)
    }

    func testHistoryTracksAtMostEightUniqueIdentitiesInInputOrder() {
        var identities: [ProcessIdentity] = []
        identities.reserveCapacity(9)
        for offset in 0..<9 {
            identities.append(ProcessIdentity(pid: Int32(8_000 + offset),
                                               startMicroseconds: UInt64(offset + 1)))
        }

        let trackedInput = [
            identities[8], identities[8], identities[4], identities[2],
            identities[0], identities[1], identities[3], identities[5],
            identities[6], identities[7]
        ]
        let store = ProcessHistoryStore()
        store.setTrackedIdentities(trackedInput)

        let records = identities.map { identity in
            makeRecord(identity: identity, parent: 0, name: "tracked-\(identity.pid)",
                       cpu: 1, footprint: 2, resident: 3)
        }
        store.ingest(makeSnapshot(records, date: Date(timeIntervalSince1970: 30_000)))

        // The first eight unique identities in the UI-provided order are
        // retained; the ninth is deliberately outside the tracking budget.
        let expectedTracked = [
            identities[8], identities[4], identities[2], identities[0],
            identities[1], identities[3], identities[5], identities[6]
        ]
        for identity in expectedTracked {
            XCTAssertEqual(store.points(for: identity).count, 1)
        }
        XCTAssertTrue(store.points(for: identities[7]).isEmpty)
        XCTAssertEqual(store.points(for: identities[8]).count, 1)
    }

    func testHistoryEventsAreCappedAtOneThousand() {
        let start = Date(timeIntervalSince1970: 40_000)
        let baseline = makeRecord(pid: 9_000, start: 1, parent: 0, name: "baseline")
        let store = ProcessHistoryStore()
        store.ingest(makeSnapshot([baseline], date: start))

        var nextRecords: [ProcessRecord] = []
        nextRecords.reserveCapacity(1_001)
        for offset in 0..<1_001 {
            nextRecords.append(makeRecord(
                pid: Int32(10_000 + offset),
                start: UInt64(offset + 1),
                parent: 0,
                name: "new-\(offset)"
            ))
        }
        store.ingest(makeSnapshot(nextRecords, date: start.addingTimeInterval(1)))

        // 1,001 new observations plus one disappearance are reduced to the
        // global event budget without dropping the newest timestamp.
        XCTAssertEqual(store.events.count, 1_000)
        XCTAssertTrue(store.events.allSatisfy {
            $0.timestamp == start.addingTimeInterval(1)
        })
    }

    func testHistoryPointTTLRemovesOlderPointAfterTenMinutes() {
        let identity = ProcessIdentity(pid: 9_100, startMicroseconds: 1)
        let start = Date(timeIntervalSince1970: 50_000)
        let store = ProcessHistoryStore()
        store.setTrackedIdentities([identity])

        store.ingest(makeSnapshot([
            makeRecord(identity: identity, parent: 0, name: "tracked",
                       cpu: 1, footprint: 2, resident: 3)
        ], date: start))
        store.ingest(makeSnapshot([
            makeRecord(identity: identity, parent: 0, name: "tracked",
                       cpu: 4, footprint: 5, resident: 6)
        ], date: start.addingTimeInterval(601)))

        let points = store.points(for: identity)
        XCTAssertEqual(points.count, 1)
        XCTAssertEqual(points.first?.timestamp, start.addingTimeInterval(601))
        XCTAssertEqual(points.first?.cpuPercent, 4)
    }

    func testHistoryBuffersAreBoundedByCountAndTime() {
        let identity = ProcessIdentity(pid: 7, startMicroseconds: 7)
        let start = Date(timeIntervalSince1970: 20_000)
        let store = ProcessHistoryStore()
        store.setTrackedIdentities([identity])

        for offset in 0...700 {
            store.ingest(makeSnapshot([
                makeRecord(identity: identity, parent: 1, name: "tracked",
                           cpu: Double(offset), footprint: UInt64(offset), resident: nil)
            ], date: start.addingTimeInterval(Double(offset))))
        }
        let points = store.points(for: identity)
        XCTAssertEqual(points.count, 600)
        XCTAssertEqual(points.first?.timestamp, start.addingTimeInterval(101))
        XCTAssertEqual(points.last?.timestamp, start.addingTimeInterval(700))

        // Generate one disappearance event, then move the observation clock
        // beyond the thirty-minute event TTL without creating another event.
        let eventStore = ProcessHistoryStore()
        eventStore.ingest(makeSnapshot([
            makeRecord(identity: identity, parent: 1, name: "tracked")
        ], date: start))
        eventStore.ingest(makeSnapshot([], date: start.addingTimeInterval(1)))
        XCTAssertEqual(eventStore.events.count, 1)
        eventStore.ingest(makeSnapshot([], date: start.addingTimeInterval(1_802)))
        XCTAssertTrue(eventStore.events.isEmpty)
    }

    func testGraphIndexProcessesFiveThousandSyntheticRecords() {
        var records: [ProcessRecord] = []
        records.reserveCapacity(5_000)
        for offset in 0..<5_000 {
            records.append(makeRecord(
                pid: Int32(offset + 1),
                start: UInt64(offset + 1),
                parent: offset == 0 ? 0 : Int32(offset),
                name: "p\(offset)",
                cpu: 1
            ))
        }
        let snapshot = makeSnapshot(records)

        let start = DispatchTime.now().uptimeNanoseconds
        let index = ProcessGraphIndex(snapshot: snapshot)
        let descendants = index.descendants(of: records[0].identity)
        let aggregate = index.aggregate(of: records[0].identity)
        let elapsed = DispatchTime.now().uptimeNanoseconds - start

        XCTAssertEqual(descendants.count, 4_999)
        XCTAssertEqual(aggregate.processCount, 5_000)
        XCTAssertEqual(aggregate.cpuPercent, 5_000)
        XCTAssertEqual(index.subtreeAggregates.count, 5_000)
        XCTAssertEqual(index.subtreeAggregates.workUnits, 9_999)
        XCTAssertEqual(index.subtreeAggregates[records[2_500].identity].cpuPercent, 2_500)
        XCTAssertLessThan(elapsed, 2_000_000_000,
                          "5,000-process indexing and traversal should remain bounded")
        print("ProcessGraphIndex deep-5,000 elapsed \(Double(elapsed) / 1_000_000.0) ms (target <100 ms)")
    }

    func testGraphIndexProcessesFiveThousandWideTreeRecords() {
        let root = makeRecord(pid: 20_000, start: 20_000, parent: 0, name: "root")
        var children: [ProcessRecord] = []
        children.reserveCapacity(4_999)
        for offset in 0..<4_999 {
            children.append(makeRecord(
                pid: Int32(21_000 + offset),
                start: UInt64(21_000 + offset),
                parent: root.pid,
                name: "child-\(offset)",
                cpu: 1
            ))
        }
        let snapshot = makeSnapshot([root] + children)

        let start = DispatchTime.now().uptimeNanoseconds
        let index = ProcessGraphIndex(snapshot: snapshot)
        let descendants = index.descendants(of: root.identity)
        let aggregate = index.aggregate(of: root.identity)
        let elapsed = DispatchTime.now().uptimeNanoseconds - start

        XCTAssertEqual(descendants.count, 4_999)
        XCTAssertEqual(aggregate.processCount, 5_000)
        XCTAssertEqual(aggregate.cpuPercent, 4_999)
        XCTAssertEqual(index.subtreeAggregates.count, 5_000)
        XCTAssertEqual(index.subtreeAggregates.workUnits, 9_999)
        XCTAssertLessThan(elapsed, 2_000_000_000,
                          "wide-tree indexing and traversal should remain bounded")
        print("ProcessGraphIndex wide-5,000 elapsed \(Double(elapsed) / 1_000_000.0) ms (target <100 ms)")
    }

    private func makeSnapshot(_ records: [ProcessRecord],
                              date: Date = Date(timeIntervalSince1970: 1_000)) -> ProcessSnapshot {
        ProcessSnapshot(processes: records, timestamp: date, collectionMilliseconds: 1)
    }

    private func makeRecord(pid: Int32,
                            start: UInt64,
                            parent: Int32,
                            name: String = "process",
                            cpu: Double? = nil,
                            gpu: Double? = nil,
                            footprint: UInt64? = nil,
                            resident: UInt64? = nil) -> ProcessRecord {
        makeRecord(identity: ProcessIdentity(pid: pid, startMicroseconds: start),
                   parent: parent,
                   name: name,
                   cpu: cpu,
                   gpu: gpu,
                   footprint: footprint,
                   resident: resident)
    }

    private func makeRecord(identity: ProcessIdentity,
                            parent: Int32,
                            name: String,
                            cpu: Double? = nil,
                            gpu: Double? = nil,
                            footprint: UInt64? = nil,
                            resident: UInt64? = nil) -> ProcessRecord {
        ProcessRecord(identity: identity,
                      parentPID: parent,
                      name: name,
                      user: "tester",
                      cpuPercent: cpu,
                      footprintBytes: footprint,
                      residentBytes: resident,
                      threadCount: nil,
                      startDate: Date(timeIntervalSince1970: 1),
                      executablePath: nil,
                      commandLine: nil,
                      status: "running")
                      .withGPUPercent(gpu)
    }
}

private extension ProcessRecord {
    func withGPUPercent(_ gpu: Double?) -> ProcessRecord {
        ProcessRecord(identity: identity, parentPID: parentPID, name: name, user: user,
                      cpuPercent: cpuPercent, footprintBytes: footprintBytes, residentBytes: residentBytes,
                      threadCount: threadCount, startDate: startDate, executablePath: executablePath,
                      commandLine: commandLine, status: status, gpuPercent: gpu,
                      gpuTimeNanoseconds: gpuTimeNanoseconds)
    }
}
