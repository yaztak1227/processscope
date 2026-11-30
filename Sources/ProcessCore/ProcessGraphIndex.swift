import Foundation

/// A process tree index for one immutable snapshot.
///
/// The process API exposes a parent PID, while a stable process identity also
/// includes the start time.  A parent relationship is therefore only linked
/// when the parent PID resolves to exactly one identity in this snapshot.  If
/// a synthetic or inconsistent snapshot contains two identities for one PID,
/// leaving the edge unresolved is safer than connecting a child to the wrong
/// process after PID reuse.
public struct ProcessGraphIndex: Sendable {
    public let records: [ProcessIdentity: ProcessRecord]

    private let identitiesByPID: [Int32: [ProcessIdentity]]
    private let childrenByParent: [ProcessIdentity: [ProcessIdentity]]
    private let parentByChild: [ProcessIdentity: ProcessIdentity]
    public let subtreeAggregates: ProcessSubtreeAggregates

    public init(snapshot: ProcessSnapshot) {
        var indexedRecords: [ProcessIdentity: ProcessRecord] = [:]
        var canonicalRecords: [ProcessRecord] = []
        indexedRecords.reserveCapacity(snapshot.processes.count)
        canonicalRecords.reserveCapacity(snapshot.processes.count)

        // A malformed snapshot can contain the same identity more than once.
        // Keep the first row so all secondary indexes observe one canonical
        // record and no aggregate counts are inflated by duplicate input.
        for record in snapshot.processes {
            guard indexedRecords[record.identity] == nil else { continue }
            indexedRecords[record.identity] = record
            canonicalRecords.append(record)
        }
        records = indexedRecords

        var byPID: [Int32: [ProcessIdentity]] = [:]
        byPID.reserveCapacity(indexedRecords.count)
        for record in canonicalRecords {
            byPID[record.pid, default: []].append(record.identity)
        }
        identitiesByPID = byPID

        var childIdentities: [ProcessIdentity: [ProcessIdentity]] = [:]
        var parentIdentitiesByChild: [ProcessIdentity: ProcessIdentity] = [:]
        childIdentities.reserveCapacity(indexedRecords.count)
        for record in canonicalRecords {
            guard let parentIdentities = byPID[record.parentPID],
                  parentIdentities.count == 1,
                  parentIdentities[0] != record.identity else {
                // Self-parent, missing-parent, and ambiguous-parent edges are
                // intentionally not inferred.
                continue
            }
            let parentIdentity = parentIdentities[0]
            childIdentities[parentIdentity, default: []].append(record.identity)
            parentIdentitiesByChild[record.identity] = parentIdentity
        }
        childrenByParent = childIdentities
        parentByChild = parentIdentitiesByChild
        subtreeAggregates = Self.makeSubtreeAggregates(
            records: indexedRecords,
            childrenByParent: childIdentities,
            parentByChild: parentIdentitiesByChild,
            excluding: []
        )
    }

    public func record(for identity: ProcessIdentity) -> ProcessRecord? {
        records[identity]
    }

    /// Returns a record only when the PID maps to one unambiguous identity.
    /// Callers that need to handle PID reuse should use `record(for:)`.
    public func record(pid: Int32) -> ProcessRecord? {
        guard let identities = identitiesByPID[pid], identities.count == 1,
              let identity = identities.first else {
            return nil
        }
        return records[identity]
    }

    public func children(of identity: ProcessIdentity) -> [ProcessRecord] {
        guard let childIdentities = childrenByParent[identity] else { return [] }
        return childIdentities.compactMap { records[$0] }
    }

    /// Immediate parent first, then the next parent toward the root.
    /// Missing or ambiguous parents terminate the chain.  Cycles are detected
    /// by identity, so a corrupt snapshot cannot loop indefinitely.
    public func ancestors(of identity: ProcessIdentity,
                          maxDepth: Int = 32) -> [ProcessRecord] {
        guard maxDepth > 0, records[identity] != nil else { return [] }

        var result: [ProcessRecord] = []
        result.reserveCapacity(min(maxDepth, 8))
        var visited: Set<ProcessIdentity> = [identity]
        var current = identity

        while result.count < maxDepth,
              let record = records[current],
              let parentIdentities = identitiesByPID[record.parentPID],
              parentIdentities.count == 1,
              let parentIdentity = parentIdentities.first,
              !visited.contains(parentIdentity),
              let parent = records[parentIdentity] {
            visited.insert(parentIdentity)
            result.append(parent)
            current = parentIdentity
        }
        return result
    }

    /// Returns descendants in stable depth-first snapshot order.  The target
    /// identity itself is not included, and identity-based de-duplication also
    /// protects callers from malformed cyclic input.
    public func descendants(of identity: ProcessIdentity) -> [ProcessRecord] {
        guard records[identity] != nil else { return [] }

        var result: [ProcessRecord] = []
        result.reserveCapacity(childrenByParent[identity]?.count ?? 0)
        var visited: Set<ProcessIdentity> = [identity]
        var stack = Array((childrenByParent[identity] ?? []).reversed())

        while let next = stack.popLast() {
            guard visited.insert(next).inserted else { continue }
            guard let record = records[next] else { continue }
            result.append(record)

            if let children = childrenByParent[next] {
                for child in children.reversed() {
                    if !visited.contains(child) {
                        stack.append(child)
                    }
                }
            }
        }
        return result
    }

    public func aggregate(of identity: ProcessIdentity) -> ProcessAggregate {
        subtreeAggregates[identity]
    }

    /// Builds all subtree totals in O(processes + resolved parent edges).
    /// Excluded identities contribute no member or metric value, but their
    /// descendants still flow through them to an included ancestor.
    public func makeSubtreeAggregates(excluding excluded: Set<ProcessIdentity>) -> ProcessSubtreeAggregates {
        guard !excluded.isEmpty else { return subtreeAggregates }
        return Self.makeSubtreeAggregates(
            records: records,
            childrenByParent: childrenByParent,
            parentByChild: parentByChild,
            excluding: excluded
        )
    }

    private static func makeSubtreeAggregates(
        records: [ProcessIdentity: ProcessRecord],
        childrenByParent: [ProcessIdentity: [ProcessIdentity]],
        parentByChild: [ProcessIdentity: ProcessIdentity],
        excluding excluded: Set<ProcessIdentity>
    ) -> ProcessSubtreeAggregates {
        var pendingChildren: [ProcessIdentity: Int] = [:]
        var accumulators: [ProcessIdentity: AggregateAccumulator] = [:]
        pendingChildren.reserveCapacity(records.count)
        accumulators.reserveCapacity(records.count)
        for (identity, record) in records {
            pendingChildren[identity] = childrenByParent[identity]?.count ?? 0
            accumulators[identity] = excluded.contains(identity)
                ? AggregateAccumulator()
                : AggregateAccumulator(record: record)
        }

        var queue = pendingChildren.compactMap { $0.value == 0 ? $0.key : nil }
        var cursor = 0
        var totals: [ProcessIdentity: ProcessAggregate] = [:]
        totals.reserveCapacity(records.count)
        var workUnits = records.count

        while cursor < queue.count {
            let identity = queue[cursor]
            cursor += 1
            guard let accumulator = accumulators[identity] else { continue }
            totals[identity] = accumulator.aggregate
            if let parent = parentByChild[identity] {
                accumulators[parent]?.merge(accumulator)
                pendingChildren[parent, default: 0] -= 1
                workUnits += 1
                if pendingChildren[parent] == 0 { queue.append(parent) }
            }
        }

        // The only unresolved components in this one-parent graph are
        // malformed cycles. Each cycle member reaches the same unique cycle
        // plus the already-folded trees attached to its members.
        var remaining = Set(records.keys.filter { totals[$0] == nil })
        while let seed = remaining.first {
            var component: [ProcessIdentity] = []
            var stack = [seed]
            remaining.remove(seed)
            while let identity = stack.popLast() {
                component.append(identity)
                if let parent = parentByChild[identity], remaining.remove(parent) != nil {
                    stack.append(parent)
                    workUnits += 1
                }
                for child in childrenByParent[identity] ?? [] where remaining.remove(child) != nil {
                    stack.append(child)
                    workUnits += 1
                }
            }
            var componentTotal = AggregateAccumulator()
            for identity in component {
                if let accumulator = accumulators[identity] { componentTotal.merge(accumulator) }
            }
            for identity in component { totals[identity] = componentTotal.aggregate }
        }

        return ProcessSubtreeAggregates(values: totals, workUnits: workUnits)
    }
}

public struct ProcessSubtreeAggregates: Sendable {
    private let values: [ProcessIdentity: ProcessAggregate]
    /// Deterministic count of visited records and resolved edges, exposed so
    /// performance tests can prove linear work without timing noise.
    public let workUnits: Int

    public var count: Int { values.count }
    public subscript(identity: ProcessIdentity) -> ProcessAggregate {
        values[identity] ?? ProcessAggregate()
    }

    fileprivate init(values: [ProcessIdentity: ProcessAggregate], workUnits: Int) {
        self.values = values
        self.workUnits = workUnits
    }
}

private struct AggregateAccumulator {
    var processCount = 0
    var cpuKnownCount = 0
    var gpuKnownCount = 0
    var footprintKnownCount = 0
    var residentKnownCount = 0
    var cpuPercent: Double = 0
    var gpuPercent: Double = 0
    var footprintBytes: UInt64 = 0
    var residentBytes: UInt64 = 0
    var footprintOverflow = false
    var residentOverflow = false

    init() {}

    init(record: ProcessRecord) {
        processCount = 1
        if let value = record.cpuPercent, value.isFinite {
            cpuKnownCount = 1
            cpuPercent = value
        }
        if let value = record.gpuPercent, value.isFinite {
            gpuKnownCount = 1
            gpuPercent = value
        }
        if let value = record.footprintBytes {
            footprintKnownCount = 1
            footprintBytes = value
        }
        if let value = record.residentBytes {
            residentKnownCount = 1
            residentBytes = value
        }
    }

    mutating func merge(_ other: AggregateAccumulator) {
        processCount += other.processCount
        cpuKnownCount += other.cpuKnownCount
        gpuKnownCount += other.gpuKnownCount
        footprintKnownCount += other.footprintKnownCount
        residentKnownCount += other.residentKnownCount
        cpuPercent += other.cpuPercent
        gpuPercent += other.gpuPercent
        if !cpuPercent.isFinite { cpuPercent = .nan }
        if !gpuPercent.isFinite { gpuPercent = .nan }
        let footprint = footprintBytes.addingReportingOverflow(other.footprintBytes)
        footprintBytes = footprint.partialValue
        footprintOverflow = footprintOverflow || other.footprintOverflow || footprint.overflow
        let resident = residentBytes.addingReportingOverflow(other.residentBytes)
        residentBytes = resident.partialValue
        residentOverflow = residentOverflow || other.residentOverflow || resident.overflow
    }

    var aggregate: ProcessAggregate {
        ProcessAggregate(
            processCount: processCount,
            cpuKnownCount: cpuKnownCount,
            gpuKnownCount: gpuKnownCount,
            footprintKnownCount: footprintKnownCount,
            residentKnownCount: residentKnownCount,
            cpuPercent: cpuKnownCount == 0 || !cpuPercent.isFinite ? nil : cpuPercent,
            gpuPercent: gpuKnownCount == 0 || !gpuPercent.isFinite ? nil : gpuPercent,
            footprintBytes: footprintKnownCount == 0 || footprintOverflow ? nil : footprintBytes,
            residentBytes: residentKnownCount == 0 || residentOverflow ? nil : residentBytes
        )
    }
}

public struct ProcessAggregate: Sendable, Equatable {
    public let processCount: Int
    public let cpuKnownCount: Int
    public let gpuKnownCount: Int
    public let footprintKnownCount: Int
    public let residentKnownCount: Int
    public let cpuPercent: Double?
    public let gpuPercent: Double?
    public let footprintBytes: UInt64?
    public let residentBytes: UInt64?

    public init(processCount: Int = 0,
                cpuKnownCount: Int = 0,
                gpuKnownCount: Int = 0,
                footprintKnownCount: Int = 0,
                residentKnownCount: Int = 0,
                cpuPercent: Double? = nil,
                gpuPercent: Double? = nil,
                footprintBytes: UInt64? = nil,
                residentBytes: UInt64? = nil) {
        self.processCount = processCount
        self.cpuKnownCount = cpuKnownCount
        self.gpuKnownCount = gpuKnownCount
        self.footprintKnownCount = footprintKnownCount
        self.residentKnownCount = residentKnownCount
        self.cpuPercent = cpuPercent
        self.gpuPercent = gpuPercent
        self.footprintBytes = footprintBytes
        self.residentBytes = residentBytes
    }
}
