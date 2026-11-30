import Foundation

/// 每个功能用了几次、最近一次是什么时候、按内容类型各用了几次、其中几次是从「全部功能」里点的。
/// 只存在这台 Mac 上，不同步，也不在导出的设置里。
/// 「全部功能」把常用的排在前面：次数乘上按最近一次的远近打的折扣，这次内容类型上用过的次数算满，别的类型只算四分之一。
final class PluginUsage {
    struct Stat: Codable, Equatable {
        var count = 0
        /// 1970 年以来的秒数
        var lastUsed: Double = 0
        var fromChooser = 0
        /// 内容类型（ContentKind 的 rawValue）→ 次数
        var kinds: [String: Int] = [:]
    }

    static let shared = PluginUsage()

    /// 最多记这么多个功能
    static let capacity = 80
    /// 多久以内用过的算「最近」
    static let recentWindow: TimeInterval = 30 * 24 * 3600
    /// 从「全部功能」里用了这么多次、却不在圆盘上的功能，设置里提示放到圆盘上
    static let suggestionThreshold = 5

    private let defaults: UserDefaults
    private let key = "pop.pluginUsage"
    private let statsKey = "pop.pluginUsageStats"
    private let learningKey = "pop.pluginUsageLearning"
    private let dismissedKey = "pop.pluginUsageDismissedSuggestions"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// 关掉后不再记录，「全部功能」也不按使用习惯排序
    var isLearning: Bool {
        get { defaults.object(forKey: learningKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: learningKey) }
    }

    /// 功能 ID → 最近一次用的时间（1970 年以来的秒数）
    var lastUsed: [String: Double] {
        defaults.dictionary(forKey: key) as? [String: Double] ?? [:]
    }

    var stats: [String: Stat] {
        guard let data = defaults.data(forKey: statsKey) else { return [:] }
        return (try? JSONDecoder().decode([String: Stat].self, from: data)) ?? [:]
    }

    func record(_ pluginID: String, kinds: Set<ContentKind> = [], fromChooser: Bool = false, at date: Date = Date()) {
        guard isLearning else { return }
        let time = date.timeIntervalSince1970
        var usage = lastUsed
        usage[pluginID] = time
        if usage.count > Self.capacity {
            let kept = usage.sorted { $0.value > $1.value }.prefix(Self.capacity)
            usage = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        defaults.set(usage, forKey: key)

        var all = stats
        var stat = all[pluginID] ?? Stat()
        stat.count += 1
        stat.lastUsed = time
        if fromChooser {
            stat.fromChooser += 1
        }
        for kind in kinds {
            stat.kinds[kind.rawValue, default: 0] += 1
        }
        all[pluginID] = stat
        if all.count > Self.capacity {
            let kept = all.sorted { $0.value.lastUsed > $1.value.lastUsed }.prefix(Self.capacity)
            all = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        if let data = try? JSONEncoder().encode(all) {
            defaults.set(data, forKey: statsKey)
        }
    }

    /// 清空使用记录（「全部功能」恢复原来的顺序，关掉过的提示也重新算）
    func clear() {
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: statsKey)
        defaults.removeObject(forKey: dismissedKey)
    }

    /// 不再提示把这个功能放到圆盘上
    func dismissSuggestion(_ pluginID: String) {
        var dismissed = defaults.stringArray(forKey: dismissedKey) ?? []
        guard !dismissed.contains(pluginID) else { return }
        dismissed.append(pluginID)
        defaults.set(dismissed, forKey: dismissedKey)
    }

    /// 最近用过的功能，从近到远，最多 limit 个
    func recent(limit: Int = 5, now: Date = Date()) -> [String] {
        lastUsed
            .filter { now.timeIntervalSince1970 - $0.value < Self.recentWindow }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit)
            .map(\.key)
    }

    /// 处理这些类型的内容时最常用的功能，从高到低，最多 limit 个；关掉学习时为空
    func ranked(for kinds: Set<ContentKind>, limit: Int = 5, now: Date = Date()) -> [String] {
        guard isLearning else { return [] }
        let names = Set(kinds.map(\.rawValue))
        let time = now.timeIntervalSince1970
        var scored: [Ranked] = []
        for (id, stat) in stats {
            let score = Self.score(stat, kinds: names, now: time)
            if score > 0 {
                scored.append(Ranked(id: id, score: score, lastUsed: stat.lastUsed))
            }
        }
        scored.sort(by: Ranked.isBefore)
        return scored.prefix(limit).map(\.id)
    }

    private struct Ranked {
        let id: String
        let score: Double
        let lastUsed: Double

        static func isBefore(_ first: Ranked, _ second: Ranked) -> Bool {
            if first.score != second.score { return first.score > second.score }
            if first.lastUsed != second.lastUsed { return first.lastUsed > second.lastUsed }
            return first.id < second.id
        }
    }

    /// 从「全部功能」里用了 suggestionThreshold 次以上、却不在 onRing 里、也没关掉提示的功能，用得多的在前
    func suggestions(excluding onRing: Set<String>) -> [String] {
        guard isLearning else { return [] }
        let dismissed = Set(defaults.stringArray(forKey: dismissedKey) ?? [])
        var candidates: [(id: String, uses: Int)] = []
        for (id, stat) in stats where stat.fromChooser >= Self.suggestionThreshold && !onRing.contains(id) && !dismissed.contains(id) {
            candidates.append((id, stat.fromChooser))
        }
        candidates.sort { $0.uses != $1.uses ? $0.uses > $1.uses : $0.id < $1.id }
        return candidates.map(\.id)
    }

    static func score(_ stat: Stat, kinds: Set<String>, now: Double) -> Double {
        let matched = kinds.reduce(0) { $0 + (stat.kinds[$1] ?? 0) }
        let others = max(stat.count - matched, 0)
        return (Double(matched) + Double(others) * 0.25) * decay(days: (now - stat.lastUsed) / 86_400)
    }

    /// 按最近一次用的远近打折：4 天内不打折，越久越少，三个月以前只算一成
    static func decay(days: Double) -> Double {
        switch days {
        case ..<4: return 1
        case ..<14: return 0.7
        case ..<31: return 0.5
        case ..<90: return 0.3
        default: return 0.1
        }
    }

    /// front 里的排到最前面（按 front 的顺序），其余保持原来的顺序；返回排好的列表和排在前面的个数
    static func ordered(_ plugins: [PluginInfo], recent front: [String]) -> (plugins: [PluginInfo], recentCount: Int) {
        let first = front.compactMap { id in plugins.first { $0.id == id } }
        let rest = plugins.filter { !front.contains($0.id) }
        return (first + rest, first.count)
    }
}
