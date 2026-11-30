import Foundation

enum UIFormat {
    static let missing = "—"
    static let cpuSubtreeReference = "CPUのサブツリー小計は参考値で、行の自身の値や子行と加算しません。"
    static let subtreeMarkerExplanation = "名前横の[計]はGPU/メモリのサブツリー小計の目印です。CPU列は行自身の値を表示します。"
    static let resourceTotalsTooltip = "\(cpuSubtreeReference)\n\(subtreeMarkerExplanation)"
    static let applicationTotalsExplanation = "アプリ一覧の行はアプリ本体と観測中の子プロセスを含む1行の合計です。表示されている子行をさらに加算しません。"

    private static let memoryFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB]
        formatter.countStyle = .memory
        formatter.includesUnit = true
        formatter.isAdaptive = true
        return formatter
    }()

    private static let integerFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.locale = .current
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        return formatter
    }()

    private static let startDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateStyle = .short
        formatter.timeStyle = .medium
        return formatter
    }()

    private static let axisTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    static func cpu(_ value: Double?) -> String {
        guard let value, value.isFinite else { return missing }
        return String(format: "%.1f%%", value)
    }

    static func gpu(_ value: Double?) -> String {
        guard let value, value.isFinite else { return missing }
        return String(format: "%.1f%%", value)
    }

    static func gpuTime(_ nanoseconds: UInt64?) -> String {
        guard let nanoseconds else { return missing }
        let seconds = Double(nanoseconds) / 1_000_000_000
        if seconds < 1 { return String(format: "%.0f ms", seconds * 1_000) }
        if seconds < 60 { return String(format: "%.1f s", seconds) }
        return duration(seconds)
    }

    static func memory(_ value: UInt64?) -> String {
        guard let value else { return missing }
        return memoryFormatter.string(fromByteCount: Int64(clamping: value))
    }

    static func integer(_ value: Int?) -> String {
        guard let value else { return missing }
        return integerFormatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    static func pid(_ value: Int32) -> String {
        String(value)
    }

    static func date(_ value: Date?) -> String {
        guard let value else { return missing }
        return startDateFormatter.string(from: value)
    }

    static func axisTime(_ value: Date) -> String {
        axisTimeFormatter.string(from: value)
    }

    static func percentage(_ value: Double) -> String {
        guard value.isFinite else { return missing }
        return String(format: "%.1f%%", value)
    }

    static func milliseconds(_ value: Double?) -> String {
        guard let value, value.isFinite else { return missing }
        return String(format: "%.1f ms", value)
    }

    static func duration(_ value: TimeInterval?) -> String {
        guard let value, value.isFinite, value >= 0 else { return missing }
        let total = Int(value.rounded(.down))
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let minutes = (total % 3_600) / 60
        let seconds = total % 60
        if days > 0 { return "\(days)d \(hours)h \(minutes)m" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        if minutes > 0 { return "\(minutes)m \(seconds)s" }
        return "\(seconds)s"
    }

    static func aggregateCPU(_ value: Double?, known: Int, total: Int) -> String {
        partial(cpu(value), known: known, total: total)
    }

    static func aggregateGPU(_ value: Double?, known: Int, total: Int) -> String {
        partial(gpu(value), known: known, total: total)
    }

    static func aggregateMemory(_ value: UInt64?, known: Int, total: Int) -> String {
        partial(memory(value), known: known, total: total)
    }

    static func cpuHelp(own: String, total: String, known: Int, members: Int) -> String {
        let coverage = known == members ? "全 \(members) 件" : "取得 \(known)/\(members) 件（※は一部欠損）"
        return "CPU: 表示値（自身） \(own) · サブツリー小計（参考・行/子行と加算不可） \(total) · \(coverage)"
    }

    static func aggregateHelp(metric: String, own: String, total: String, known: Int, members: Int) -> String {
        let coverage = known == members ? "全 \(members) 件" : "取得 \(known)/\(members) 件（※は一部欠損）"
        return "\(metric): 自身 \(own) / サブツリー小計 \(total) · \(coverage)\n\(subtreeMarkerExplanation)"
    }

    static func applicationAggregateHelp(metric: String, own: String, total: String, known: Int, members: Int) -> String {
        let coverage = known == members ? "全 \(members) 件" : "取得 \(known)/\(members) 件（※は一部欠損）"
        return "\(metric): アプリ本体自身 \(own) / 子プロセス込み合計 \(total) · \(coverage)\n\(applicationTotalsExplanation)"
    }

    static func applicationTotalHelp(own: String, total: String, known: Int, members: Int) -> String {
        let coverage = known == members ? "全 \(members) 件" : "取得 \(known)/\(members) 件（※は一部欠損）"
        return "CPU: アプリ本体自身 \(own) / 子プロセス込み合計 \(total) · \(coverage)\n\(applicationTotalsExplanation)"
    }

    static func chainSummaryText(ownCPU: String,
                                 ownGPU: String,
                                 ownFootprint: String,
                                 ownRSS: String,
                                 totalCPU: String,
                                 totalGPU: String,
                                 totalFootprint: String,
                                 totalRSS: String,
                                 members: Int) -> String {
        "自身 CPU \(ownCPU) · GPU \(ownGPU) · Footprint \(ownFootprint) · RSS \(ownRSS)\n子孫込み合計 (\(members)件) CPU \(totalCPU) · GPU \(totalGPU) · Footprint \(totalFootprint) · RSS \(totalRSS)"
    }

    static func chainSummaryHelp(ownCPU: String,
                                 ownGPU: String,
                                 ownFootprint: String,
                                 ownRSS: String,
                                 totalCPU: String,
                                 totalGPU: String,
                                 totalFootprint: String,
                                 totalRSS: String,
                                 members: Int) -> String {
        "チェーン上部の常設表示。自身: CPU \(ownCPU) · GPU \(ownGPU) · Footprint \(ownFootprint) · RSS \(ownRSS)\n子孫込み合計 (\(members)件): CPU \(totalCPU) · GPU \(totalGPU) · Footprint \(totalFootprint) · RSS \(totalRSS)\nチェーンのCPU列は各プロセス自身の値です。子行と常設表示の合計をさらに加算しません。※は一部欠損、取得不能は—です。"
    }

    private static func partial(_ text: String, known: Int, total: Int) -> String {
        guard known > 0, known < total else { return text }
        return "\(text)※"
    }
}
