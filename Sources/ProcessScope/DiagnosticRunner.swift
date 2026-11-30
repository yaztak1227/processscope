import Foundation
import Darwin
import AppKit
import ProcessCore

enum DiagnosticRunner {
    enum Result {
        case launchGUI(NSAppearance.Name?)
        case exit(Int32)
    }

    static func run(arguments: [String]) -> Result {
        var userArguments = Array(arguments.dropFirst())
        var appearance: NSAppearance.Name?

        if let appearanceIndex = userArguments.firstIndex(of: "--appearance") {
            guard userArguments.indices.contains(appearanceIndex + 1) else {
                fputs("--appearance には light または dark を指定してください。\n", stderr)
                return .exit(2)
            }
            switch userArguments[appearanceIndex + 1] {
            case "light": appearance = .aqua
            case "dark": appearance = .darkAqua
            default:
                fputs("--appearance には light または dark を指定してください。\n", stderr)
                return .exit(2)
            }
            userArguments.removeSubrange(appearanceIndex...(appearanceIndex + 1))
        }

        // This flag only enables the explicit UI-validation menu. It does
        // not change the product's normal launch path or persist an option.
        userArguments.removeAll { $0 == "--ui-validation" }

        if userArguments.isEmpty {
            return .launchGUI(appearance)
        }

        if userArguments == ["--help"] || userArguments == ["-h"] {
            printUsage()
            return .exit(0)
        }

        if userArguments == ["--sample"] {
            printSample()
            return .exit(0)
        }

        if userArguments == ["--layout-check"] {
            return .exit(printLayoutCheck(appearance: appearance) ? 0 : 1)
        }

        if userArguments == ["--appearance-check"] {
            return .exit(printAppearanceCheck() ? 0 : 1)
        }

        if userArguments.count == 2, userArguments[0] == "--benchmark" {
            let benchmarkValue = userArguments[1]
            guard let count = Int(benchmarkValue), count > 0 else {
                fputs("--benchmark には 1 以上の整数を指定してください。\n", stderr)
                return .exit(2)
            }
            printBenchmark(count: count)
            return .exit(0)
        }

        if userArguments.count == 1, let inlineValue = userArguments.first, inlineValue.hasPrefix("--benchmark=") {
            let value = String(inlineValue.dropFirst("--benchmark=".count))
            guard let count = Int(value), count > 0 else {
                fputs("--benchmark には 1 以上の整数を指定してください。\n", stderr)
                return .exit(2)
            }
            printBenchmark(count: count)
            return .exit(0)
        }

        if userArguments.contains("--benchmark") {
            fputs("--benchmark には回数を指定してください。\n", stderr)
        } else {
            fputs("未知の引数です: \(userArguments.joined(separator: " "))\n", stderr)
        }
        return .exit(2)
    }

    private static func printUsage() {
        print("""
        ProcessScope — macOS プロセス監視

        使用方法:
          ProcessScope                 GUIを起動
          ProcessScope --sample        1回のスナップショットをJSONで出力
          ProcessScope --benchmark N   N回を1秒間隔で測定し集計をJSONで出力
          ProcessScope --layout-check  一覧レイアウトの幅と可視行数を検証
          ProcessScope --appearance-check
                                       同一ウィンドウのlight→dark→lightと状態保持を検証
          ProcessScope --appearance light|dark
                                       GUI／layout診断の外観を今回だけ指定
          ProcessScope --ui-validation
                                       UI検証メニューを明示的に有効化
        """)
    }

    private static func printLayoutCheck(appearance: NSAppearance.Name?) -> Bool {
        let columnsWidth: CGFloat = [36, 190, 104, 116, 105, 70, 175, 88, 92, 60, 110, 164, 280, 360].reduce(0, +)
        let cases = [(width: Int(ProcessScopeLayoutMetrics.minimumWindowFrameSize.width), height: Int(ProcessScopeLayoutMetrics.minimumWindowFrameSize.height)), (width: 1_380, height: 780)]
        let runtimeResults = collectRuntimeLayoutResults(
            sizes: cases.map { NSSize(width: $0.width, height: $0.height) },
            appearance: appearance
        ) ?? []
        let payload = cases.enumerated().map { index, item -> LayoutCheckCase in
            let runtime = runtimeResults.indices.contains(index) ? runtimeResults[index] : nil
            let listProbe = runtime?.first(where: { $0.tab == .list && !$0.detailsExpanded })
            let contentWidth = CGFloat(item.width) - ProcessScopeLayoutMetrics.sidebarWidth - 32
            let viewport = CGSize(width: max(1, contentWidth), height: max(1, CGFloat(item.height) - 150))
            let document = ProcessScopeLayoutMetrics.tableDocumentSize(
                viewport: viewport,
                columnsWidth: columnsWidth,
                rowCount: 32
            )
            return LayoutCheckCase(
                windowWidth: item.width,
                windowHeight: item.height,
                viewportWidth: CGFloat(listProbe?.clipWidth ?? viewport.width),
                viewportHeight: CGFloat(listProbe?.clipHeight ?? viewport.height),
                documentWidth: CGFloat(listProbe?.tableWidth ?? document.width),
                documentHeight: CGFloat(listProbe?.tableHeight ?? document.height),
                visibleRows: listProbe?.visibleRows ?? ProcessScopeLayoutMetrics.visibleRowCount(viewportHeight: viewport.height),
                hasUsableFrame: runtime?.count == 24 && runtime?.allSatisfy(\.hasUsableFrame) == true,
                runtimeProbeCount: runtime?.count ?? 0,
                runtime: runtime
            )
        }
        let expectedTheme = appearance.flatMap { name in
            NSAppearance(named: name).map { ProcessScopeAppearance.theme(for: $0) }
        }
        let effectiveThemes = Set(runtimeResults.flatMap { $0.map(\.effectiveAppearance) })
        let effectiveAppearance = effectiveThemes.count == 1 ? effectiveThemes.first : nil
        let appearanceMatches = expectedTheme.map { theme in
            effectiveThemes == Set([theme.rawValue])
        } ?? true
        let encoded = encodeAndPrint(LayoutCheckPayload(
            requestedAppearance: expectedTheme?.rawValue,
            effectiveAppearance: effectiveAppearance,
            cases: payload
        ))
        return encoded
            && payload.count == cases.count
            && payload.allSatisfy(\.hasUsableFrame)
            && runtimeResults.count == cases.count
            && runtimeResults.allSatisfy { $0.count == 24 }
            && appearanceMatches
    }

    private static func collectRuntimeLayoutResults(sizes: [NSSize],
                                                    appearance: NSAppearance.Name?) -> [[ProcessScopeLayoutProbeResult]]? {
        let app = NSApplication.shared
        let delegate = LayoutProbeApplicationDelegate(sizes: sizes, appearance: appearance)
        app.delegate = delegate
        app.setActivationPolicy(.prohibited)
        app.run()
        return delegate.results
    }

    private static func printAppearanceCheck() -> Bool {
        let app = NSApplication.shared
        let delegate = AppearanceProbeApplicationDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.prohibited)
        app.run()
        guard let result = delegate.result else {
            fputs("外観診断の結果を取得できませんでした。\n", stderr)
            return false
        }
        return encodeAndPrint(AppearanceCheckPayload(result: result, passed: result.passed)) && result.passed
    }

    private static func printSample() {
        let sampler = ProcessSampler()
        let snapshot = sampler.sample()
        let payload = SnapshotPayload(snapshot: snapshot)
        encodeAndPrint(payload)
    }

    private static func printBenchmark(count: Int) {
        let sampler = ProcessSampler()
        let wallStart = DispatchTime.now().uptimeNanoseconds
        let before = SelfUsage.current()
        var durations: [Double] = []
        var processCount = 0

        for index in 0..<count {
            let snapshot = sampler.sample()
            durations.append(snapshot.collectionMilliseconds)
            processCount = snapshot.processes.count
            if index + 1 < count {
                Thread.sleep(forTimeInterval: 1)
            }
        }

        let wallEnd = DispatchTime.now().uptimeNanoseconds
        let after = SelfUsage.current()
        let wallSeconds = Double(wallEnd - wallStart) / 1_000_000_000
        let cpuSeconds: Double?
        if let before, let after {
            cpuSeconds = max(0, after.cpuSeconds - before.cpuSeconds)
        } else {
            cpuSeconds = nil
        }

        let payload = BenchmarkPayload(
            sampleCount: count,
            processCount: processCount,
            totalCollectionMilliseconds: durations.reduce(0, +),
            averageCollectionMilliseconds: durations.reduce(0, +) / Double(max(durations.count, 1)),
            minimumCollectionMilliseconds: durations.min() ?? 0,
            maximumCollectionMilliseconds: durations.max() ?? 0,
            elapsedSeconds: wallSeconds,
            ownCPUPercent: cpuSeconds.flatMap { wallSeconds > 0 ? $0 / wallSeconds * 100 : nil },
            ownPeakResidentBytes: after?.residentBytes
        )
        encodeAndPrint(payload)
    }

    @discardableResult
    private static func encodeAndPrint<T: Encodable>(_ value: T) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(value)
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data("\n".utf8))
            return true
        } catch {
            fputs("JSONの生成に失敗しました: \(error.localizedDescription)\n", stderr)
            return false
        }
    }
}

private struct LayoutCheckPayload: Encodable {
    let requestedAppearance: String?
    let effectiveAppearance: String?
    let cases: [LayoutCheckCase]
}

private struct AppearanceCheckPayload: Encodable {
    let result: ProcessScopeAppearanceValidationResult
    let passed: Bool
}

private final class LayoutProbeApplicationDelegate: NSObject, NSApplicationDelegate {
    let sizes: [NSSize]
    let appearance: NSAppearance.Name?
    var results: [[ProcessScopeLayoutProbeResult]] = []

    init(sizes: [NSSize], appearance: NSAppearance.Name?) {
        self.sizes = sizes
        self.appearance = appearance
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let appearance {
            NSApp.appearance = NSAppearance(named: appearance)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.results = self.sizes.map { ProcessScopeViewController().layoutProbe(windowSize: $0) }
            // `terminate` exits the whole process before `printLayoutCheck`
            // can serialize the collected frames.  Stop only the temporary
            // event loop; post a wake-up event because the run loop may be
            // blocked waiting for the next event when the stop flag is set.
            NSApp.stop(nil)
            let wakeEvent = NSEvent.otherEvent(
                with: .applicationDefined,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 0,
                data1: 0,
                data2: 0
            )
            if let wakeEvent {
                NSApp.postEvent(wakeEvent, atStart: true)
            }
        }
    }
}

private final class AppearanceProbeApplicationDelegate: NSObject, NSApplicationDelegate {
    var result: ProcessScopeAppearanceValidationResult?

    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.result = ProcessScopeViewController().appearanceValidationProbe()
            NSApp.stop(nil)
            let wakeEvent = NSEvent.otherEvent(
                with: .applicationDefined,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 0,
                data1: 0,
                data2: 0
            )
            if let wakeEvent {
                NSApp.postEvent(wakeEvent, atStart: true)
            }
        }
    }
}

private struct LayoutCheckCase: Encodable {
    let windowWidth: Int
    let windowHeight: Int
    let viewportWidth: Double
    let viewportHeight: Double
    let documentWidth: Double
    let documentHeight: Double
    let visibleRows: Int
    let hasUsableFrame: Bool
    let runtimeProbeCount: Int
    let runtime: [ProcessScopeLayoutProbeResult]?

    init(windowWidth: Int,
         windowHeight: Int,
         viewportWidth: CGFloat,
         viewportHeight: CGFloat,
         documentWidth: CGFloat,
         documentHeight: CGFloat,
         visibleRows: Int,
         hasUsableFrame: Bool,
         runtimeProbeCount: Int = 0,
         runtime: [ProcessScopeLayoutProbeResult]? = nil) {
        self.windowWidth = windowWidth
        self.windowHeight = windowHeight
        self.viewportWidth = viewportWidth
        self.viewportHeight = viewportHeight
        self.documentWidth = documentWidth
        self.documentHeight = documentHeight
        self.visibleRows = visibleRows
        self.hasUsableFrame = hasUsableFrame
        self.runtimeProbeCount = runtimeProbeCount
        self.runtime = runtime
    }
}

private struct SnapshotPayload: Encodable {
    struct Host: Encodable {
        struct Memory: Encodable {
            let usedBytes: UInt64
            let totalBytes: UInt64
            let pageSize: UInt64
            let freePages: UInt64
            let speculativePages: UInt64
            let internalPages: UInt64
            let purgeablePages: UInt64
            let wiredPages: UInt64
            let compressorPages: UInt64
            let externalPages: UInt64
        }
        let cpuPercent: Double?
        let memory: Memory?
        let gpuPercent: Double?
    }

    struct Process: Encodable {
        let identity: Identity
        let pid: Int32
        let parentPID: Int32
        let name: String
        let user: String
        let cpuPercent: Double?
        let footprintBytes: UInt64?
        let residentBytes: UInt64?
        let threadCount: Int?
        let startDate: Date
        let executablePath: String?
        let commandLine: String?
        let status: String
    }

    struct Identity: Encodable {
        let pid: Int32
        let startMicroseconds: UInt64
    }

    let timestamp: Date
    let collectionMilliseconds: Double
    let host: Host
    let processes: [Process]

    init(snapshot: ProcessSnapshot) {
        timestamp = snapshot.timestamp
        collectionMilliseconds = snapshot.collectionMilliseconds
        let memory = snapshot.hostMetrics.memory.map { value in
            MemoryPayload.make(value)
        }
        host = Host(
            cpuPercent: snapshot.hostMetrics.cpuPercent,
            memory: memory,
            gpuPercent: HostGPUUtilization.percent(devices: snapshot.gpuDevices)
        )
        processes = snapshot.processes.map { record in
            Process(
                identity: Identity(pid: record.identity.pid, startMicroseconds: record.identity.startMicroseconds),
                pid: record.pid,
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
                status: record.status
            )
        }
    }

    private enum MemoryPayload {
        static func make(_ value: HostMemoryMetrics) -> Host.Memory {
            Host.Memory(
                usedBytes: value.usedBytes,
                totalBytes: value.totalBytes,
                pageSize: value.pages.pageSize,
                freePages: value.pages.freePages,
                speculativePages: value.pages.speculativePages,
                internalPages: value.pages.internalPages,
                purgeablePages: value.pages.purgeablePages,
                wiredPages: value.pages.wiredPages,
                compressorPages: value.pages.compressorPages,
                externalPages: value.pages.externalPages
            )
        }
    }
}

private struct BenchmarkPayload: Encodable {
    let sampleCount: Int
    let processCount: Int
    let totalCollectionMilliseconds: Double
    let averageCollectionMilliseconds: Double
    let minimumCollectionMilliseconds: Double
    let maximumCollectionMilliseconds: Double
    let elapsedSeconds: Double
    let ownCPUPercent: Double?
    let ownPeakResidentBytes: UInt64?
}

private struct SelfUsage {
    let cpuSeconds: Double
    let residentBytes: UInt64?

    static func current() -> SelfUsage? {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }

        let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
        let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
        let resident = usage.ru_maxrss > 0 ? UInt64(usage.ru_maxrss) : nil
        return SelfUsage(cpuSeconds: user + system, residentBytes: resident)
    }
}
