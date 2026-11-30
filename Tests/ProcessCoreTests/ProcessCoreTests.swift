import CProcessProbe
import Darwin
import XCTest
@testable import ProcessCore

private final class BusyWorkerState: @unchecked Sendable {
    let lock = NSLock()
    var running = true
}

final class ProcessCoreTests: XCTestCase {
    func testCPUBaselineWarmupAndElapsedTime() {
        XCTAssertNil(CPUPercentCalculator.calculate(
            previousNanoseconds: nil,
            currentNanoseconds: 10,
            elapsedNanoseconds: 1
        ))
        XCTAssertEqual(CPUPercentCalculator.calculate(
            previousNanoseconds: 1_000,
            currentNanoseconds: 1_500,
            elapsedNanoseconds: 1_000
        )!, 50.0, accuracy: 0.000_001)
    }

    func testCPUCanExceedOneHundredPercentForMultipleCores() {
        let percentage = CPUPercentCalculator.calculate(
            previousNanoseconds: 0,
            currentNanoseconds: 2_500,
            elapsedNanoseconds: 1_000
        )
        XCTAssertEqual(percentage!, 250.0, accuracy: 0.000_001)
    }

    func testCPUCounterRollbackAndZeroElapsedAreMissing() {
        XCTAssertNil(CPUPercentCalculator.calculate(
            previousNanoseconds: 500,
            currentNanoseconds: 499,
            elapsedNanoseconds: 1_000
        ))
        XCTAssertNil(CPUPercentCalculator.calculate(
            previousNanoseconds: 500,
            currentNanoseconds: 500,
            elapsedNanoseconds: 0
        ))
    }

    func testIdentityIncludesStartTimeForPIDReuse() {
        let first = ProcessIdentity(pid: 42, startMicroseconds: 100)
        let reused = ProcessIdentity(pid: 42, startMicroseconds: 101)
        XCTAssertNotEqual(first, reused)
        XCTAssertEqual(Set([first, reused]).count, 2)
    }

    func testProcargsParserStopsBeforeEnvironment() {
        var payload = rawInt32(2)
        payload += Array("/usr/bin/demo".utf8) + [0]
        payload += [0] // KERN_PROCARGS2 padding before argv.
        payload += Array("demo".utf8) + [0]
        payload += Array("--mode".utf8) + [0]
        payload += Array("SECRET=must-not-appear".utf8) + [0]

        var output = [CChar](repeating: 0, count: 256)
        let result = payload.withUnsafeBytes { input in
            output.withUnsafeMutableBufferPointer { destination in
                cp_format_procargs2(input.baseAddress,
                                     input.count,
                                     destination.baseAddress,
                                     destination.count)
            }
        }
        XCTAssertEqual(result, 11) // "demo --mode"
        XCTAssertEqual(String(cString: output), "demo --mode")
        XCTAssertFalse(String(cString: output).contains("SECRET"))
    }

    func testProcargsParserRejectsTruncatedArgumentAndSmallOutput() {
        var truncated = rawInt32(1)
        truncated += Array("/usr/bin/demo".utf8) + [0, 0]
        truncated += Array("demo".utf8) // no terminating NUL
        var output = [CChar](repeating: 0, count: 64)
        let parseResult = truncated.withUnsafeBytes { input in
            output.withUnsafeMutableBufferPointer { destination in
                cp_format_procargs2(input.baseAddress,
                                     input.count,
                                     destination.baseAddress,
                                     destination.count)
            }
        }
        XCTAssertEqual(parseResult, Int32(CP_PROCESS_PARSE_ERROR))

        var valid = rawInt32(1)
        valid += Array("/usr/bin/demo".utf8) + [0, 0]
        valid += Array("demo".utf8) + [0]
        var tiny = [CChar](repeating: 0, count: 4)
        let smallResult = valid.withUnsafeBytes { input in
            tiny.withUnsafeMutableBufferPointer { destination in
                cp_format_procargs2(input.baseAddress,
                                     input.count,
                                     destination.baseAddress,
                                     destination.count)
            }
        }
        XCTAssertEqual(smallResult, Int32(CP_PROCESS_BUFFER_TOO_SMALL))
    }

    func testProcargsParserRejectsAmbiguousEmptyArgv0BeforeEnvironment() {
        var payload = rawInt32(1)
        payload += Array("/usr/bin/demo".utf8) + [0, 0]
        // If an empty argv[0] is mistaken for padding, this value would look
        // like the first argument. It must never be exposed as command text.
        payload += Array("SECRET=do-not-leak".utf8) + [0]
        var output = [CChar](repeating: 0, count: 256)
        let result = payload.withUnsafeBytes { input in
            output.withUnsafeMutableBufferPointer { destination in
                cp_format_procargs2(input.baseAddress,
                                     input.count,
                                     destination.baseAddress,
                                     destination.count)
            }
        }
        XCTAssertEqual(result, Int32(CP_PROCESS_PARSE_ERROR))
        XCTAssertEqual(output[0], 0)
    }

    func testSamplerEnumeratesOwnIdentityAndDoesNotInventFirstCPUValue() {
        let sampler = ProcessSampler()
        let first = sampler.sample()
        guard let ownFirst = first.processes.first(where: { $0.pid == Int32(getpid()) }) else {
            return XCTFail("the test process should be present in proc_listpids")
        }
        XCTAssertEqual(ownFirst.identity.pid, Int32(getpid()))
        XCTAssertGreaterThan(ownFirst.identity.startMicroseconds, 0)
        XCTAssertNil(ownFirst.cpuPercent)
        XCTAssertGreaterThanOrEqual(first.collectionMilliseconds, 0)

        let second = sampler.sample()
        guard let ownSecond = second.processes.first(where: { $0.pid == Int32(getpid()) }) else {
            return XCTFail("the test process should remain present")
        }
        XCTAssertEqual(ownFirst.identity, ownSecond.identity)
        if let resident = ownSecond.residentBytes {
            XCTAssertGreaterThan(resident, 0)
        }
    }

    func testSamplerCPUTracksGetrusageDuringBusyIntervalAndReportsResidentAllocation() {
        let sampler = ProcessSampler()
        let initial = sampler.sample()
        guard let initialOwn = initial.processes.first(where: { $0.pid == Int32(getpid()) }) else {
            return XCTFail("the test process should be present before the load interval")
        }

        // Keep a resident, touched allocation in this test process. It is
        // released below and does not affect any other process.
        let allocationSize = 64 * 1024 * 1024
        let allocation = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: allocationSize)
        for offset in stride(from: 0, to: allocationSize, by: 4096) {
            allocation[offset] = 0xA5
        }

        let workerState = BusyWorkerState()
        let worker = Thread {
            var accumulator: UInt64 = 0
            while true {
                for value in 0..<200_000 {
                    accumulator &+= UInt64(value) ^ 0x9E3779B97F4A7C15
                }
                workerState.lock.lock()
                let shouldStop = !workerState.running
                workerState.lock.unlock()
                if shouldStop {
                    // Keep the accumulator observable until the loop exits so
                    // the optimizer cannot discard the work.
                    _ = accumulator
                    break
                }
            }
        }
        worker.start()

        let usageStart = processCPUTimeNanoseconds()
        let clockStart = cp_monotonic_time_nanoseconds()
        usleep(250_000)
        let second = sampler.sample()
        let clockEnd = cp_monotonic_time_nanoseconds()
        let usageEnd = processCPUTimeNanoseconds()

        workerState.lock.lock()
        workerState.running = false
        workerState.lock.unlock()
        while !worker.isFinished {
            usleep(1_000)
        }
        allocation.deallocate()

        guard let own = second.processes.first(where: { $0.pid == initialOwn.pid }) else {
            return XCTFail("the test process should remain present during the load interval")
        }
        guard let cpuPercent = own.cpuPercent else {
            return XCTFail("CPU should be measured after a warm-up sample")
        }
        guard let usageStart, let usageEnd,
              clockEnd > clockStart, usageEnd >= usageStart else {
            return XCTFail("getrusage/monotonic clock should be available")
        }

        let usageCPU = usageEnd - usageStart
        let elapsed = clockEnd - clockStart
        let usagePercent = Double(usageCPU) / Double(elapsed) * 100.0
        // Both measurements cover the busy interval, but the sampler's own
        // process read occurs inside the boundaries. Allow scheduling and
        // enumeration skew while rejecting an unconverted Mach-tick result.
        XCTAssertGreaterThan(usagePercent, 5.0)
        XCTAssertGreaterThan(cpuPercent, 5.0)
        XCTAssertLessThan(abs(cpuPercent - usagePercent), max(usagePercent * 0.75, 25.0))

        if let resident = own.residentBytes {
            XCTAssertGreaterThan(resident, UInt64(allocationSize / 2))
        }
    }

    private func rawInt32(_ value: Int32) -> [UInt8] {
        var value = value
        return withUnsafeBytes(of: &value) { Array($0) }
    }

    private func processCPUTimeNanoseconds() -> UInt64? {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        guard usage.ru_utime.tv_sec >= 0, usage.ru_utime.tv_usec >= 0,
              usage.ru_stime.tv_sec >= 0, usage.ru_stime.tv_usec >= 0 else {
            return nil
        }
        let userSeconds = UInt64(usage.ru_utime.tv_sec)
        let userMicroseconds = UInt64(usage.ru_utime.tv_usec)
        let systemSeconds = UInt64(usage.ru_stime.tv_sec)
        let systemMicroseconds = UInt64(usage.ru_stime.tv_usec)
        let user = userSeconds.multipliedReportingOverflow(by: 1_000_000_000)
        let userFraction = userMicroseconds.multipliedReportingOverflow(by: 1_000)
        let system = systemSeconds.multipliedReportingOverflow(by: 1_000_000_000)
        let systemFraction = systemMicroseconds.multipliedReportingOverflow(by: 1_000)
        guard !user.overflow, !userFraction.overflow,
              !system.overflow, !systemFraction.overflow else {
            return nil
        }
        let userTotal = user.partialValue.addingReportingOverflow(userFraction.partialValue)
        let systemTotal = system.partialValue.addingReportingOverflow(systemFraction.partialValue)
        guard !userTotal.overflow, !systemTotal.overflow else { return nil }
        let total = userTotal.partialValue.addingReportingOverflow(systemTotal.partialValue)
        return total.overflow ? nil : total.partialValue
    }
}
