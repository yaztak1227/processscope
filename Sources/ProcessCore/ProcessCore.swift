import CProcessProbe
import Foundation

/// The PID together with the process start time. A PID alone is not a stable
/// identity because Darwin can reuse it after a process exits.
public struct ProcessIdentity: Hashable, Sendable {
    public let pid: Int32
    public let startMicroseconds: UInt64

    public init(pid: Int32, startMicroseconds: UInt64) {
        self.pid = pid
        self.startMicroseconds = startMicroseconds
    }
}

/// A process row at one point in time.
public struct ProcessRecord: Sendable {
    public let identity: ProcessIdentity
    public var pid: Int32 { identity.pid }
    public let parentPID: Int32
    public let name: String
    public let user: String
    /// CPU used since the previous successful sample, where one fully used
    /// logical CPU is 100%. The first sample, counter rollback, or a missing
    /// counter is nil rather than an invented zero.
    public let cpuPercent: Double?
    /// Darwin physical footprint, when permitted by the OS.
    public let footprintBytes: UInt64?
    /// Resident size (RSS), when permitted by the OS.
    public let residentBytes: UInt64?
    public let threadCount: Int?
    public let startDate: Date
    public let executablePath: String?
    /// A display string made from the argv portion of KERN_PROCARGS2. It never
    /// contains the environment portion of that sysctl payload.
    public let commandLine: String?
    public let status: String
    /// Accumulated driver GPU time across this process's current GPU clients,
    /// in nanoseconds. Multiple clients/devices/APIs may be represented.
    public let gpuTimeNanoseconds: UInt64?
    /// Accumulated GPU-time delta divided by monotonic wall time. This is not
    /// physical device occupancy and may legitimately exceed 100%.
    public let gpuPercent: Double?

    public init(identity: ProcessIdentity,
                parentPID: Int32,
                name: String,
                user: String,
                cpuPercent: Double?,
                footprintBytes: UInt64?,
                residentBytes: UInt64?,
                threadCount: Int?,
                startDate: Date,
                executablePath: String?,
                commandLine: String?,
                status: String,
                gpuPercent: Double? = nil,
                gpuTimeNanoseconds: UInt64? = nil) {
        self.identity = identity
        self.parentPID = parentPID
        self.name = name
        self.user = user
        self.cpuPercent = cpuPercent
        self.footprintBytes = footprintBytes
        self.residentBytes = residentBytes
        self.threadCount = threadCount
        self.startDate = startDate
        self.executablePath = executablePath
        self.commandLine = commandLine
        self.status = status
        self.gpuPercent = gpuPercent
        self.gpuTimeNanoseconds = gpuTimeNanoseconds
    }
}

public struct ProcessSnapshot: Sendable {
    public let processes: [ProcessRecord]
    public let timestamp: Date
    public let collectionMilliseconds: Double
    public let gpuDevices: [GPUDeviceMetrics]
    public let gpuMonitoringAvailable: Bool
    public let gpuCollectionMilliseconds: Double
    public let hostMetrics: HostMetrics

    public init(processes: [ProcessRecord],
                timestamp: Date,
                collectionMilliseconds: Double,
                gpuDevices: [GPUDeviceMetrics] = [],
                gpuMonitoringAvailable: Bool = false,
                gpuCollectionMilliseconds: Double = 0,
                hostMetrics: HostMetrics = HostMetrics()) {
        self.processes = processes
        self.timestamp = timestamp
        self.collectionMilliseconds = collectionMilliseconds
        self.gpuDevices = gpuDevices
        self.gpuMonitoringAvailable = gpuMonitoringAvailable
        self.gpuCollectionMilliseconds = gpuCollectionMilliseconds
        self.hostMetrics = hostMetrics
    }
}

/// Pure CPU percentage calculation used by ProcessSampler and unit tests.
///
/// `cpuTimeNanoseconds` is the sum of Darwin's task user/system counters.
/// `elapsedNanoseconds` comes from a monotonic clock captured for this
/// process, not from the UI's scheduled interval. No logical-core divisor is
/// applied: one core at full utilization is 100%, so a multi-threaded process
/// may legitimately exceed 100%.
public enum CPUPercentCalculator {
    public static func calculate(previousNanoseconds: UInt64,
                                 currentNanoseconds: UInt64,
                                 elapsedNanoseconds: UInt64) -> Double? {
        guard elapsedNanoseconds > 0, currentNanoseconds >= previousNanoseconds else {
            return nil
        }
        let delta = currentNanoseconds - previousNanoseconds
        return (Double(delta) / Double(elapsedNanoseconds)) * 100.0
    }

    public static func calculate(previousNanoseconds: UInt64?,
                                 currentNanoseconds: UInt64?,
                                 elapsedNanoseconds: UInt64?) -> Double? {
        guard let previousNanoseconds,
              let currentNanoseconds,
              let elapsedNanoseconds else {
            return nil
        }
        return calculate(previousNanoseconds: previousNanoseconds,
                         currentNanoseconds: currentNanoseconds,
                         elapsedNanoseconds: elapsedNanoseconds)
    }
}

/// A descriptive alias for callers that prefer the term used in the design
/// contract. Both names point at the same pure calculator.
public typealias CPUPercentDeltaCalculator = CPUPercentCalculator

public final class ProcessSampler {
    private struct CPUBaseline {
        let cpuTimeNanoseconds: UInt64
        let monotonicNanoseconds: UInt64
    }

    private struct CachedMetadata {
        let metadataName: String?
        let executablePath: String?
        let commandLine: String?
        let lastRefreshNanoseconds: UInt64
        let observedName: String
        let observedPath: String
        let flags: UInt32
    }

    private let metadataRefreshIntervalNanoseconds: UInt64 = 10_000_000_000

    private var cpuBaselines: [ProcessIdentity: CPUBaseline] = [:]
    private var metadata: [ProcessIdentity: CachedMetadata] = [:]
    private var gpuIntervals = GPUIntervalCalculator()
    private let hostMetricsSampler = HostMetricsSampler()

    public init() {}

    /// Discard CPU and GPU interval history. The next sample deliberately
    /// reports nil percentages until a second successful read establishes a baseline.
    public func resetCPUBaselines() {
        cpuBaselines.removeAll(keepingCapacity: true)
        gpuIntervals.reset()
        hostMetricsSampler.resetCPUBaseline()
    }

    public func sample() -> ProcessSnapshot {
        let collectionStart = cp_monotonic_time_nanoseconds()
        let listings = listProcesses()
        var records: [ProcessRecord] = []
        records.reserveCapacity(listings.count)
        var liveIdentities = Set<ProcessIdentity>()
        liveIdentities.reserveCapacity(listings.count)

        for listing in listings {
            let listingStart = startDateAndIdentity(for: listing)
            guard let listingStart else {
                continue
            }
            let identity = listingStart.identity
            liveIdentities.insert(identity)

            var metrics = CPProcessMetrics()
            let metricResult = cp_read_process_metrics(
                listing.pid,
                listing.start_seconds,
                listing.start_microseconds,
                &metrics
            )
            if metricResult == CP_PROCESS_IDENTITY_CHANGED ||
                metricResult == CP_PROCESS_DISAPPEARED {
                // An identity that disappeared or changed cannot safely be
                // represented by this listing. Do not retain its baseline.
                cpuBaselines.removeValue(forKey: identity)
                continue
            }
            if metricResult != CP_PROCESS_OK {
                // The BSD identity was still listed, but a probe may have
                // been denied. Keep the row with nil resource metrics rather
                // than making a complete process disappear.
                cpuBaselines.removeValue(forKey: identity)
            }

            // Capture the per-process interval endpoint immediately after the
            // metric read. Metadata sysctls can be relatively slow and must
            // not inflate the CPU denominator.
            let metricsTimestamp = cp_monotonic_time_nanoseconds()

            let listingName = cString(listing.name)
            let listingUser = cString(listing.user_name)
            let listingPath = cString(listing.executable_path)
            let listingStatus = cString(listing.status_name)
            let cached = metadata[identity]
            let metadataAge: UInt64 = {
                guard let cached else { return UInt64.max }
                guard metricsTimestamp >= cached.lastRefreshNanoseconds else { return 0 }
                return metricsTimestamp - cached.lastRefreshNanoseconds
            }()
            let shouldRefreshMetadata = cached == nil ||
                (!listingName.isEmpty && listingName != cached?.observedName) ||
                (!listingPath.isEmpty && listingPath != cached?.observedPath) ||
                metadataAge >= metadataRefreshIntervalNanoseconds ||
                listing.flags != cached?.flags

            var currentExecutablePath = listingPath.nilIfEmpty ?? cached?.executablePath
            var currentCommandLine = cached?.commandLine
            var currentMetadataName = cached?.metadataName

            if shouldRefreshMetadata {
                var probeMetadata = CPProcessMetadata()
                let metadataResult = cp_read_process_metadata(
                    listing.pid,
                    listing.start_seconds,
                    listing.start_microseconds,
                    1,
                    &probeMetadata
                )
                if metadataResult == CP_PROCESS_OK {
                    currentMetadataName = cString(probeMetadata.name).nilIfEmpty
                        ?? currentMetadataName
                    currentExecutablePath = cString(probeMetadata.executable_path).nilIfEmpty
                        ?? currentExecutablePath
                    currentCommandLine = cString(probeMetadata.command_line).nilIfEmpty
                    metadata[identity] = CachedMetadata(
                        metadataName: currentMetadataName,
                        executablePath: currentExecutablePath,
                        commandLine: currentCommandLine,
                        lastRefreshNanoseconds: metricsTimestamp,
                        observedName: listingName,
                        observedPath: listingPath,
                        flags: listing.flags
                    )
                } else if metadataResult == CP_PROCESS_IDENTITY_CHANGED ||
                            metadataResult == CP_PROCESS_DISAPPEARED {
                    // Keep the process out of this snapshot: the separate
                    // metadata read caught a PID-reuse/exit race.
                    cpuBaselines.removeValue(forKey: identity)
                    continue
                } else {
                    // Remember a failed attempt as well. This keeps a denied
                    // KERN_PROCARGS2 read cheap while retrying it periodically.
                    metadata[identity] = CachedMetadata(
                        metadataName: currentMetadataName,
                        executablePath: currentExecutablePath,
                        commandLine: currentCommandLine,
                        lastRefreshNanoseconds: metricsTimestamp,
                        observedName: listingName,
                        observedPath: listingPath,
                        flags: listing.flags
                    )
                }
            }

            let metricAvailable = metrics.available
            let hasCPU = (metricAvailable & UInt32(CP_PROCESS_METRIC_CPU)) != 0
            let cpuTime = metrics.user_time_nanoseconds.addingReportingOverflow(
                metrics.system_time_nanoseconds
            )
            var cpuPercent: Double?
            if hasCPU && !cpuTime.overflow {
                if let previous = cpuBaselines[identity] {
                    let elapsed = metricsTimestamp >= previous.monotonicNanoseconds
                        ? metricsTimestamp - previous.monotonicNanoseconds : 0
                    cpuPercent = CPUPercentCalculator.calculate(
                        previousNanoseconds: previous.cpuTimeNanoseconds,
                        currentNanoseconds: cpuTime.partialValue,
                        elapsedNanoseconds: elapsed
                    )
                }
                cpuBaselines[identity] = CPUBaseline(
                    cpuTimeNanoseconds: cpuTime.partialValue,
                    monotonicNanoseconds: metricsTimestamp
                )
            } else {
                // Do not bridge an unknown interval into a later percentage.
                cpuBaselines.removeValue(forKey: identity)
            }

            // These fields are intentionally from this sample's listing, not
            // from the low-frequency metadata cache: PPID can change after a
            // parent exits, status changes constantly, and credentials can
            // change after setuid.
            let metadataNameIsStale = cached != nil &&
                !listingName.isEmpty && listingName != cached?.observedName
            let name = metadataNameIsStale ? listingName : (currentMetadataName ?? listingName)
            let user = userString(uid: listing.uid, fallback: listingUser)
            let parentPID = listing.parent_pid
            let status = listingStatus.isEmpty ? "unknown" : listingStatus
            let record = ProcessRecord(
                identity: identity,
                parentPID: parentPID,
                name: name.isEmpty
                    ? (currentExecutablePath.flatMap(lastPathComponent) ?? "(unknown)")
                    : name,
                user: user,
                cpuPercent: cpuPercent,
                footprintBytes: (metricAvailable & UInt32(CP_PROCESS_METRIC_FOOTPRINT)) != 0
                    ? metrics.footprint_bytes : nil,
                residentBytes: (metricAvailable & UInt32(CP_PROCESS_METRIC_RESIDENT)) != 0
                    ? metrics.resident_bytes : nil,
                threadCount: (metricAvailable & UInt32(CP_PROCESS_METRIC_THREADS)) != 0
                    ? Int(metrics.thread_count) : nil,
                startDate: listingStart.date,
                executablePath: currentExecutablePath,
                commandLine: currentCommandLine,
                status: status
            )
            records.append(record)
        }

        // Both caches are deliberately bounded to identities observed in this
        // live listing. This also clears entries for exited processes.
        metadata = metadata.filter { liveIdentities.contains($0.key) }
        cpuBaselines = cpuBaselines.filter { liveIdentities.contains($0.key) }

        let gpuCollectionStart = cp_monotonic_time_nanoseconds()
        let gpuSample = GPURegistryCollector.collect()
        let gpuCollectionEnd = cp_monotonic_time_nanoseconds()
        let gpuCollectionNanoseconds = gpuCollectionEnd >= gpuCollectionStart
            ? gpuCollectionEnd - gpuCollectionStart : 0
        let identitiesByPID = Dictionary(
            uniqueKeysWithValues: records.map { ($0.pid, $0.identity) }
        )
        let gpuMetrics = gpuIntervals.consume(
            sample: gpuSample,
            identitiesByPID: identitiesByPID,
            monotonicNanoseconds: gpuCollectionEnd
        )
        records = records.map { record in
            let gpu = gpuMetrics[record.identity]
            return ProcessRecord(
                identity: record.identity,
                parentPID: record.parentPID,
                name: record.name,
                user: record.user,
                cpuPercent: record.cpuPercent,
                footprintBytes: record.footprintBytes,
                residentBytes: record.residentBytes,
                threadCount: record.threadCount,
                startDate: record.startDate,
                executablePath: record.executablePath,
                commandLine: record.commandLine,
                status: record.status,
                gpuPercent: gpu?.percent,
                gpuTimeNanoseconds: gpu?.accumulatedNanoseconds
            )
        }

        records.sort {
            if $0.pid == $1.pid {
                return $0.identity.startMicroseconds < $1.identity.startMicroseconds
            }
            return $0.pid < $1.pid
        }

        let collectionEnd = cp_monotonic_time_nanoseconds()
        let elapsedNanoseconds = collectionEnd >= collectionStart
            ? collectionEnd - collectionStart : 0
        return ProcessSnapshot(
            processes: records,
            timestamp: Date(),
            collectionMilliseconds: Double(elapsedNanoseconds) / 1_000_000.0,
            gpuDevices: gpuSample?.devices ?? [],
            gpuMonitoringAvailable: gpuSample?.available == true,
            gpuCollectionMilliseconds: Double(gpuCollectionNanoseconds) / 1_000_000.0,
            hostMetrics: hostMetricsSampler.sample()
        )
    }

    private func listProcesses() -> [CPProcessListing] {
        let required = cp_list_processes(nil, 0)
        guard required > 0 else { return [] }
        var capacity = Int(required)
        for _ in 0..<3 {
            var entries = [CPProcessListing](repeating: CPProcessListing(), count: capacity)
            let count = entries.withUnsafeMutableBufferPointer { buffer in
                cp_list_processes(buffer.baseAddress, Int32(capacity))
            }
            if count >= 0 && Int(count) <= capacity {
                return Array(entries.prefix(Int(count)))
            }
            if count > 0 {
                capacity = max(capacity * 2, Int(count))
            } else {
                return []
            }
        }
        return []
    }

    private struct StartInfo {
        let identity: ProcessIdentity
        let date: Date
    }

    private func startDateAndIdentity(for listing: CPProcessListing) -> StartInfo? {
        let seconds = listing.start_seconds
        let microseconds = listing.start_microseconds
        let (scaled, overflow) = seconds.multipliedReportingOverflow(by: 1_000_000)
        guard !overflow else { return nil }
        let (totalMicroseconds, additionOverflow) = scaled.addingReportingOverflow(microseconds)
        guard !additionOverflow, totalMicroseconds > 0 else { return nil }
        let date = Date(timeIntervalSince1970: Double(seconds) + Double(microseconds) / 1_000_000.0)
        return StartInfo(
            identity: ProcessIdentity(pid: listing.pid, startMicroseconds: totalMicroseconds),
            date: date
        )
    }
}

private func cString<T>(_ value: T) -> String {
    var value = value
    return withUnsafeBytes(of: &value) { rawBuffer in
        let bytes = rawBuffer.prefix(while: { byte in byte != 0 })
        return String(decoding: bytes, as: UTF8.self)
    }
}

private func userString(uid: UInt32, fallback: String) -> String {
    if !fallback.isEmpty { return fallback }
    return "uid \(uid)"
}

private func lastPathComponent(_ path: String) -> String? {
    guard let component = path.split(separator: "/").last else { return nil }
    let value = String(component)
    return value.isEmpty ? nil : value
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
