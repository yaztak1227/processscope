import Foundation

public struct ProcessHistoryPoint: Sendable, Equatable {
    public let timestamp: Date
    public let cpuPercent: Double?
    public let footprintBytes: UInt64?
    public let residentBytes: UInt64?

    public init(timestamp: Date,
                cpuPercent: Double? = nil,
                footprintBytes: UInt64? = nil,
                residentBytes: UInt64? = nil) {
        self.timestamp = timestamp
        self.cpuPercent = cpuPercent
        self.footprintBytes = footprintBytes
        self.residentBytes = residentBytes
    }
}

public struct ProcessObservationEvent: Sendable, Equatable {
    public let timestamp: Date
    public let identity: ProcessIdentity
    public let name: String
    public let message: String

    public init(timestamp: Date,
                identity: ProcessIdentity,
                name: String,
                message: String) {
        self.timestamp = timestamp
        self.identity = identity
        self.name = name
        self.message = message
    }
}

/// An in-memory, bounded history of selected process metrics and observation
/// changes.  It deliberately uses only snapshots supplied by the sampler; no
/// OS queries or persistence are performed here.
public final class ProcessHistoryStore {
    private static let maximumTrackedIdentities = 8
    private static let maximumPointsPerIdentity = 600
    private static let pointRetention: TimeInterval = 10 * 60
    private static let maximumEvents = 1_000
    private static let eventRetention: TimeInterval = 30 * 60

    private var trackedIdentities: [ProcessIdentity] = []
    private var pointBuffers: [ProcessIdentity: [ProcessHistoryPoint]] = [:]
    private var eventBuffer: [ProcessObservationEvent] = []
    private var previousRecords: [ProcessIdentity: ProcessRecord] = [:]
    private var hasObservationBaseline = false
    private var needsObservationBaselineAfterGap = false
    private var latestTimestamp: Date?

    public init() {}

    /// Replaces the tracked identities while preserving the UI-provided order.
    /// Duplicate identities are removed and only the first eight are kept.
    public func setTrackedIdentities(_ identities: [ProcessIdentity]) {
        var unique: [ProcessIdentity] = []
        unique.reserveCapacity(min(identities.count, Self.maximumTrackedIdentities))
        var seen: Set<ProcessIdentity> = []

        for identity in identities where unique.count < Self.maximumTrackedIdentities {
            guard seen.insert(identity).inserted else { continue }
            unique.append(identity)
        }

        trackedIdentities = unique
        pointBuffers = pointBuffers.filter { unique.contains($0.key) }
        for identity in unique where pointBuffers[identity] == nil {
            pointBuffers[identity] = []
        }
    }

    /// Ingests one snapshot.  Missing tracked identities receive a nil point,
    /// which creates a visible gap rather than joining two known observations.
    /// The first snapshot establishes an observation baseline without emitting
    /// a start event for every process.
    public func ingest(_ snapshot: ProcessSnapshot) {
        let date = snapshot.timestamp
        advanceClock(to: date)

        var currentRecords: [ProcessIdentity: ProcessRecord] = [:]
        currentRecords.reserveCapacity(snapshot.processes.count)
        for record in snapshot.processes where currentRecords[record.identity] == nil {
            currentRecords[record.identity] = record
        }

        for identity in trackedIdentities {
            let point: ProcessHistoryPoint
            if let record = currentRecords[identity] {
                point = ProcessHistoryPoint(
                    timestamp: date,
                    cpuPercent: record.cpuPercent,
                    footprintBytes: record.footprintBytes,
                    residentBytes: record.residentBytes
                )
            } else {
                point = ProcessHistoryPoint(
                    timestamp: date,
                    cpuPercent: nil,
                    footprintBytes: nil,
                    residentBytes: nil
                )
            }
            append(point, for: identity)
        }

        if !hasObservationBaseline || needsObservationBaselineAfterGap {
            previousRecords = currentRecords
            hasObservationBaseline = true
            needsObservationBaselineAfterGap = false
            trimEvents(referenceDate: date)
            return
        }

        let previousIdentities = Set(previousRecords.keys)
        let currentIdentities = Set(currentRecords.keys)
        var newEvents: [ProcessObservationEvent] = []
        newEvents.reserveCapacity(
            currentIdentities.subtracting(previousIdentities).count
            + previousIdentities.subtracting(currentIdentities).count
            + currentIdentities.intersection(previousIdentities).count
        )

        // Sort to make same-timestamp event order deterministic even though
        // dictionaries do not promise iteration order.
        for identity in currentIdentities.subtracting(previousIdentities).sorted(by: identitySort) {
            guard let record = currentRecords[identity] else { continue }
            newEvents.append(ProcessObservationEvent(
                timestamp: date,
                identity: identity,
                name: record.name,
                message: "新たに観測されました"
            ))
        }

        for identity in previousIdentities.subtracting(currentIdentities).sorted(by: identitySort) {
            guard let record = previousRecords[identity] else { continue }
            newEvents.append(ProcessObservationEvent(
                timestamp: date,
                identity: identity,
                name: record.name,
                message: "観測対象から消失しました（終了とは断定しません）"
            ))
        }

        for identity in currentIdentities.intersection(previousIdentities).sorted(by: identitySort) {
            guard let oldRecord = previousRecords[identity],
                  let newRecord = currentRecords[identity],
                  oldRecord.parentPID != newRecord.parentPID else {
                continue
            }
            newEvents.append(ProcessObservationEvent(
                timestamp: date,
                identity: identity,
                name: newRecord.name,
                message: "親PIDが \(oldRecord.parentPID) から \(newRecord.parentPID) に変更されました"
            ))
        }

        appendEvents(newEvents)
        previousRecords = currentRecords
        trimEvents(referenceDate: date)
    }

    /// Adds a nil point for every tracked identity and invalidates the
    /// observation comparison across the stopped interval.
    public func markGap(at date: Date) {
        advanceClock(to: date)
        for identity in trackedIdentities {
            append(ProcessHistoryPoint(
                timestamp: date,
                cpuPercent: nil,
                footprintBytes: nil,
                residentBytes: nil
            ), for: identity)
        }
        needsObservationBaselineAfterGap = true
        trimEvents(referenceDate: date)
    }

    public func points(for identity: ProcessIdentity) -> [ProcessHistoryPoint] {
        pointBuffers[identity] ?? []
    }

    /// Observation events ordered newest first.  The returned array is a copy;
    /// callers cannot mutate the store's bounded buffer.
    public var events: [ProcessObservationEvent] {
        eventBuffer
    }

    private func append(_ point: ProcessHistoryPoint, for identity: ProcessIdentity) {
        guard trackedIdentities.contains(identity) else { return }
        var points = pointBuffers[identity] ?? []

        if let last = points.last, last.timestamp <= point.timestamp {
            points.append(point)
        } else {
            let insertionIndex = points.partitioningIndex {
                $0.timestamp > point.timestamp
            }
            points.insert(point, at: insertionIndex)
        }

        if points.count > Self.maximumPointsPerIdentity {
            points.removeFirst(points.count - Self.maximumPointsPerIdentity)
        }
        if let reference = latestTimestamp {
            let cutoff = reference.addingTimeInterval(-Self.pointRetention)
            points.removeAll { $0.timestamp < cutoff }
        }
        pointBuffers[identity] = points
    }

    private func appendEvents(_ events: [ProcessObservationEvent]) {
        guard !events.isEmpty else { return }
        eventBuffer.append(contentsOf: events)
        eventBuffer.sort {
            if $0.timestamp != $1.timestamp {
                return $0.timestamp > $1.timestamp
            }
            return identitySort($0.identity, $1.identity)
        }
        if eventBuffer.count > Self.maximumEvents {
            eventBuffer.removeLast(eventBuffer.count - Self.maximumEvents)
        }
    }

    private func advanceClock(to date: Date) {
        if let latestTimestamp {
            if date > latestTimestamp {
                self.latestTimestamp = date
            }
        } else {
            latestTimestamp = date
        }
    }

    private func trimEvents(referenceDate: Date) {
        let reference = max(latestTimestamp ?? referenceDate, referenceDate)
        let cutoff = reference.addingTimeInterval(-Self.eventRetention)
        eventBuffer.removeAll { $0.timestamp < cutoff }
        if eventBuffer.count > Self.maximumEvents {
            eventBuffer.removeLast(eventBuffer.count - Self.maximumEvents)
        }

        let pointCutoff = reference.addingTimeInterval(-Self.pointRetention)
        for identity in trackedIdentities {
            pointBuffers[identity]?.removeAll { $0.timestamp < pointCutoff }
        }
    }

    private func identitySort(_ lhs: ProcessIdentity, _ rhs: ProcessIdentity) -> Bool {
        if lhs.pid != rhs.pid { return lhs.pid < rhs.pid }
        return lhs.startMicroseconds < rhs.startMicroseconds
    }
}

private extension Array {
    /// Returns the first index at which the predicate becomes true.
    func partitioningIndex(_ predicate: (Element) throws -> Bool) rethrows -> Int {
        var low = 0
        var high = count
        while low < high {
            let middle = low + (high - low) / 2
            if try predicate(self[middle]) {
                high = middle
            } else {
                low = middle + 1
            }
        }
        return low
    }
}
