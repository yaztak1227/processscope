import AppKit
import Foundation
import ProcessCore

/// The portion of an NSRunningApplication that is safe to carry into the
/// snapshot identity matching step.  A PID by itself is not enough because it
/// can be reused after an application exits.
struct ProcessApplicationCandidate: Equatable {
    let pid: Int32
    let launchDate: Date?
    let bundleURL: URL?
    let executableURL: URL?
    let isTerminated: Bool

    init(pid: Int32,
         launchDate: Date?,
         bundleURL: URL?,
         executableURL: URL? = nil,
         isTerminated: Bool = false) {
        self.pid = pid
        self.launchDate = launchDate
        self.bundleURL = bundleURL
        self.executableURL = executableURL
        self.isTerminated = isTerminated
    }
}

/// Resolves regular NSRunningApplication entries to the exact process identity
/// in a snapshot.  It intentionally does not use a process name or an
/// executable ancestor path as a fallback: helpers frequently share both.
enum ProcessApplicationIdentityResolver {
    /// NSRunningApplication and proc start times are sourced independently.
    /// The measured candidates precede the raw snapshot start by a few to a
    /// hundred milliseconds, so this is intentionally an asymmetric policy:
    /// only record.startDate - candidate.launchDate in [0, 250ms] is valid.
    /// This is a UI matching policy, not an OS timestamp guarantee.
    static let startDateTolerance: TimeInterval = 0.25

    static func bundleURLs(
        candidates: [ProcessApplicationCandidate],
        records: [ProcessRecord],
        tolerance: TimeInterval = startDateTolerance
    ) -> [ProcessIdentity: URL] {
        var resolved: [ProcessIdentity: URL] = [:]
        for match in resolvedMatches(candidates: candidates, records: records, tolerance: tolerance) {
            guard let bundleURL = match.candidate.bundleURL else { continue }
            resolved[match.record.identity] = bundleURL.standardizedFileURL
        }
        return resolved
    }

    static func matchedIdentities(
        candidates: [ProcessApplicationCandidate],
        records: [ProcessRecord],
        tolerance: TimeInterval = startDateTolerance
    ) -> Set<ProcessIdentity> {
        Set(resolvedMatches(candidates: candidates, records: records, tolerance: tolerance).map { $0.record.identity })
    }

    private struct Match {
        let record: ProcessRecord
        let candidate: ProcessApplicationCandidate
    }

    private static func resolvedMatches(
        candidates: [ProcessApplicationCandidate],
        records: [ProcessRecord],
        tolerance: TimeInterval
    ) -> [Match] {
        let recordsByPID = Dictionary(grouping: records, by: \.pid)
        let liveCandidates = candidates.filter { !$0.isTerminated }
        let candidateCountByPID = liveCandidates.reduce(into: [Int32: Int]()) { counts, candidate in
            counts[candidate.pid, default: 0] += 1
        }
        var matchesByIdentity: [ProcessIdentity: Match] = [:]
        var ambiguous = Set<ProcessIdentity>()

        for candidate in liveCandidates {
            guard candidateCountByPID[candidate.pid] == 1,
                  let bundleURL = candidate.bundleURL,
                  bundleURL.isFileURL,
                  !bundleURL.path.isEmpty,
                  let recordsForPID = recordsByPID[candidate.pid],
                  recordsForPID.count == 1 else {
                continue
            }

            let matches: [ProcessRecord]
            if let launchDate = candidate.launchDate {
                // A non-nil launch date is the normal running-app identity
                // gate.  macOS may report a code-sign clone executable for a
                // process whose NSRunningApplication bundle is still the
                // canonical app, so executable equality is intentionally not
                // part of this branch.
                matches = recordsForPID.filter { record in
                    let delta = record.startDate.timeIntervalSince(launchDate)
                    return delta >= 0 && delta <= tolerance
                }
            } else {
                // Finder can expose no launchDate.  The only permitted
                // fallback is an exact executable path match for this same
                // regular, non-terminated NSRunningApplication candidate.
                guard let executableURL = candidate.executableURL,
                      let candidatePath = canonicalExecutablePath(executableURL) else {
                    continue
                }
                matches = recordsForPID.filter { record in
                    guard let recordPath = canonicalExecutablePath(record.executablePath) else { return false }
                    return recordPath == candidatePath
                }
            }

            guard matches.count == 1, let record = matches.first else { continue }
            if matchesByIdentity[record.identity] != nil {
                ambiguous.insert(record.identity)
            } else if !ambiguous.contains(record.identity) {
                matchesByIdentity[record.identity] = Match(record: record, candidate: candidate)
            }
        }

        for identity in ambiguous {
            matchesByIdentity.removeValue(forKey: identity)
        }
        return Array(matchesByIdentity.values)
    }

    private static func canonicalExecutablePath(_ url: URL) -> String? {
        guard url.isFileURL, !url.path.isEmpty else { return nil }
        return url.standardizedFileURL.path
    }

    private static func canonicalExecutablePath(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path).standardizedFileURL.path
    }
}

/// Shared, bounded cache for native application icons.  A missing result is a
/// real cache entry so repeated cells do not repeatedly ask Launch Services for
/// an unavailable bundle.  The provider never substitutes an SF Symbol.
final class ProcessApplicationIconProvider {
    typealias IconLoader = (URL) -> NSImage?
    typealias IconRasterizer = (NSImage, NSSize) -> NSImage?

    private static let rasterizationPointSize = NSSize(width: 16, height: 16)

    private enum CacheEntry {
        case image(NSImage)
        case missing
    }

    private let maximumEntries: Int
    private let loader: IconLoader
    private let rasterizer: IconRasterizer
    private var entries: [URL: CacheEntry] = [:]
    private var accessOrder: [URL] = []

    init(maximumEntries: Int = 64,
         loader: @escaping IconLoader = ProcessApplicationIconProvider.loadSystemIcon,
         rasterizer: @escaping IconRasterizer = ProcessApplicationIconProvider.rasterize) {
        self.maximumEntries = max(1, maximumEntries)
        self.loader = loader
        self.rasterizer = rasterizer
    }

    func icon(for bundleURL: URL) -> NSImage? {
        let key = bundleURL.standardizedFileURL
        if let entry = entries[key] {
            touch(key)
            return image(for: entry)
        }

        guard let loaded = loader(key),
              let rasterized = rasterizer(loaded, Self.rasterizationPointSize) else {
            insert(.missing, for: key)
            return nil
        }
        insert(.image(rasterized), for: key)
        return rasterized
    }

    private func image(for entry: CacheEntry) -> NSImage? {
        switch entry {
        case let .image(image): return image
        case .missing: return nil
        }
    }

    private func insert(_ entry: CacheEntry, for key: URL) {
        if entries[key] == nil, entries.count >= maximumEntries,
           let evicted = accessOrder.first {
            entries.removeValue(forKey: evicted)
            accessOrder.removeFirst()
        }
        entries[key] = entry
        touch(key)
    }

    private func touch(_ key: URL) {
        accessOrder.removeAll { $0 == key }
        accessOrder.append(key)
    }

    private static func loadSystemIcon(for bundleURL: URL) -> NSImage? {
        guard bundleURL.isFileURL,
              FileManager.default.fileExists(atPath: bundleURL.path) else {
            return nil
        }
        let image = NSWorkspace.shared.icon(forFile: bundleURL.path)
        return image.isValid ? image : nil
    }

    /// Materialize the native icon once at 2x for the 16pt cell.  The cache
    /// stores this bitmap-backed image, so a cache hit does not ask AppKit or
    /// IconServices to resolve or rasterize the bundle again.
    private static func rasterize(_ image: NSImage, pointSize: NSSize) -> NSImage? {
        guard pointSize.width > 0, pointSize.height > 0,
              image.size.width > 0, image.size.height > 0 else {
            return nil
        }

        let pixelWidth = max(1, Int((pointSize.width * 2).rounded(.up)))
        let pixelHeight = max(1, Int((pointSize.height * 2).rounded(.up)))
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bitmapFormat: [],
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }

        bitmap.size = pointSize
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            return nil
        }
        let canvas = NSRect(origin: .zero, size: pointSize)
        let sourceSize = image.size
        let scale = min(pointSize.width / sourceSize.width, pointSize.height / sourceSize.height)
        let drawSize = NSSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
        let drawRect = NSRect(
            x: canvas.midX - drawSize.width / 2,
            y: canvas.midY - drawSize.height / 2,
            width: drawSize.width,
            height: drawSize.height
        )

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        NSColor.clear.setFill()
        canvas.fill()
        image.draw(
            in: drawRect,
            from: NSRect(origin: .zero, size: sourceSize),
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: nil
        )
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        let result = NSImage(size: pointSize)
        result.addRepresentation(bitmap)
        result.isTemplate = false
        return result
    }

    var cachedEntryCountForTesting: Int { entries.count }
}
