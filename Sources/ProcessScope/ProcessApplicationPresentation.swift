import Foundation
import ProcessCore

/// UI-only index that collapses nested NSRunningApplication roots to the
/// highest application root without changing the raw process graph.
///
/// Parent links are resolved lazily from the immutable graph's PID index.  The
/// memoized walk visits only app candidates and the ancestors needed to resolve
/// them. For a malformed cycle with multiple app candidates, one stable
/// PID+start representative owns the presentation row and all other cycle
/// members (and tails entering the cycle) point to that owner, avoiding
/// duplicate totals without changing raw links.
struct ProcessApplicationPresentationIndex {
    enum Resolution: Equatable {
        case none
        case root(ProcessIdentity)
    }

    let topLevelRootIdentities: Set<ProcessIdentity>
    /// The UI owner for each candidate app identity.  This is presentation
    /// metadata only; raw graph parent links and Chain navigation remain in
    /// ProcessCore unchanged.
    let ownerByIdentity: [ProcessIdentity: ProcessIdentity]
    let workUnits: Int

    init(graph: ProcessGraphIndex, applicationIdentities: Set<ProcessIdentity>) {
        let records = graph.records
        let appIdentities = Set(applicationIdentities.filter { records[$0] != nil })
        guard !records.isEmpty, !appIdentities.isEmpty else {
            topLevelRootIdentities = []
            ownerByIdentity = [:]
            workUnits = 0
            return
        }

        var resolutions: [ProcessIdentity: Resolution] = [:]
        resolutions.reserveCapacity(appIdentities.count)
        var visitedWork = 0

        for identity in appIdentities where resolutions[identity] == nil {
            var path: [ProcessIdentity] = []
            var localIndex: [ProcessIdentity: Int] = [:]
            localIndex.reserveCapacity(8)
            var current = identity
            var cycleStart: Int?
            var inherited: Resolution = .none

            while resolutions[current] == nil {
                if let existingIndex = localIndex[current] {
                    cycleStart = existingIndex
                    break
                }
                localIndex[current] = path.count
                path.append(current)
                visitedWork += 1
                guard let record = records[current],
                      let parent = graph.record(pid: record.parentPID)?.identity,
                      parent != current else { break }
                current = parent
            }

            let prefixEnd: Int
            if let cycleStart {
                let cycle = path[cycleStart...]
                let cycleOwner = cycle
                    .filter { appIdentities.contains($0) }
                    .min(by: Self.stableIdentityPrecedes)
                for member in cycle {
                    resolutions[member] = cycleOwner.map(Resolution.root)
                        ?? ProcessApplicationPresentationIndex.Resolution.none
                }
                inherited = resolutions[current] ?? .none
                prefixEnd = cycleStart
            } else {
                inherited = resolutions[current] ?? .none
                prefixEnd = path.count
            }

            for member in path[..<prefixEnd].reversed() {
                if appIdentities.contains(member) {
                    switch inherited {
                    case let .root(ancestor):
                        inherited = .root(ancestor)
                    case .none:
                        inherited = .root(member)
                    }
                }
                resolutions[member] = inherited
            }
        }

        topLevelRootIdentities = Set(appIdentities.filter {
            if case let .root(root) = resolutions[$0] { return root == $0 }
            return false
        })
        ownerByIdentity = appIdentities.reduce(into: [:]) { owners, identity in
            if case let .root(owner) = resolutions[identity] {
                owners[identity] = owner
            }
        }
        workUnits = visitedWork
    }

    func contains(_ identity: ProcessIdentity) -> Bool {
        topLevelRootIdentities.contains(identity)
    }

    func owner(of identity: ProcessIdentity) -> ProcessIdentity? {
        ownerByIdentity[identity]
    }

    private static func stableIdentityPrecedes(_ lhs: ProcessIdentity, _ rhs: ProcessIdentity) -> Bool {
        if lhs.pid != rhs.pid { return lhs.pid < rhs.pid }
        return lhs.startMicroseconds < rhs.startMicroseconds
    }
}
