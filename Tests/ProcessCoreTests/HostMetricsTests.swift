import Darwin
import XCTest
@testable import ProcessCore

final class HostMetricsTests: XCTestCase {
    private func ticks(_ user: UInt32, _ system: UInt32, _ idle: UInt32, _ nice: UInt32) -> HostCPUTicks {
        HostCPUTicks(user: user, system: system, idle: idle, nice: nice)
    }

    func testHostCPUUsesAllTickClassesAndNormalizesWholeMacToOneHundred() {
        XCTAssertEqual(HostCPUPercentCalculator.calculate(
            previous: ticks(10, 20, 30, 40), current: ticks(20, 30, 50, 50)
        )!, 60, accuracy: 0.0001)
        XCTAssertEqual(HostCPUPercentCalculator.calculate(
            previous: ticks(1, 1, 1, 1), current: ticks(11, 11, 1, 11)
        )!, 100, accuracy: 0.0001)
        XCTAssertEqual(HostCPUPercentCalculator.calculate(
            previous: ticks(1, 1, 1, 1), current: ticks(1, 1, 41, 1)
        )!, 0, accuracy: 0.0001)
    }

    func testHostCPUFirstFailureZeroIntervalResetAndWrapAreDistinct() {
        XCTAssertNil(HostCPUPercentCalculator.calculate(previous: nil, current: ticks(1, 1, 1, 1)))
        XCTAssertNil(HostCPUPercentCalculator.calculate(previous: ticks(1, 1, 1, 1), current: nil))
        XCTAssertNil(HostCPUPercentCalculator.calculate(previous: ticks(2, 2, 2, 2), current: ticks(2, 2, 2, 2)))
        XCTAssertNil(HostCPUPercentCalculator.calculate(previous: ticks(100, 100, 100, 100), current: ticks(2, 2, 2, 2)))

        let prior = UInt32.max - 4
        let wrapped = HostCPUPercentCalculator.calculate(
            previous: ticks(prior, prior, prior, prior), current: ticks(5, 5, 5, 5)
        )
        XCTAssertEqual(wrapped!, 75, accuracy: 0.0001)
    }

    func testMemorySubtractsReclaimablePagesWithoutDoubleCountingSpeculativeCache() throws {
        let pages = HostMemoryPages(
            pageSize: 1, freePages: 100, speculativePages: 20,
            internalPages: 500, purgeablePages: 10, wiredPages: 50,
            compressorPages: 50, externalPages: 200
        )
        let metrics = try XCTUnwrap(HostMemoryMetrics(pages: pages, totalBytes: 1_000))
        XCTAssertEqual(metrics.usedBytes, 710, "reclaimable is (100 - 20) + 200 + 10 = 290")
        XCTAssertEqual(metrics.totalBytes, 1_000)

        let oldVMSubtotal = (pages.internalPages - pages.purgeablePages)
            + pages.wiredPages + pages.compressorPages
        XCTAssertEqual(oldVMSubtotal, 590)
        XCTAssertEqual(metrics.usedBytes - oldVMSubtotal, 120,
                       "physical minus reclaimable also includes OS-reserved use outside the VM subtotal")
    }

    func testMemoryRejectsReclaimableUnderflowOverflowAndInvalidPhysicalTotal() throws {
        XCTAssertNil(HostMemoryMetrics(
            pages: HostMemoryPages(pageSize: 1, freePages: 1, speculativePages: 2,
                                   internalPages: 0, purgeablePages: 0, wiredPages: 0,
                                   compressorPages: 0, externalPages: 0),
            totalBytes: 1_000_000
        ))
        XCTAssertNil(HostMemoryMetrics(
            pages: HostMemoryPages(pageSize: 1, freePages: UInt64.max, speculativePages: 0,
                                   internalPages: 0, purgeablePages: 0, wiredPages: 0,
                                   compressorPages: 0, externalPages: 1),
            totalBytes: UInt64.max
        ))
        XCTAssertNil(HostMemoryMetrics(
            pages: HostMemoryPages(pageSize: 1, freePages: UInt64.max - 1, speculativePages: 0,
                                   internalPages: 0, purgeablePages: 1, wiredPages: 0,
                                   compressorPages: 0, externalPages: 1),
            totalBytes: UInt64.max
        ))
        XCTAssertNil(HostMemoryMetrics(
            pages: HostMemoryPages(pageSize: UInt64.max, freePages: 2, speculativePages: 0,
                                   internalPages: 0, purgeablePages: 0, wiredPages: 0,
                                   compressorPages: 0, externalPages: 0),
            totalBytes: UInt64.max
        ))
        let pages = HostMemoryPages(pageSize: 4_096, freePages: 1, speculativePages: 0,
                                    internalPages: 0, purgeablePages: 0, wiredPages: 0,
                                    compressorPages: 0, externalPages: 0)
        XCTAssertNil(HostMemoryMetrics(pages: pages, totalBytes: 0))
        XCTAssertNil(HostMemoryMetrics(pages: pages, totalBytes: 1_024))

        let validZero = try XCTUnwrap(HostMemoryMetrics(
            pages: HostMemoryPages(pageSize: 1, freePages: 100, speculativePages: 0,
                                   internalPages: 0, purgeablePages: 0, wiredPages: 0,
                                   compressorPages: 0, externalPages: 0),
            totalBytes: 100
        ))
        XCTAssertEqual(validZero.usedBytes, 0)
        XCTAssertEqual(validZero.utilizationPercent, 0)
    }

    func testGPUAcceptsSingleValidDeviceWithoutCombiningDevices() {
        func device(_ value: Double?) -> GPUDeviceMetrics {
            GPUDeviceMetrics(name: "GPU", deviceUtilizationPercent: value,
                             rendererUtilizationPercent: nil, tilerUtilizationPercent: nil)
        }
        XCTAssertNil(HostGPUUtilization.percent(devices: []))
        XCTAssertNil(HostGPUUtilization.percent(devices: [device(nil)]))
        XCTAssertEqual(HostGPUUtilization.percent(devices: [device(0)]), 0)
        XCTAssertEqual(HostGPUUtilization.percent(devices: [device(100)]), 100)
        XCTAssertNil(HostGPUUtilization.percent(devices: [device(-1)]))
        XCTAssertNil(HostGPUUtilization.percent(devices: [device(101)]))
        XCTAssertNil(HostGPUUtilization.percent(devices: [device(.nan)]))
        XCTAssertNil(HostGPUUtilization.percent(devices: [device(20), device(30)]))
        XCTAssertEqual(HostGPUUtilization.percent(devices: [device(50)], monitoringAvailable: false), 50)
    }

    func testVMInfo64Rev1PrefixAcceptsOlderResponseAndRejectsShortPrefix() {
        XCTAssertEqual(HostVMInfo64Layout.requiredCount, 38,
                       "Mach ABI rev1 prefix is 152 bytes / 4-byte integer_t")
        XCTAssertLessThanOrEqual(HostVMInfo64Layout.requiredCount, HostVMInfo64Layout.latestCount,
                                 "An SDK may expose the rev1 prefix or append newer fields")
        XCTAssertTrue(HostVMInfo64Layout.hasRequiredPrefix(returnedCount: HostVMInfo64Layout.requiredCount))
        XCTAssertTrue(HostVMInfo64Layout.hasRequiredPrefix(returnedCount: HostVMInfo64Layout.latestCount))
        XCTAssertFalse(HostVMInfo64Layout.hasRequiredPrefix(returnedCount: HostVMInfo64Layout.requiredCount - 1))
    }

    func testSnapshotDefaultsRemainSourceCompatible() {
        let snapshot = ProcessSnapshot(processes: [], timestamp: Date(), collectionMilliseconds: 0)
        XCTAssertNil(snapshot.hostMetrics.cpuPercent)
        XCTAssertNil(snapshot.hostMetrics.memory)
    }

    func testHostSamplerResetMakesResumeSampleABaseline() {
        var samples = [ticks(10, 10, 10, 10), ticks(20, 20, 20, 20), ticks(30, 30, 30, 30)]
        let sampler = HostMetricsSampler(cpuReader: { samples.removeFirst() }, memoryReader: { nil })
        XCTAssertNil(sampler.sample().cpuPercent)
        XCTAssertEqual(sampler.sample().cpuPercent!, 75, accuracy: 0.0001)
        sampler.resetCPUBaseline()
        XCTAssertNil(sampler.sample().cpuPercent, "resume/reset must not bridge the stopped interval")
    }

    func testRealHostSmokeRetainsRawMemoryAndFirstCPUSampleIsNil() throws {
        let sampler = ProcessSampler()
        let first = sampler.sample()
        XCTAssertNil(first.hostMetrics.cpuPercent)
        let memory = try XCTUnwrap(first.hostMetrics.memory)
        XCTAssertGreaterThan(memory.totalBytes, 0)
        XCTAssertGreaterThan(memory.pages.pageSize, 0)
        XCTAssertLessThanOrEqual(memory.usedBytes, memory.totalBytes)
    }

    func testRepeatedHostSamplingDoesNotLeakHostSendRights() throws {
        let sampler = ProcessSampler()
        _ = sampler.sample()
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        func refs() throws -> mach_port_urefs_t {
            var value: mach_port_urefs_t = 0
            let result = mach_port_get_refs(
                mach_task_self_, host, mach_port_right_t(MACH_PORT_RIGHT_SEND), &value
            )
            guard result == KERN_SUCCESS else {
                throw NSError(domain: NSMachErrorDomain, code: Int(result))
            }
            return value
        }
        let before = try refs()
        for _ in 0..<12 { _ = sampler.sample() }
        XCTAssertEqual(try refs(), before)
    }
}
