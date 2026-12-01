import Darwin
import Foundation

/// Raw host CPU ticks returned by HOST_CPU_LOAD_INFO. Values are UInt32 on
/// Darwin and can wrap independently during a long-running boot session.
public struct HostCPUTicks: Equatable, Sendable {
    public let user: UInt32
    public let system: UInt32
    public let idle: UInt32
    public let nice: UInt32

    public init(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }
}

public enum HostCPUPercentCalculator {
    /// Returns whole-Mac CPU occupancy. Unlike per-process CPU, the result is
    /// normalized by the total ticks for all logical CPUs and is 0...100%.
    public static func calculate(previous: HostCPUTicks?, current: HostCPUTicks?) -> Double? {
        guard let previous, let current else { return nil }
        guard let user = delta(previous.user, current.user),
              let system = delta(previous.system, current.system),
              let idle = delta(previous.idle, current.idle),
              let nice = delta(previous.nice, current.nice) else { return nil }
        let busy = UInt64(user) + UInt64(system) + UInt64(nice)
        let total = busy + UInt64(idle)
        guard total > 0 else { return nil }
        return Double(busy) / Double(total) * 100
    }

    private static func delta(_ previous: UInt32, _ current: UInt32) -> UInt32? {
        if current >= previous { return current - previous }
        // A genuine UInt32 wrap crosses the midpoint. A small rollback is a
        // reset/restart and must establish a fresh baseline rather than emit a
        // huge, invented interval.
        guard previous > UInt32.max / 2, current < UInt32.max / 2 else { return nil }
        return current &- previous
    }
}

/// Raw HOST_VM_INFO64 page counts retained for diagnostics and verification.
public struct HostMemoryPages: Equatable, Sendable {
    public let pageSize: UInt64
    public let freePages: UInt64
    public let speculativePages: UInt64
    public let internalPages: UInt64
    public let purgeablePages: UInt64
    public let wiredPages: UInt64
    public let compressorPages: UInt64
    public let externalPages: UInt64

    public init(pageSize: UInt64,
                freePages: UInt64,
                speculativePages: UInt64,
                internalPages: UInt64,
                purgeablePages: UInt64,
                wiredPages: UInt64,
                compressorPages: UInt64,
                externalPages: UInt64) {
        self.pageSize = pageSize
        self.freePages = freePages
        self.speculativePages = speculativePages
        self.internalPages = internalPages
        self.purgeablePages = purgeablePages
        self.wiredPages = wiredPages
        self.compressorPages = compressorPages
        self.externalPages = externalPages
    }
}

public struct HostMemoryMetrics: Equatable, Sendable {
    public let pages: HostMemoryPages
    public let usedBytes: UInt64
    public let totalBytes: UInt64
    public var utilizationPercent: Double { Double(usedBytes) / Double(totalBytes) * 100 }

    public init?(pages: HostMemoryPages, totalBytes: UInt64) {
        guard pages.pageSize > 0, totalBytes > 0,
              pages.freePages >= pages.speculativePages else { return nil }
        // free_count already includes speculative pages, while speculative
        // file pages are also represented in external_page_count. Subtract
        // speculative from free before adding external to avoid excluding the
        // same reclaimable pages twice.
        let immediatelyFree = pages.freePages - pages.speculativePages
        let sum1 = immediatelyFree.addingReportingOverflow(pages.externalPages)
        guard !sum1.overflow else { return nil }
        let sum2 = sum1.partialValue.addingReportingOverflow(pages.purgeablePages)
        guard !sum2.overflow else { return nil }
        let reclaimableBytes = sum2.partialValue.multipliedReportingOverflow(by: pages.pageSize)
        guard !reclaimableBytes.overflow,
              reclaimableBytes.partialValue <= totalBytes else { return nil }
        self.pages = pages
        self.usedBytes = totalBytes - reclaimableBytes.partialValue
        self.totalBytes = totalBytes
    }
}

public struct HostMetrics: Equatable, Sendable {
    public let cpuPercent: Double?
    public let memory: HostMemoryMetrics?

    public init(cpuPercent: Double? = nil, memory: HostMemoryMetrics? = nil) {
        self.cpuPercent = cpuPercent
        self.memory = memory
    }
}

final class HostMetricsSampler {
    private var previousCPUTicks: HostCPUTicks?
    private let cpuReader: () -> HostCPUTicks?
    private let memoryReader: () -> HostMemoryMetrics?

    init(cpuReader: @escaping () -> HostCPUTicks? = HostMetricsSampler.readCPUTicks,
         memoryReader: @escaping () -> HostMemoryMetrics? = HostMetricsSampler.readMemory) {
        self.cpuReader = cpuReader
        self.memoryReader = memoryReader
    }

    func resetCPUBaseline() { previousCPUTicks = nil }

    func sample() -> HostMetrics {
        let currentTicks = cpuReader()
        let cpu = HostCPUPercentCalculator.calculate(previous: previousCPUTicks, current: currentTicks)
        // A failed read breaks the interval; do not bridge it later.
        previousCPUTicks = currentTicks
        return HostMetrics(cpuPercent: cpu, memory: memoryReader())
    }

    private static func readCPUTicks() -> HostCPUTicks? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var info = host_cpu_load_info_data_t()
        let expectedCount = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size
        )
        var count = expectedCount
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS, count >= expectedCount else { return nil }
        return HostCPUTicks(
            user: info.cpu_ticks.0,
            system: info.cpu_ticks.1,
            idle: info.cpu_ticks.2,
            nice: info.cpu_ticks.3
        )
    }

    private static func readMemory() -> HostMemoryMetrics? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var pageSize: vm_size_t = 0
        guard host_page_size(host, &pageSize) == KERN_SUCCESS else { return nil }
        var info = vm_statistics64_data_t()
        let expectedCount = HostVMInfo64Layout.requiredCount
        var count = expectedCount
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS,
              HostVMInfo64Layout.hasRequiredPrefix(returnedCount: count) else { return nil }
        let pages = HostMemoryPages(
            pageSize: UInt64(pageSize),
            freePages: UInt64(info.free_count),
            speculativePages: UInt64(info.speculative_count),
            internalPages: UInt64(info.internal_page_count),
            purgeablePages: UInt64(info.purgeable_count),
            wiredPages: UInt64(info.wire_count),
            compressorPages: UInt64(info.compressor_page_count),
            externalPages: UInt64(info.external_page_count)
        )
        return HostMemoryMetrics(pages: pages, totalBytes: ProcessInfo.processInfo.physicalMemory)
    }
}

/// HOST_VM_INFO64_REV1_COUNT without relying on a C offsetof macro that the
/// Swift importer does not expose. The rev1 prefix ends after the stable
/// total_uncompressed_pages_in_compressor field; newer SDKs may append fields.
enum HostVMInfo64Layout {
    static let requiredCount: mach_msg_type_number_t = {
        let prefixEnd = MemoryLayout<vm_statistics64_data_t>.offset(
            of: \.total_uncompressed_pages_in_compressor
        )! + MemoryLayout<UInt64>.size
        return mach_msg_type_number_t(prefixEnd / MemoryLayout<integer_t>.size)
    }()

    static let latestCount = mach_msg_type_number_t(
        MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
    )

    static func hasRequiredPrefix(returnedCount: mach_msg_type_number_t) -> Bool {
        returnedCount >= requiredCount
    }
}

public enum HostGPUUtilization {
    /// A single device value is meaningful for the supported Apple Silicon
    /// setup. Multiple devices are deliberately not summed or averaged.
    public static func percent(devices: [GPUDeviceMetrics]) -> Double? {
        guard devices.count == 1,
              let value = devices[0].deviceUtilizationPercent,
              value.isFinite, (0...100).contains(value) else { return nil }
        return value
    }

    /// Source-compatible entry point for diagnostic callers. Per-process
    /// capability is intentionally ignored for whole-device utilization.
    public static func percent(devices: [GPUDeviceMetrics], monitoringAvailable: Bool) -> Double? {
        percent(devices: devices)
    }
}
