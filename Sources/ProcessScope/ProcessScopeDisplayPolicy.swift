import Foundation
import ProcessCore

enum ProcessScopeParentDisplayKind: Equatable {
    case process
    case systemBoundary
    case unavailable
}

/// A display-only parent description.  The graph and the row still retain
/// the real parent record/PID; this value prevents a hidden system parent
/// from leaking into user-facing labels.
struct ProcessScopeParentDisplay: Equatable {
    let kind: ProcessScopeParentDisplayKind
    let name: String?
    let pid: Int32

    static func process(_ record: ProcessRecord) -> ProcessScopeParentDisplay {
        ProcessScopeParentDisplay(kind: .process, name: record.name, pid: record.pid)
    }

    static func systemBoundary(pid: Int32) -> ProcessScopeParentDisplay {
        ProcessScopeParentDisplay(kind: .systemBoundary, name: nil, pid: pid)
    }

    static func unavailable(pid: Int32) -> ProcessScopeParentDisplay {
        ProcessScopeParentDisplay(kind: .unavailable, name: nil, pid: pid)
    }

    var text: String {
        switch kind {
        case .process:
            return "\(name ?? UIFormat.missing) (PID \(UIFormat.pid(pid)))"
        case .systemBoundary:
            return "システム直下"
        case .unavailable:
            return "\(UIFormat.missing) (PID \(UIFormat.pid(pid)))"
        }
    }

    /// Searchable display text intentionally excludes the hidden parent's
    /// raw name.  A non-hidden process's own argv/path remains searchable and
    /// is never rewritten.
    var searchText: String {
        switch kind {
        case .process:
            return name ?? ""
        case .systemBoundary:
            return "システム直下"
        case .unavailable:
            return ""
        }
    }
}

struct ProcessScopeAncestorDisplay {
    let records: [ProcessRecord]
    let crossedSystemBoundary: Bool
}

enum ProcessScopeDisplayPolicy {
    static let canonicalLaunchdExecutablePath = "/sbin/launchd"

    /// Hides only a genuine system launchd.  Name matching alone is never a
    /// hiding criterion: if executable path and the PID/name evidence are
    /// unavailable, the record remains displayable.
    static func isGenuineSystemLaunchd(_ record: ProcessRecord) -> Bool {
        if record.pid == 1 && record.name == "launchd" {
            return true
        }
        guard let executablePath = record.executablePath,
              executablePath.count >= canonicalLaunchdExecutablePath.count,
              executablePath.first == "/",
              executablePath.hasPrefix("/sbin/") else {
            return false
        }
        if executablePath == canonicalLaunchdExecutablePath {
            return true
        }
        // Only path candidates that can normalize to the canonical path need
        // Foundation's URL normalization. Ordinary process paths return
        // before creating a URL object on every row/parent/child check.
        guard executablePath.contains("/./")
                || executablePath.contains("/../")
                || executablePath.contains("//") else {
            return false
        }
        return standardizedPath(executablePath) == canonicalLaunchdExecutablePath
    }

    static func standardizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    static func isDisplayable(_ identity: ProcessIdentity,
                              in graph: ProcessGraphIndex?) -> Bool {
        guard let graph, let record = graph.record(for: identity) else { return false }
        return !isGenuineSystemLaunchd(record)
    }

    static func visibleParent(of record: ProcessRecord,
                              in graph: ProcessGraphIndex) -> ProcessRecord? {
        guard let parent = graph.record(pid: record.parentPID),
              !isGenuineSystemLaunchd(parent) else {
            return nil
        }
        return parent
    }

    static func parentDisplay(of record: ProcessRecord,
                              in graph: ProcessGraphIndex) -> ProcessScopeParentDisplay {
        guard let parent = graph.record(pid: record.parentPID) else {
            return .unavailable(pid: record.parentPID)
        }
        if isGenuineSystemLaunchd(parent) {
            return .systemBoundary(pid: record.parentPID)
        }
        return .process(parent)
    }

    static func visibleChildren(of identity: ProcessIdentity,
                                in graph: ProcessGraphIndex) -> [ProcessRecord] {
        graph.children(of: identity).filter { !isGenuineSystemLaunchd($0) }
    }

    /// Converts the raw immediate-first ancestor list into a display list.
    /// A hidden ancestor is represented by one short, non-actionable boundary
    /// label; no hidden identity is returned to the caller.
    static func ancestorDisplay(of identity: ProcessIdentity,
                                in graph: ProcessGraphIndex) -> ProcessScopeAncestorDisplay {
        let rawAncestors = graph.ancestors(of: identity).reversed()
        var records: [ProcessRecord] = []
        var crossedSystemBoundary = false
        records.reserveCapacity(rawAncestors.count)
        for record in rawAncestors {
            if isGenuineSystemLaunchd(record) {
                crossedSystemBoundary = true
            } else {
                records.append(record)
            }
        }
        return ProcessScopeAncestorDisplay(
            records: records,
            crossedSystemBoundary: crossedSystemBoundary
        )
    }

    static func shouldDisplayHistoryEvent(
        _ event: ProcessObservationEvent,
        graph: ProcessGraphIndex?,
        knownHiddenIdentities: Set<ProcessIdentity>
    ) -> Bool {
        if knownHiddenIdentities.contains(event.identity) { return false }
        if let record = graph?.record(for: event.identity) {
            return !isGenuineSystemLaunchd(record)
        }
        // A disappeared PID1 launchd is still unambiguous from the event's
        // stable identity and exact observed name.  Other name-only events
        // remain visible because executable-path evidence is unavailable.
        return !(event.identity.pid == 1 && event.name == "launchd")
    }
}
