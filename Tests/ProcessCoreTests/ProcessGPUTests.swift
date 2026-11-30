import XCTest
@testable import ProcessCore

final class ProcessGPUTests: XCTestCase {
    private let identity = ProcessIdentity(pid: 42, startMicroseconds: 1_000)
    private let key = GPUCounterKey(registryID: 10, slot: 0, api: "Metal")

    func testNanosecondRateFirstSampleZeroAndAboveOneHundredPercent() throws {
        var calculator = GPUIntervalCalculator()
        let first = calculator.consume(
            sample: sample([key: 5_000_000_000]),
            identitiesByPID: [42: identity],
            monotonicNanoseconds: 1_000_000_000
        )
        XCTAssertNil(first[identity]?.percent)
        XCTAssertEqual(first[identity]?.accumulatedNanoseconds, 5_000_000_000)

        let zero = calculator.consume(
            sample: sample([key: 5_000_000_000]),
            identitiesByPID: [42: identity],
            monotonicNanoseconds: 2_000_000_000
        )
        XCTAssertEqual(try XCTUnwrap(zero[identity]?.percent), 0, accuracy: 0.000_001)

        let aboveOneHundred = calculator.consume(
            sample: sample([key: 7_500_000_000]),
            identitiesByPID: [42: identity],
            monotonicNanoseconds: 3_000_000_000
        )
        XCTAssertEqual(try XCTUnwrap(aboveOneHundred[identity]?.percent), 250, accuracy: 0.000_001)
    }

    func testMissingClientAndCollectionGapBreakTheInterval() {
        var calculator = GPUIntervalCalculator()
        _ = calculator.consume(sample: sample([key: 100]),
                               identitiesByPID: [42: identity],
                               monotonicNanoseconds: 1_000)

        let missing = calculator.consume(sample: sample([:]),
                                         identitiesByPID: [42: identity],
                                         monotonicNanoseconds: 2_000)
        XCTAssertNil(missing[identity])
        let afterMissing = calculator.consume(sample: sample([key: 200]),
                                              identitiesByPID: [42: identity],
                                              monotonicNanoseconds: 3_000)
        XCTAssertNil(afterMissing[identity]?.percent)

        _ = calculator.consume(sample: nil,
                               identitiesByPID: [42: identity],
                               monotonicNanoseconds: 4_000)
        let afterGap = calculator.consume(sample: sample([key: 300]),
                                          identitiesByPID: [42: identity],
                                          monotonicNanoseconds: 5_000)
        XCTAssertNil(afterGap[identity]?.percent)
    }

    func testUnavailableSampleIsNotZeroAndClearsBaseline() {
        var calculator = GPUIntervalCalculator()
        _ = calculator.consume(sample: sample([key: 100]),
                               identitiesByPID: [42: identity],
                               monotonicNanoseconds: 1_000)
        let unavailable = GPURegistrySample(available: false, observations: [:], devices: [])
        XCTAssertTrue(calculator.consume(sample: unavailable,
                                         identitiesByPID: [42: identity],
                                         monotonicNanoseconds: 2_000).isEmpty)
        let next = calculator.consume(sample: sample([key: 200]),
                                      identitiesByPID: [42: identity],
                                      monotonicNanoseconds: 3_000)
        XCTAssertNil(next[identity]?.percent)
    }

    func testRollbackReestablishesBaseline() throws {
        var calculator = GPUIntervalCalculator()
        _ = calculator.consume(sample: sample([key: 500]),
                               identitiesByPID: [42: identity],
                               monotonicNanoseconds: 1_000)
        let reset = calculator.consume(sample: sample([key: 100]),
                                       identitiesByPID: [42: identity],
                                       monotonicNanoseconds: 2_000)
        XCTAssertNil(reset[identity]?.percent)
        let recovered = calculator.consume(sample: sample([key: 150]),
                                           identitiesByPID: [42: identity],
                                           monotonicNanoseconds: 3_000)
        XCTAssertEqual(try XCTUnwrap(recovered[identity]?.percent), 5, accuracy: 0.000_001)
    }

    func testPIDReuseDoesNotShareBaseline() {
        var calculator = GPUIntervalCalculator()
        _ = calculator.consume(sample: sample([key: 100]),
                               identitiesByPID: [42: identity],
                               monotonicNanoseconds: 1_000)
        let reused = ProcessIdentity(pid: 42, startMicroseconds: 2_000)
        let result = calculator.consume(sample: sample([key: 200]),
                                        identitiesByPID: [42: reused],
                                        monotonicNanoseconds: 2_000)
        XCTAssertNil(result[reused]?.percent)
        XCTAssertNil(result[identity])
    }

    func testClientAdditionAndRemovalEachRequireANewBaseline() throws {
        var calculator = GPUIntervalCalculator()
        let second = GPUCounterKey(registryID: 11, slot: 0, api: "Metal")
        _ = calculator.consume(sample: sample([key: 100]),
                               identitiesByPID: [42: identity],
                               monotonicNanoseconds: 1_000)
        let added = calculator.consume(sample: sample([key: 150, second: 20]),
                                       identitiesByPID: [42: identity],
                                       monotonicNanoseconds: 2_000)
        XCTAssertNil(added[identity]?.percent)
        let stable = calculator.consume(sample: sample([key: 200, second: 30]),
                                        identitiesByPID: [42: identity],
                                        monotonicNanoseconds: 3_000)
        XCTAssertEqual(try XCTUnwrap(stable[identity]?.percent), 6, accuracy: 0.000_001)
        let removed = calculator.consume(sample: sample([key: 250]),
                                         identitiesByPID: [42: identity],
                                         monotonicNanoseconds: 4_000)
        XCTAssertNil(removed[identity]?.percent)
    }

    func testOverflowAndNonAdvancingClockProduceNil() {
        var calculator = GPUIntervalCalculator()
        let second = GPUCounterKey(registryID: 12, slot: 0, api: "Metal")
        _ = calculator.consume(sample: sample([key: 0, second: 0]),
                               identitiesByPID: [42: identity],
                               monotonicNanoseconds: 1_000)
        let overflow = calculator.consume(sample: sample([key: .max, second: 1]),
                                          identitiesByPID: [42: identity],
                                          monotonicNanoseconds: 2_000)
        XCTAssertNil(overflow[identity]?.percent)
        XCTAssertNil(overflow[identity]?.accumulatedNanoseconds)
        let sameClock = calculator.consume(sample: sample([key: .max, second: 1]),
                                           identitiesByPID: [42: identity],
                                           monotonicNanoseconds: 2_000)
        XCTAssertNil(sameClock[identity]?.percent)
    }

    func testDeviceNilAndZeroRemainDistinctAndSnapshotDefaultsStayCompatible() {
        let unknown = GPUDeviceMetrics(name: "GPU", deviceUtilizationPercent: nil,
                                       rendererUtilizationPercent: nil, tilerUtilizationPercent: nil)
        let idle = GPUDeviceMetrics(name: "GPU", deviceUtilizationPercent: 0,
                                    rendererUtilizationPercent: 0, tilerUtilizationPercent: 0)
        XCTAssertNil(unknown.deviceUtilizationPercent)
        XCTAssertEqual(idle.deviceUtilizationPercent, 0)

        let snapshot = ProcessSnapshot(processes: [], timestamp: Date(), collectionMilliseconds: 1)
        XCTAssertFalse(snapshot.gpuMonitoringAvailable)
        XCTAssertTrue(snapshot.gpuDevices.isEmpty)
        XCTAssertEqual(snapshot.gpuCollectionMilliseconds, 0)
    }

    func testProductionCollectorSmokePreservesFirstIntervalSemantics() {
        let snapshot = ProcessSampler().sample()
        XCTAssertGreaterThanOrEqual(snapshot.gpuCollectionMilliseconds, 0)
        let collectionText = String(format: "%.3f", snapshot.gpuCollectionMilliseconds)
        print("ProcessGPU smoke: available=\(snapshot.gpuMonitoringAvailable) " +
              "devices=\(snapshot.gpuDevices.count) " +
              "collection_ms=\(collectionText)")
        guard let ownProcess = snapshot.processes.first(where: { $0.pid == Int32(getpid()) }) else {
            return XCTFail("test process should be present in the shared snapshot")
        }
        // A first production observation is never enough to derive a rate,
        // whether this process happens to have a framework-created client or not.
        XCTAssertNil(ownProcess.gpuPercent)
        if snapshot.gpuMonitoringAvailable {
            XCTAssertFalse(snapshot.gpuDevices.isEmpty)
        }
    }

    private func sample(_ counters: [GPUCounterKey: UInt64]) -> GPURegistrySample {
        GPURegistrySample(
            available: true,
            observations: counters.isEmpty
                ? [:]
                : [42: GPUPIDObservation(counters: counters)],
            devices: []
        )
    }
}
