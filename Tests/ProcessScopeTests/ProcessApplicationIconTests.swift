import AppKit
import XCTest
@testable import ProcessScope
import ProcessCore

final class ProcessApplicationIconTests: XCTestCase {
    private func record(_ pid: Int32,
                        startDate: Date,
                        name: String = "Example",
                        startMicroseconds: UInt64? = nil,
                        executablePath: String? = nil) -> ProcessRecord {
        ProcessRecord(
            identity: ProcessIdentity(
                pid: pid,
                startMicroseconds: startMicroseconds ?? UInt64(pid)
            ),
            parentPID: 1,
            name: name,
            user: "tester",
            cpuPercent: nil,
            footprintBytes: nil,
            residentBytes: nil,
            threadCount: 1,
            startDate: startDate,
            executablePath: executablePath,
            commandLine: nil,
            status: "running"
        )
    }

    private func snapshot(_ records: [ProcessRecord], timestamp: Date = Date()) -> ProcessSnapshot {
        ProcessSnapshot(processes: records, timestamp: timestamp, collectionMilliseconds: 1)
    }

    private func bitmapFixture(width: Int = 20, height: Int = 10) -> NSImage {
        let representation = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bitmapFormat: [],
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        let context = NSGraphicsContext(bitmapImageRep: representation)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor(calibratedRed: 0.1, green: 0.4, blue: 0.9, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)).fill()
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: NSSize(width: CGFloat(width), height: CGFloat(height)))
        image.addRepresentation(representation)
        return image
    }

    func testRootIconRequiresPIDAndStartIdentityAndDoesNotAttachToAHelper() {
        let start = Date(timeIntervalSince1970: 1_700_000_000.25)
        let root = record(
            100,
            startDate: start,
            name: "Example",
            executablePath: "/Applications/Example.app/Contents/MacOS/Example"
        )
        let helper = record(
            101,
            startDate: start,
            name: "Example",
            executablePath: "/Applications/Example.app/Contents/Helpers/ExampleHelper"
        )
        let bundleURL = URL(fileURLWithPath: "/Applications/Example.app")
        let candidate = ProcessApplicationCandidate(
            pid: root.pid,
            launchDate: start,
            bundleURL: bundleURL,
            executableURL: URL(fileURLWithPath: "/Applications/Example.app/Contents/MacOS/Example")
        )

        let resolved = ProcessApplicationIdentityResolver.bundleURLs(
            candidates: [candidate],
            records: [root, helper]
        )

        XCTAssertEqual(resolved[root.identity], bundleURL.standardizedFileURL)
        XCTAssertNil(resolved[helper.identity], "same name and app ancestor must not receive the root icon")
    }

    func testSnapshotPIDReuseAndTerminationClearTheResolvedRootIcon() {
        let start = Date(timeIntervalSince1970: 1_700_000_010)
        let replacementStart = start.addingTimeInterval(10)
        let executablePath = "/tmp/Example"
        let root = record(200, startDate: start, startMicroseconds: 200, executablePath: executablePath)
        let replacement = record(200, startDate: replacementStart, startMicroseconds: 201, executablePath: "/tmp/Replacement")
        let bundleURL = URL(fileURLWithPath: "/Applications/Example.app")
        let candidate = ProcessApplicationCandidate(
            pid: root.pid,
            launchDate: start,
            bundleURL: bundleURL,
            executableURL: URL(fileURLWithPath: executablePath)
        )
        let state = ProcessScopeUIState()
        state.setRunningApplicationCandidates([candidate])
        state.snapshot = snapshot([root])

        XCTAssertEqual(state.applicationBundleURL(for: root.identity), bundleURL.standardizedFileURL)
        let resolvedGeneration = state.applicationIconGeneration

        state.snapshot = snapshot([replacement], timestamp: replacementStart)
        XCTAssertNil(state.applicationBundleURL(for: replacement.identity), "a reused PID with a new start time must clear the old icon")
        XCTAssertGreaterThan(state.applicationIconGeneration, resolvedGeneration)

        state.setRunningApplicationCandidates([])
        XCTAssertNil(state.applicationBundleURL(for: replacement.identity))
        XCTAssertTrue(state.applicationPIDs.isEmpty)
    }

    func testNilLaunchDateUsesOnlyExactExecutableFallback() {
        let start = Date(timeIntervalSince1970: 1_700_000_020)
        let finder = record(
            636,
            startDate: start,
            name: "Finder",
            executablePath: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"
        )
        let sameNameHelper = record(
            637,
            startDate: start,
            name: "Finder",
            executablePath: "/System/Library/CoreServices/Finder.app/Contents/Helpers/FinderHelper"
        )
        let finderBundle = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        let finderExecutable = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder")

        let candidate = ProcessApplicationCandidate(
            pid: finder.pid,
            launchDate: nil,
            bundleURL: finderBundle,
            executableURL: finderExecutable
        )
        let resolved = ProcessApplicationIdentityResolver.bundleURLs(
            candidates: [candidate],
            records: [finder, sameNameHelper]
        )
        XCTAssertEqual(resolved[finder.identity], finderBundle.standardizedFileURL)
        XCTAssertNil(resolved[sameNameHelper.identity])

        let mismatched = ProcessApplicationCandidate(
            pid: finder.pid,
            launchDate: nil,
            bundleURL: finderBundle,
            executableURL: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Other")
        )
        XCTAssertTrue(ProcessApplicationIdentityResolver.bundleURLs(candidates: [mismatched], records: [finder]).isEmpty)

        let missingExecutable = ProcessApplicationCandidate(
            pid: finder.pid,
            launchDate: nil,
            bundleURL: finderBundle
        )
        XCTAssertTrue(ProcessApplicationIdentityResolver.bundleURLs(candidates: [missingExecutable], records: [finder]).isEmpty)

        let terminated = ProcessApplicationCandidate(
            pid: finder.pid,
            launchDate: nil,
            bundleURL: finderBundle,
            executableURL: finderExecutable,
            isTerminated: true
        )
        XCTAssertTrue(ProcessApplicationIdentityResolver.bundleURLs(candidates: [terminated], records: [finder]).isEmpty)

        let nonNilDateMismatch = ProcessApplicationCandidate(
            pid: finder.pid,
            launchDate: start.addingTimeInterval(10),
            bundleURL: finderBundle,
            executableURL: finderExecutable
        )
        XCTAssertTrue(ProcessApplicationIdentityResolver.bundleURLs(candidates: [nonNilDateMismatch], records: [finder]).isEmpty)
    }

    func testNonNilLaunchDateUsesAsymmetricMeasuredWindow() {
        let rawStart = Date(timeIntervalSince1970: 1_700_000_040)
        let executable = "/Applications/Example.app/Contents/MacOS/Example"
        let root = record(740, startDate: rawStart, executablePath: executable)
        let bundleURL = URL(fileURLWithPath: "/Applications/Example.app")

        func candidate(_ launchDate: Date?, executablePath: String? = executable, terminated: Bool = false) -> ProcessApplicationCandidate {
            ProcessApplicationCandidate(
                pid: root.pid,
                launchDate: launchDate,
                bundleURL: bundleURL,
                executableURL: executablePath.map(URL.init(fileURLWithPath:)),
                isTerminated: terminated
            )
        }

        XCTAssertEqual(
            ProcessApplicationIdentityResolver.bundleURLs(
                candidates: [candidate(rawStart.addingTimeInterval(-0.146129))],
                records: [root]
            )[root.identity],
            bundleURL.standardizedFileURL
        )
        XCTAssertEqual(
            ProcessApplicationIdentityResolver.bundleURLs(
                candidates: [candidate(rawStart)],
                records: [root]
            )[root.identity],
            bundleURL.standardizedFileURL
        )
        XCTAssertEqual(
            ProcessApplicationIdentityResolver.bundleURLs(
                candidates: [candidate(rawStart.addingTimeInterval(-0.25))],
                records: [root]
            )[root.identity],
            bundleURL.standardizedFileURL
        )

        for launchDate in [
            rawStart.addingTimeInterval(0.000001),
            rawStart.addingTimeInterval(0.49),
            rawStart.addingTimeInterval(-0.250001)
        ] {
            XCTAssertTrue(
                ProcessApplicationIdentityResolver.bundleURLs(
                    candidates: [candidate(launchDate)],
                    records: [root]
                ).isEmpty,
                "candidate launchDate must be before the raw start by at most 250ms"
            )
        }

        XCTAssertEqual(
            ProcessApplicationIdentityResolver.bundleURLs(
                candidates: [candidate(rawStart.addingTimeInterval(-0.01), executablePath: "/tmp/Other")],
                records: [root]
            )[root.identity],
            bundleURL.standardizedFileURL,
            "non-nil launchDate uses the unique PID and start window even when executable metadata differs"
        )
        XCTAssertEqual(
            ProcessApplicationIdentityResolver.bundleURLs(
                candidates: [candidate(rawStart.addingTimeInterval(-0.01), executablePath: nil)],
                records: [root]
            )[root.identity],
            bundleURL.standardizedFileURL,
            "non-nil launchDate does not require executable metadata"
        )
        XCTAssertTrue(
            ProcessApplicationIdentityResolver.bundleURLs(
                candidates: [candidate(rawStart.addingTimeInterval(-0.01), terminated: true)],
                records: [root]
            ).isEmpty
        )
        XCTAssertTrue(
            ProcessApplicationIdentityResolver.bundleURLs(
                candidates: [candidate(rawStart.addingTimeInterval(-0.01)), candidate(rawStart.addingTimeInterval(-0.01))],
                records: [root]
            ).isEmpty,
            "duplicate candidates for one PID are ambiguous"
        )
        let duplicateRecord = record(740, startDate: rawStart, startMicroseconds: 741, executablePath: executable)
        XCTAssertTrue(
            ProcessApplicationIdentityResolver.bundleURLs(
                candidates: [candidate(rawStart.addingTimeInterval(-0.01))],
                records: [root, duplicateRecord]
            ).isEmpty,
            "duplicate snapshot identities for one PID are ambiguous"
        )
    }

    func testChromeAliasUsesUniqueNonNilIdentityWithoutExecutableEquality() {
        let rawStart = Date(timeIntervalSince1970: 1_700_000_050)
        let chrome = record(
            850,
            startDate: rawStart,
            name: "Google Chrome",
            executablePath: "/tmp/chrome-code-sign-clone"
        )
        let chromeBundle = URL(fileURLWithPath: "/Applications/Google Chrome.app")
        let candidate = ProcessApplicationCandidate(
            pid: chrome.pid,
            launchDate: rawStart.addingTimeInterval(-0.010769),
            bundleURL: chromeBundle,
            executableURL: URL(fileURLWithPath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
        )

        XCTAssertEqual(
            ProcessApplicationIdentityResolver.bundleURLs(candidates: [candidate], records: [chrome])[chrome.identity],
            chromeBundle.standardizedFileURL
        )
    }

    func testNilLaunchDateAmbiguousExecutableAndPIDReuseDoNotLeaveAStaleIcon() {
        let start = Date(timeIntervalSince1970: 1_700_000_030)
        let first = record(700, startDate: start, startMicroseconds: 700, executablePath: "/tmp/Finder")
        let ambiguousReplacement = record(700, startDate: start.addingTimeInterval(1), startMicroseconds: 701, executablePath: "/tmp/Finder")
        let replacement = record(700, startDate: start.addingTimeInterval(1), startMicroseconds: 701, executablePath: "/tmp/Replacement")
        let bundleURL = URL(fileURLWithPath: "/Applications/Finder.app")
        let candidate = ProcessApplicationCandidate(
            pid: first.pid,
            launchDate: nil,
            bundleURL: bundleURL,
            executableURL: URL(fileURLWithPath: "/tmp/Finder")
        )
        let ambiguous = ProcessApplicationIdentityResolver.bundleURLs(candidates: [candidate], records: [first, ambiguousReplacement])
        XCTAssertTrue(ambiguous.isEmpty)

        let state = ProcessScopeUIState()
        state.setRunningApplicationCandidates([candidate])
        state.snapshot = snapshot([first])
        XCTAssertEqual(state.applicationBundleURL(for: first.identity), bundleURL.standardizedFileURL)
        state.snapshot = snapshot([replacement])
        XCTAssertNil(state.applicationBundleURL(for: replacement.identity))
        state.setRunningApplicationCandidates([])
        XCTAssertNil(state.applicationBundleURL(for: replacement.identity))
    }

    func testIconProviderCachesSuccessNegativeAndEvictsAtTheConfiguredLimit() {
        let firstURL = URL(fileURLWithPath: "/Applications/First.app")
        let missingURL = URL(fileURLWithPath: "/Applications/Missing.app")
        let thirdURL = URL(fileURLWithPath: "/Applications/Third.app")
        let firstImage = NSImage(size: NSSize(width: 16, height: 16))
        let thirdImage = NSImage(size: NSSize(width: 16, height: 16))
        var loadCounts: [URL: Int] = [:]
        var rasterizeCount = 0
        let provider = ProcessApplicationIconProvider(maximumEntries: 2) { url in
            loadCounts[url, default: 0] += 1
            switch url {
            case firstURL: return firstImage
            case thirdURL: return thirdImage
            default: return nil
            }
        } rasterizer: { image, _ in
            rasterizeCount += 1
            return image
        }

        XCTAssertTrue(provider.icon(for: firstURL) === firstImage)
        XCTAssertTrue(provider.icon(for: firstURL) === firstImage)
        XCTAssertNil(provider.icon(for: missingURL))
        XCTAssertNil(provider.icon(for: missingURL))
        XCTAssertEqual(loadCounts[firstURL], 1)
        XCTAssertEqual(loadCounts[missingURL], 1, "negative results must be cached")
        XCTAssertEqual(rasterizeCount, 1, "a positive cache hit must not rasterize again")
        XCTAssertEqual(provider.cachedEntryCountForTesting, 2)

        XCTAssertTrue(provider.icon(for: thirdURL) === thirdImage)
        XCTAssertEqual(rasterizeCount, 2)
        XCTAssertEqual(provider.cachedEntryCountForTesting, 2)
        XCTAssertTrue(provider.icon(for: firstURL) === firstImage)
        XCTAssertEqual(loadCounts[firstURL], 2, "the least-recently-used entry must be evicted at the limit")
        XCTAssertEqual(rasterizeCount, 3, "an evicted positive entry may rasterize once on reload")
    }

    func testIconProviderStoresAStaticTwoXBitmapWithAlphaAndAspectFit() throws {
        let bundleURL = URL(fileURLWithPath: "/Applications/Aspect.app")
        let source = bitmapFixture()
        var loadCount = 0
        let provider = ProcessApplicationIconProvider { _ in
            loadCount += 1
            return source
        }

        let image = try XCTUnwrap(provider.icon(for: bundleURL))
        let bitmap = try XCTUnwrap(image.representations.compactMap { $0 as? NSBitmapImageRep }.first)
        XCTAssertEqual(bitmap.pixelsWide, 32)
        XCTAssertEqual(bitmap.pixelsHigh, 32)
        XCTAssertEqual(image.size.width, 16, accuracy: 0.001)
        XCTAssertEqual(image.size.height, 16, accuracy: 0.001)
        XCTAssertFalse(image.isTemplate)

        let edgeAlpha = [0, 31].compactMap { bitmap.colorAt(x: 16, y: $0)?.alphaComponent }.min()
        let centerAlpha = bitmap.colorAt(x: 16, y: 16)?.alphaComponent
        XCTAssertLessThan(try XCTUnwrap(edgeAlpha), try XCTUnwrap(centerAlpha), "a non-square source must be aspect-fit with transparent padding")
        XCTAssertTrue(provider.icon(for: bundleURL) === image)
        XCTAssertEqual(loadCount, 1, "the static bitmap must serve the cache hit")
    }

    @MainActor
    func testNameCellsClearAndReplaceIconsWhenAppKitReusesThem() {
        let firstImage = NSImage(size: NSSize(width: 16, height: 16))
        let secondImage = NSImage(size: NSSize(width: 16, height: 16))
        let firstIdentity = ProcessIdentity(pid: 301, startMicroseconds: 1)
        let secondIdentity = ProcessIdentity(pid: 302, startMicroseconds: 2)

        let arrow = ProcessArrowCellView(frame: NSRect(x: 0, y: 0, width: 220, height: 28))
        arrow.configure(name: "First", icon: firstImage, identity: firstIdentity, action: {})
        XCTAssertTrue(arrow.configuredIconForTesting === firstImage)
        XCTAssertEqual(arrow.iconAssignmentCountForTesting, 1)
        arrow.configure(name: "First", icon: firstImage, identity: firstIdentity, action: {})
        XCTAssertEqual(arrow.iconAssignmentCountForTesting, 1, "same image must not be assigned again")
        arrow.configure(name: "Second", icon: secondImage, identity: secondIdentity, action: {})
        XCTAssertTrue(arrow.configuredIconForTesting === secondImage)
        XCTAssertEqual(arrow.iconAssignmentCountForTesting, 2)
        arrow.configure(name: "Helper", icon: nil, identity: firstIdentity, action: {})
        XCTAssertNil(arrow.configuredIconForTesting)
        XCTAssertEqual(arrow.iconAssignmentCountForTesting, 3)

        let outline = ProcessOutlineCellView(frame: NSRect(x: 0, y: 0, width: 220, height: 28))
        outline.configure(name: "First", icon: firstImage, identity: firstIdentity, action: {})
        XCTAssertTrue(outline.configuredIconForTesting === firstImage)
        XCTAssertEqual(outline.iconAssignmentCountForTesting, 1)
        outline.configure(name: "First", icon: firstImage, identity: firstIdentity, action: {})
        XCTAssertEqual(outline.iconAssignmentCountForTesting, 1, "same image must not be assigned again")
        outline.configure(name: "Second", icon: secondImage, identity: secondIdentity, action: {})
        XCTAssertTrue(outline.configuredIconForTesting === secondImage)
        XCTAssertEqual(outline.iconAssignmentCountForTesting, 2)
        outline.configure(name: "Helper", icon: nil, identity: firstIdentity, action: {})
        XCTAssertNil(outline.configuredIconForTesting)
        XCTAssertEqual(outline.iconAssignmentCountForTesting, 3)
    }
}
