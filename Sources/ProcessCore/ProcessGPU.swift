import Foundation
import IOKit

/// Whole-device utilization values reported by the GPU driver. These system
/// percentages are separate from per-process accumulated GPU-time rates.
public struct GPUDeviceMetrics: Sendable {
    public let name: String
    public let deviceUtilizationPercent: Double?
    public let rendererUtilizationPercent: Double?
    public let tilerUtilizationPercent: Double?

    public init(name: String,
                deviceUtilizationPercent: Double?,
                rendererUtilizationPercent: Double?,
                tilerUtilizationPercent: Double?) {
        self.name = name
        self.deviceUtilizationPercent = deviceUtilizationPercent
        self.rendererUtilizationPercent = rendererUtilizationPercent
        self.tilerUtilizationPercent = tilerUtilizationPercent
    }
}

struct GPUCounterKey: Hashable, Sendable {
    let registryID: UInt64
    let slot: Int
    let api: String
}

struct GPUPIDObservation: Sendable {
    let counters: [GPUCounterKey: UInt64]
}

struct GPURegistrySample: Sendable {
    let available: Bool
    let observations: [Int32: GPUPIDObservation]
    let devices: [GPUDeviceMetrics]
}

struct GPUProcessMetrics: Sendable {
    let percent: Double?
    let accumulatedNanoseconds: UInt64?
}

/// Pure state machine for accumulated GPU-time counters. Counter rates are
/// intentionally not capped at 100%: concurrent engines, clients, or devices
/// can accumulate more than one second of GPU time during one wall-clock second.
struct GPUIntervalCalculator {
    private struct Baseline {
        let monotonicNanoseconds: UInt64
        let counters: [GPUCounterKey: UInt64]
    }

    private var baselines: [ProcessIdentity: Baseline] = [:]

    mutating func reset() {
        baselines.removeAll(keepingCapacity: true)
    }

    mutating func consume(sample: GPURegistrySample?,
                          identitiesByPID: [Int32: ProcessIdentity],
                          monotonicNanoseconds: UInt64) -> [ProcessIdentity: GPUProcessMetrics] {
        guard let sample, sample.available else {
            reset()
            return [:]
        }

        var result: [ProcessIdentity: GPUProcessMetrics] = [:]
        var liveObservedIdentities = Set<ProcessIdentity>()
        for (pid, observation) in sample.observations {
            guard let identity = identitiesByPID[pid], !observation.counters.isEmpty else { continue }
            liveObservedIdentities.insert(identity)

            let accumulated = checkedSum(observation.counters.values)
            var percent: Double?
            if let previous = baselines[identity],
               previous.counters.keys == observation.counters.keys,
               monotonicNanoseconds >= previous.monotonicNanoseconds {
                let elapsed = monotonicNanoseconds - previous.monotonicNanoseconds
                var delta: UInt64 = 0
                var valid = elapsed > 0
                if valid {
                    for (key, current) in observation.counters {
                        guard let old = previous.counters[key], current >= old else {
                            valid = false
                            break
                        }
                        let addition = delta.addingReportingOverflow(current - old)
                        guard !addition.overflow else {
                            valid = false
                            break
                        }
                        delta = addition.partialValue
                    }
                }
                if valid {
                    percent = (Double(delta) / Double(elapsed)) * 100.0
                }
            }

            baselines[identity] = Baseline(
                monotonicNanoseconds: monotonicNanoseconds,
                counters: observation.counters
            )
            result[identity] = GPUProcessMetrics(
                percent: percent,
                accumulatedNanoseconds: accumulated
            )
        }

        // A missing client must break the interval. It is unknown, not zero.
        baselines = baselines.filter { liveObservedIdentities.contains($0.key) }
        return result
    }

    private func checkedSum<S: Sequence>(_ values: S) -> UInt64? where S.Element == UInt64 {
        var sum: UInt64 = 0
        for value in values {
            let addition = sum.addingReportingOverflow(value)
            guard !addition.overflow else { return nil }
            sum = addition.partialValue
        }
        return sum
    }
}

enum GPURegistryCollector {
    static func collect() -> GPURegistrySample? {
        guard let matching = IOServiceMatching("IOAccelerator") else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var countersByPID: [Int32: [GPUCounterKey: UInt64]] = [:]
        var devices: [GPUDeviceMetrics] = []
        var foundAccelerator = false
        var foundSupportedAppUsage = false

        while true {
            let accelerator = IOIteratorNext(iterator)
            guard accelerator != 0 else { break }
            defer { IOObjectRelease(accelerator) }
            foundAccelerator = true
            devices.append(deviceMetrics(for: accelerator))
            visitChildren(
                of: accelerator,
                countersByPID: &countersByPID,
                foundSupportedAppUsage: &foundSupportedAppUsage
            )
        }
        guard foundAccelerator else { return nil }

        let observations = countersByPID.mapValues { GPUPIDObservation(counters: $0) }
        return GPURegistrySample(
            available: foundSupportedAppUsage,
            observations: observations,
            devices: devices
        )
    }

    private static func visitChildren(
        of parent: io_registry_entry_t,
        countersByPID: inout [Int32: [GPUCounterKey: UInt64]],
        foundSupportedAppUsage: inout Bool
    ) {
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(parent, kIOServicePlane, &iterator) == KERN_SUCCESS else {
            return
        }
        defer { IOObjectRelease(iterator) }

        while true {
            let child = IOIteratorNext(iterator)
            guard child != 0 else { break }
            defer { IOObjectRelease(child) }

            if registryClass(of: child) == "AGXDeviceUserClient" {
                collectUserClient(
                    child,
                    countersByPID: &countersByPID,
                    foundSupportedAppUsage: &foundSupportedAppUsage
                )
            }
            visitChildren(
                of: child,
                countersByPID: &countersByPID,
                foundSupportedAppUsage: &foundSupportedAppUsage
            )
        }
    }

    private static func collectUserClient(
        _ client: io_registry_entry_t,
        countersByPID: inout [Int32: [GPUCounterKey: UInt64]],
        foundSupportedAppUsage: inout Bool
    ) {
        guard let creator = property("IOUserClientCreator", of: client) as? String,
              let pid = creatorPID(creator),
              let appUsage = property("AppUsage", of: client) as? [[String: Any]] else {
            return
        }
        foundSupportedAppUsage = true

        var registryID: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(client, &registryID) == KERN_SUCCESS else { return }
        for (slot, entry) in appUsage.enumerated() {
            guard let api = entry["API"] as? String,
                  let value = unsignedInteger(entry["accumulatedGPUTime"]) else { continue }
            let key = GPUCounterKey(registryID: registryID, slot: slot, api: api)
            countersByPID[pid, default: [:]][key] = value
        }
    }

    private static func deviceMetrics(for accelerator: io_registry_entry_t) -> GPUDeviceMetrics {
        var nameBuffer = [CChar](repeating: 0, count: 128)
        let name = IORegistryEntryGetName(accelerator, &nameBuffer) == KERN_SUCCESS
            ? String(cString: nameBuffer) : "GPU"
        let statistics = property("PerformanceStatistics", of: accelerator) as? [String: Any]
        return GPUDeviceMetrics(
            name: name,
            deviceUtilizationPercent: double(statistics?["Device Utilization %"]),
            rendererUtilizationPercent: double(statistics?["Renderer Utilization %"]),
            tilerUtilizationPercent: double(statistics?["Tiler Utilization %"])
        )
    }

    private static func property(_ name: String, of entry: io_registry_entry_t) -> Any? {
        IORegistryEntryCreateCFProperty(entry, name as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
    }

    private static func registryClass(of entry: io_registry_entry_t) -> String {
        var buffer = [CChar](repeating: 0, count: 128)
        guard IOObjectGetClass(entry, &buffer) == KERN_SUCCESS else { return "" }
        return String(cString: buffer)
    }

    private static func creatorPID(_ creator: String) -> Int32? {
        guard creator.hasPrefix("pid "),
              let token = creator.dropFirst(4).split(separator: ",", maxSplits: 1).first else {
            return nil
        }
        return Int32(token)
    }

    private static func unsignedInteger(_ value: Any?) -> UInt64? {
        guard let number = value as? NSNumber else { return nil }
        let decimal = number.decimalValue
        guard decimal >= 0, decimal <= Decimal(UInt64.max) else { return nil }
        return number.uint64Value
    }

    private static func double(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber else { return nil }
        let result = number.doubleValue
        return result.isFinite ? result : nil
    }
}
