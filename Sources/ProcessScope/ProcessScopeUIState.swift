import AppKit
import Foundation
import ProcessCore

/// The filters intentionally describe how a user is looking at a snapshot,
/// not a second sampling mode.  Every view consumes the same graph/index.
enum ProcessResourceMode: String, CaseIterable, Encodable {
    case overview
    case cpu
    case gpu
    case memory

    var title: String {
        switch self {
        case .overview: return "全般"
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .memory: return "メモリ"
        }
    }
}

enum ProcessResourceColumnPreset {
    static func listOrder(for mode: ProcessResourceMode) -> [String] {
        switch mode {
        case .overview: return ["name", "cpu", "gpu", "footprint", "pin", "pid", "parent", "status", "user"]
        case .cpu: return ["name", "cpu", "pin", "pid", "parent", "status", "uptime", "children", "user"]
        case .gpu: return ["name", "gpu", "gpuTime", "cpu", "pin", "pid", "parent", "user"]
        case .memory: return ["name", "footprint", "resident", "pin", "cpu", "pid", "parent", "user"]
        }
    }

    static func chainOrder(for mode: ProcessResourceMode) -> [String] {
        switch mode {
        case .overview: return ["name", "cpu", "gpu", "memory", "rss", "status", "uptime", "children"]
        case .cpu: return ["name", "cpu", "gpu", "memory", "rss", "status", "uptime", "children"]
        case .gpu: return ["name", "gpu", "cpu", "memory", "rss", "status", "uptime", "children"]
        case .memory: return ["name", "memory", "rss", "cpu", "gpu", "status", "uptime", "children"]
        }
    }
}

enum ProcessFooterScope: Equatable {
    case list(displayedCount: Int, observedCount: Int)
    case chain(nodeCount: Int)
    case history(trackedCount: Int, eventCount: Int)
}

enum ProcessFooterSamplingState: Equatable {
    case monitoring
    case paused
    case hidden
    case waitingForSample
}

/// UI-only navigation identity. Core navigation keeps the focused process
/// history; this key additionally distinguishes the visible tab and detail
/// inspector without changing that model.
struct ProcessScopeNavigationKey: Equatable {
    let identity: ProcessIdentity?
    let selectedTab: ProcessViewTab
    let detailIdentity: ProcessIdentity?
}

struct ProcessScopeNavigationHistory: Equatable {
    private(set) var keys: [ProcessScopeNavigationKey] = []
    private(set) var index = -1

    var canGoBack: Bool { index > 0 && index < keys.count }
    var canGoForward: Bool { index >= 0 && index + 1 < keys.count }
    var currentKey: ProcessScopeNavigationKey? {
        guard keys.indices.contains(index) else { return nil }
        return keys[index]
    }

    mutating func reset(_ key: ProcessScopeNavigationKey) {
        keys = [key]
        index = 0
    }

    mutating func replaceCurrent(with key: ProcessScopeNavigationKey) {
        guard keys.indices.contains(index) else { return }
        keys[index] = key
    }

    @discardableResult
    mutating func append(_ key: ProcessScopeNavigationKey) -> Bool {
        if currentKey == key {
            replaceCurrent(with: key)
            return false
        }
        if index + 1 < keys.count {
            keys.removeSubrange((index + 1)..<keys.count)
        }
        keys.append(key)
        index = keys.count - 1
        return true
    }

    @discardableResult
    mutating func goBack() -> Bool {
        guard canGoBack else { return false }
        index -= 1
        return true
    }

    @discardableResult
    mutating func goForward() -> Bool {
        guard canGoForward else { return false }
        index += 1
        return true
    }
}

enum ProcessHistoryStatus: Equatable {
    case noTarget
    case paused
    case waitingForSample
    case allMissing
    case disappeared
    case noEvents
    case ready

    var summary: String {
        switch self {
        case .noTarget: return "対象なし"
        case .paused: return "停止中"
        case .waitingForSample: return "初回／次サンプル待ち"
        case .allMissing: return "全欠損"
        case .disappeared: return "消失（終了とは断定しません）"
        case .noEvents: return "イベントなし"
        case .ready: return "監視中"
        }
    }

    var emptyMessage: String {
        switch self {
        case .noTarget:
            return "対象を選択またはピン留めすると履歴を表示します。"
        case .paused:
            return "監視を停止中です。再開すると次の観測から履歴を更新します。"
        case .waitingForSample:
            return "初回または再表示後の観測データを待っています。"
        case .allMissing:
            return "追跡対象はありますが、現在のサンプルでは全て値を取得できません。"
        case .disappeared:
            return "対象が現在のサンプルから消失しました。終了とは断定しません。"
        case .noEvents:
            return "観測イベントはありません。取得できた値はグラフに表示します。"
        case .ready:
            return "履歴データを待っています。"
        }
    }

    static func make(isPaused: Bool,
                     hasSnapshot: Bool,
                     awaitingSample: Bool,
                     trackedCount: Int,
                     missingCount: Int,
                     hasDisappearanceEvent: Bool,
                     eventCount: Int) -> ProcessHistoryStatus {
        if isPaused { return .paused }
        if trackedCount == 0 { return .noTarget }
        if !hasSnapshot || awaitingSample { return .waitingForSample }
        if missingCount == trackedCount {
            return hasDisappearanceEvent ? .disappeared : .allMissing
        }
        if eventCount == 0 { return .noEvents }
        return .ready
    }
}

struct ProcessFooterPresentation: Equatable {
    struct Meter: Equatable {
        let title: String
        let percent: Double?
        let help: String

        var valueText: String { UIFormat.percentage(percent ?? .nan) }
    }

    let statusText: String
    let statusHelp: String
    let toolTip: String
    let cpu: Meter
    let memory: Meter
    let gpu: Meter

    static func make(snapshot: ProcessSnapshot,
                     displayedCount: Int,
                     paused: Bool,
                     scope: ProcessFooterScope? = nil,
                     samplingState: ProcessFooterSamplingState? = nil,
                     lastSampleDate: Date? = nil) -> ProcessFooterPresentation {
        let cpuMissing = snapshot.processes.reduce(into: 0) { if $1.cpuPercent == nil { $0 += 1 } }
        let footprintMissing = snapshot.processes.reduce(into: 0) { if $1.footprintBytes == nil { $0 += 1 } }
        let residentMissing = snapshot.processes.reduce(into: 0) { if $1.residentBytes == nil { $0 += 1 } }
        let gpuMissing = snapshot.processes.reduce(into: 0) { if $1.gpuPercent == nil { $0 += 1 } }
        let hostCPU = validPercent(snapshot.hostMetrics.cpuPercent)
        let hostMemory = validPercent(snapshot.hostMetrics.memory?.utilizationPercent)
        let hostGPU = HostGPUUtilization.percent(devices: snapshot.gpuDevices)
        let mode = paused ? "停止中" : "監視中"
        let deviceDetails = snapshot.gpuDevices.isEmpty
            ? "GPUドライバ: 取得なし"
            : "GPUドライバ: " + snapshot.gpuDevices.map(\.name).joined(separator: ", ")
        let memoryDetails: String
        if let memory = snapshot.hostMetrics.memory {
            let pages = memory.pages
            memoryDetails = "メモリ: \(UIFormat.memory(memory.usedBytes)) / \(UIFormat.memory(memory.totalBytes))\n物理ページ: free \(pages.freePages), speculative \(pages.speculativePages), external \(pages.externalPages), purgeable \(pages.purgeablePages), internal \(pages.internalPages), wired \(pages.wiredPages), compressor \(pages.compressorPages), page size \(pages.pageSize) B"
        } else {
            memoryDetails = "メモリ: 取得不可"
        }
        let tooltip = "採取: process \(UIFormat.milliseconds(snapshot.collectionMilliseconds)) / GPU \(UIFormat.milliseconds(snapshot.gpuCollectionMilliseconds))\n欠損: CPU \(cpuMissing) / GPU \(gpuMissing) / Footprint \(footprintMissing) / RSS \(residentMissing)\n\(memoryDetails)\n\(deviceDetails)"
        let statusText: String
        let statusHelp: String
        if let scope, let samplingState {
            let samplingText: String
            let compactSamplingText: String
            switch samplingState {
            case .monitoring:
                samplingText = "監視中"
                compactSamplingText = "監視中"
            case .paused:
                samplingText = "一時停止中"
                compactSamplingText = "停止中"
            case .hidden:
                samplingText = "非表示のため採取停止中"
                compactSamplingText = "非表示休止"
            case .waitingForSample:
                samplingText = "再表示後の次サンプル待ち"
                compactSamplingText = "次サンプル待ち"
            }
            let scopeText: String
            let compactScopeText: String
            switch scope {
            case let .list(displayedCount, observedCount):
                scopeText = "一覧 表示 \(displayedCount) / 観測 \(observedCount) 件"
                compactScopeText = "一覧 \(displayedCount)/\(observedCount)件"
            case let .chain(nodeCount):
                scopeText = "チェーン 表示 \(nodeCount) ノード"
                compactScopeText = "チェーン \(nodeCount)ノード"
            case let .history(trackedCount, eventCount):
                scopeText = "履歴 追跡 \(trackedCount) 件 / イベント \(eventCount) 件"
                compactScopeText = "履歴 追跡\(trackedCount)/イベント\(eventCount)"
            }
            let shortSampleTime = lastSampleDate.map(UIFormat.axisTime) ?? UIFormat.missing
            statusText = "\(compactSamplingText) · \(compactScopeText) · \(shortSampleTime) · Mac全体"
            statusHelp = "\(samplingText)  ·  \(scopeText)  ·  最終採取 \(UIFormat.date(lastSampleDate))  ·  Mac全体"
        } else {
            let shortSampleTime = lastSampleDate.map(UIFormat.axisTime).map { " · \($0)" } ?? ""
            statusText = "\(mode) · 一覧 \(displayedCount)/\(snapshot.processes.count)件\(shortSampleTime) · Mac全体"
            statusHelp = "\(mode)  ·  表示 \(displayedCount) / 観測 \(snapshot.processes.count) 件  ·  最終採取 \(UIFormat.date(lastSampleDate))  ·  Mac全体"
        }
        return ProcessFooterPresentation(
            statusText: statusText,
            statusHelp: statusHelp,
            toolTip: tooltip,
            cpu: Meter(title: "CPU", percent: hostCPU,
                       help: "Mac全体のCPU tick差分です。全論理CPU合計を100%に正規化し、個別プロセスの1コア=100%とは異なります。"),
            memory: Meter(title: "メモリ", percent: hostMemory,
                          help: "使用量 / 物理RAMです。使用量は物理RAM − ((free − speculative) + external + purgeable) × page size。freeとexternalに重なるspeculative file pagesを二重除外しません。メモリプレッシャーやGPU専用メモリではありません。"),
            gpu: Meter(title: "GPU", percent: hostGPU,
                       help: "GPUドライバが報告するMac全体の参考値です。WindowServerなどのシステム描画を含み、プロセス別GPU時間率を足してこの値になるとは限りません。GPUメモリ、帯域、電力ではありません。取得不能は0%ではなくダッシュで表示します。")
        )
    }

    private static func validPercent(_ value: Double?) -> Double? {
        guard let value, value.isFinite, (0...100).contains(value) else { return nil }
        return value
    }
}

enum ProcessScopeFilter: String, CaseIterable {
    case all
    case applications
    case user
    case active
    case pinned

    var title: String {
        switch self {
        case .all: return "すべて"
        case .applications: return "アプリ"
        case .user: return "自分のプロセス"
        case .active: return "負荷あり"
        case .pinned: return "ピン留め"
        }
    }
}

enum ProcessListEmptyState: Equatable {
    case hidden
    case waiting
    case noData
    case noMatches(canReset: Bool)

    var drawsTableChrome: Bool {
        self == .hidden
    }

    static func make(hasSnapshot: Bool,
                     observedCount: Int,
                     displayedCount: Int,
                     query: String,
                     filter: ProcessScopeFilter) -> ProcessListEmptyState {
        guard displayedCount == 0 else { return .hidden }
        guard hasSnapshot else { return .waiting }
        guard observedCount > 0 else { return .noData }
        return .noMatches(canReset: !query.isEmpty || filter != .all)
    }
}

enum ProcessRowActionTarget {
    static func identity(at row: Int, in identities: [ProcessIdentity]) -> ProcessIdentity? {
        guard identities.indices.contains(row) else { return nil }
        return identities[row]
    }
}

enum ProcessListNamePresentation {
    static func text(name: String, hasSubtreeTotal: Bool, showsSubtreeTotalMarker: Bool = true) -> String {
        hasSubtreeTotal && showsSubtreeTotalMarker ? "\(name)  [計]" : name
    }
}

enum ProcessPinToggleResult: Equatable {
    case pinned
    case unpinned
    case limitReached
    case hiddenTarget
}

enum ProcessPinFeedback {
    static let limitReached = "ピン留めは最大8件です。既存のピンを解除してから追加してください。"
}

/// A row is deliberately a value type.  Views can keep their visible rows
/// without retaining a snapshot or starting another OS query.
struct ProcessScopeRow {
    let record: ProcessRecord
    let aggregate: ProcessAggregate
    /// The nearest non-hidden parent used for ordinary row presentation.
    let parent: ProcessRecord?
    /// The raw graph parent remains available to UI code and diagnostics.
    let rawParent: ProcessRecord?
    let parentDisplay: ProcessScopeParentDisplay
    let childCount: Int
    let descendantCount: Int?
    let isPinned: Bool
    let snapshotDate: Date

    var identity: ProcessIdentity { record.identity }
    var hasSubtreeTotal: Bool { aggregate.processCount > 1 }

    func matches(_ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        let values = [
            record.name,
            UIFormat.pid(record.pid),
            String(record.pid),
            parentDisplay.searchText,
            UIFormat.pid(record.parentPID),
            String(record.parentPID),
            record.user,
            record.status,
            record.executablePath ?? "",
            record.commandLine ?? ""
        ]
        return values.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    var uptime: TimeInterval {
        max(0, snapshotDate.timeIntervalSince(record.startDate))
    }
}

/// Shared observable-ish state owned by the window controller.  It is kept
/// free of AppKit view references so list/chain/history can be swapped without
/// rebuilding the sampler or history store.
final class ProcessScopeUIState {
    var snapshot: ProcessSnapshot? {
        didSet {
            rebuildApplicationBundleURLs()
        }
    }
    var graph: ProcessGraphIndex? {
        didSet {
            if let graph {
                knownHiddenIdentities.formUnion(
                graph.records.values
                        .filter(ProcessScopeDisplayPolicy.isGenuineSystemLaunchd)
                        .map(\.identity)
                )
            }
            removeHiddenPins()
            rebuildSubtreeAggregates()
            rebuildApplicationFilterIndex()
        }
    }
    private(set) var subtreeAggregates: ProcessSubtreeAggregates?
    private var knownHiddenIdentities: Set<ProcessIdentity> = []
    var navigation = ProcessNavigationState()
    /// The row whose metadata is shown in the detail inspector.  This is
    /// intentionally separate from `navigation.selectedIdentity`: selecting
    /// a row must not unexpectedly re-root the chain view.  The first row
    /// selected in a new window still seeds the chain root for compatibility
    /// with the original workflow.
    var detailIdentity: ProcessIdentity?
    let history = ProcessHistoryStore()
    var query = ""
    var resourceMode: ProcessResourceMode = .overview
    var filter: ProcessScopeFilter = .all
    var applicationPIDs: Set<Int32> = [] {
        didSet {
            if oldValue != applicationPIDs {
                rebuildApplicationFilterIndex()
            }
        }
    }
    private var applicationCandidates: [ProcessApplicationCandidate] = [] {
        didSet { rebuildApplicationBundleURLs() }
    }
    private(set) var applicationBundleURLs: [ProcessIdentity: URL] = [:]
    private(set) var applicationIconGeneration = 0
    private(set) var applicationFilterRootIdentities: Set<ProcessIdentity> = []
    private(set) var applicationFilterIndexWorkUnits = 0
    private(set) var applicationFilterRebuildCountForTesting = 0
    var excludesOwnProcess = true { didSet { rebuildSubtreeAggregates() } }
    var ownPID = Int32(ProcessInfo.processInfo.processIdentifier) { didSet { rebuildSubtreeAggregates() } }
    var pinned: [ProcessIdentity] = [] {
        didSet { removeHiddenPins() }
    }

    func setRunningApplicationCandidates(_ candidates: [ProcessApplicationCandidate]) {
        // A terminated workspace entry must not keep an app row alive.  Icon
        // resolution has a stricter identity gate below, but presentation
        // classification intentionally starts from the current live PID set.
        let liveCandidates = candidates.filter { !$0.isTerminated }
        applicationCandidates = liveCandidates
        applicationPIDs = Set(liveCandidates.map(\.pid))
    }

    func applicationBundleURL(for identity: ProcessIdentity) -> URL? {
        applicationBundleURLs[identity]
    }

    private func rebuildApplicationBundleURLs() {
        let next = ProcessApplicationIdentityResolver.bundleURLs(
            candidates: applicationCandidates,
            records: snapshot?.processes ?? []
        )
        guard next != applicationBundleURLs else { return }
        applicationBundleURLs = next
        applicationIconGeneration &+= 1
    }

    private func rebuildApplicationFilterIndex() {
        applicationFilterRebuildCountForTesting &+= 1
        guard let graph else {
            applicationFilterRootIdentities = []
            applicationFilterIndexWorkUnits = 0
            return
        }

        // App-row classification is deliberately independent of icon
        // resolvability.  A regular, live NSRunningApplication PID remains a
        // visible app row even when bundle/executable metadata is missing or
        // the conservative launch-date gate rejects its icon.  Convert only
        // the current PID set to an unambiguous snapshot identity; no PID
        // owner cache survives a snapshot or process reuse.
        let applicationIdentities = Set(applicationPIDs.compactMap { graph.record(pid: $0)?.identity })

        let index = ProcessApplicationPresentationIndex(
            graph: graph,
            applicationIdentities: applicationIdentities
        )
        applicationFilterRootIdentities = index.topLevelRootIdentities
        applicationFilterIndexWorkUnits = index.workUnits
    }

    func isPinned(_ identity: ProcessIdentity) -> Bool {
        pinned.contains(identity)
    }

    @discardableResult
    func togglePin(_ identity: ProcessIdentity) -> ProcessPinToggleResult {
        if let index = pinned.firstIndex(of: identity) {
            pinned.remove(at: index)
            return .unpinned
        }
        if isHiddenIdentity(identity) {
            return .hiddenTarget
        }
        guard pinned.count < 8 else { return .limitReached }
        pinned.append(identity)
        return .pinned
    }

    func resetQueryAndFilter() {
        query = ""
        filter = .all
    }

    func showList(for filter: ProcessScopeFilter) {
        self.filter = filter
        navigation.selectedTab = .list
    }

    func trackedIdentities() -> [ProcessIdentity] {
        var result: [ProcessIdentity] = []
        if let selected = detailIdentity ?? navigation.selectedIdentity,
           !isHiddenIdentity(selected) {
            result.append(selected)
        }
        for identity in pinned where !result.contains(identity) {
            guard !isHiddenIdentity(identity) else { continue }
            guard result.count < 8 else { break }
            result.append(identity)
        }
        return result
    }

    func isHiddenIdentity(_ identity: ProcessIdentity) -> Bool {
        if knownHiddenIdentities.contains(identity) { return true }
        guard let record = graph?.record(for: identity) else { return false }
        return ProcessScopeDisplayPolicy.isGenuineSystemLaunchd(record)
    }

    func isDisplayableIdentity(_ identity: ProcessIdentity) -> Bool {
        guard !isHiddenIdentity(identity) else { return false }
        return graph?.record(for: identity) != nil
    }

    func displayedHistoryEvents() -> [ProcessObservationEvent] {
        history.events.filter {
            ProcessScopeDisplayPolicy.shouldDisplayHistoryEvent(
                $0,
                graph: graph,
                knownHiddenIdentities: knownHiddenIdentities
            )
        }
    }

    private func removeHiddenPins() {
        guard !pinned.isEmpty else { return }
        let visiblePins = pinned.filter { !isHiddenIdentity($0) }
        guard visiblePins != pinned else { return }
        pinned = visiblePins
    }

    func makeRow(for record: ProcessRecord) -> ProcessScopeRow? {
        guard let graph else { return nil }
        let rawParent = graph.record(pid: record.parentPID)
        return ProcessScopeRow(
            record: record,
            aggregate: aggregate(for: record.identity),
            parent: ProcessScopeDisplayPolicy.visibleParent(of: record, in: graph),
            rawParent: rawParent,
            parentDisplay: ProcessScopeDisplayPolicy.parentDisplay(of: record, in: graph),
            childCount: ProcessScopeDisplayPolicy.visibleChildren(of: record.identity, in: graph).count,
            descendantCount: nil,
            isPinned: isPinned(record.identity),
            snapshotDate: snapshot?.timestamp ?? Date()
        )
    }

    func aggregate(for identity: ProcessIdentity) -> ProcessAggregate {
        subtreeAggregates?[identity] ?? graph?.aggregate(of: identity) ?? ProcessAggregate()
    }

    private func rebuildSubtreeAggregates() {
        guard let graph else {
            subtreeAggregates = nil
            return
        }
        // A PID is not an identity. Exclude the observed ProcessScope row
        // only when that PID resolves unambiguously in this snapshot.
        let excluded: Set<ProcessIdentity>
        if excludesOwnProcess, let ownRecord = graph.record(pid: ownPID) {
            excluded = [ownRecord.identity]
        } else {
            excluded = []
        }
        subtreeAggregates = graph.makeSubtreeAggregates(excluding: excluded)
    }

    func rows() -> [ProcessScopeRow] {
        guard let graph else { return [] }
        return graph.records.values.compactMap { record in
            guard !ProcessScopeDisplayPolicy.isGenuineSystemLaunchd(record) else { return nil }
            return makeRow(for: record)
        }
    }

    /// Count for the list/footer presentation using only the current shared
    /// snapshot and display state. This never triggers sampling.
    func displayedProcessCount(currentUser: String = NSUserName()) -> Int {
        rows().reduce(into: 0) { count, row in
            if includes(row, currentUser: currentUser) && row.matches(query) {
                count += 1
            }
        }
    }

    func includes(_ row: ProcessScopeRow, currentUser: String = NSUserName()) -> Bool {
        if ProcessScopeDisplayPolicy.isGenuineSystemLaunchd(row.record) { return false }
        if excludesOwnProcess && row.record.pid == ownPID { return false }
        switch filter {
        case .all:
            return true
        case .applications:
            return applicationFilterRootIdentities.contains(row.identity)
        case .user:
            return row.record.user == currentUser
        case .active:
            switch resourceMode {
            case .overview:
                return (row.record.cpuPercent.map { $0 >= 1 } ?? false)
                    || (row.aggregate.gpuPercent.map { $0 >= 0.1 } ?? false)
                    || (row.aggregate.footprintBytes.map { $0 >= 200 * 1_024 * 1_024 } ?? false)
            case .cpu:
                return row.record.cpuPercent.map { $0 >= 1 } ?? false
            case .gpu:
                return row.aggregate.gpuPercent.map { $0 >= 0.1 } ?? false
            case .memory:
                return row.aggregate.footprintBytes.map { $0 >= 200 * 1_024 * 1_024 } ?? false
            }
        case .pinned:
            return row.isPinned
        }
    }

    /// Descendant walks are intentionally lazy.  The list's ordinary update
    /// path only needs direct children; chain/header/history ask for this one
    /// identity when they are visible.
    func descendantCount(of identity: ProcessIdentity) -> Int {
        graph?.descendants(of: identity).count ?? 0
    }
}

/// The app has a single sampling coordinator.  Child views receive updates
/// through closures and never create timers or call ProcessSampler.
protocol ProcessScopeSnapshotConsumer: AnyObject {
    func update(snapshot: ProcessSnapshot?, graph: ProcessGraphIndex?, state: ProcessScopeUIState)
}
