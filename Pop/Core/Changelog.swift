import Foundation
import FritCore

/// App 里带着的更新记录（仓库根目录的 CHANGELOG.md 和 CHANGELOG.en.md）：更新后第一次启动告诉用户这一版新增了什么，「更新」页里也能看。
/// 英文界面用英文的记录，还没有英文的版本（0.74.0 以前）用中文的。
enum Changelog {
    struct Release: Equatable {
        let version: String
        let date: String?
        /// 版本标题下面的内容（Markdown）
        let notes: String
    }

    /// 记着上次启动时的版本，比较出是不是刚更新过
    static let lastVersionKey = "pop.lastLaunchedVersion"
    /// 最近一次是从哪个版本更新上来的，「更新」页按它列出这几版的更新内容
    static let updatedFromKey = "pop.updatedFromVersion"

    /// 分出每一版：「## 0.29.0（2026-09-30）」开头，到下一个「## 」为止；不是版本号的标题跳过
    static func parse(_ text: String) -> [Release] {
        var releases: [Release] = []
        var current: (version: String, date: String?)?
        var lines: [String] = []
        func flush() {
            if let current {
                releases.append(Release(version: current.version, date: current.date,
                                        notes: lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            lines = []
        }
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if line.hasPrefix("## ") {
                flush()
                current = heading(line)
            } else if current != nil {
                lines.append(line)
            }
        }
        flush()
        return releases
    }

    /// 「## 0.29.0（2026-09-30）」→ 版本号和日期；半角括号也认
    static func heading(_ line: String) -> (version: String, date: String?)? {
        let title = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
        let parts = title.split(maxSplits: 1, whereSeparator: { "（(".contains($0) })
        guard let first = parts.first else { return nil }
        let version = first.trimmingCharacters(in: .whitespaces)
        guard version.first?.isNumber == true else { return nil }
        let date = parts.count > 1 ? parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "）) ")) : nil
        return (version, date?.isEmpty == false ? date : nil)
    }

    /// 比 previous 新、不比 current 新的几版，新的在前（和文件里的顺序一样）
    static func releases(_ all: [Release], after previous: String, upTo current: String) -> [Release] {
        // isNewer 的任一参数无效时返回 false，不能对无效的上界取反。
        guard AppVersion(current) != nil else { return [] }
        return all.filter { AppVersion.isNewer($0.version, than: previous) && !AppVersion.isNewer($0.version, than: current) }
    }

    /// 这几版新增的功能：「### 新增」下面每一条开头加粗的名字，不重复
    static func highlights(_ releases: [Release]) -> [String] {
        var names: [String] = []
        for release in releases {
            var added = false
            for line in release.notes.components(separatedBy: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("### ") {
                    added = trimmed.dropFirst(4).trimmingCharacters(in: .whitespaces) == "新增"
                    continue
                }
                guard added, trimmed.hasPrefix("- **") else { continue }
                let rest = trimmed.dropFirst(4)
                if let end = rest.range(of: "**") {
                    let name = String(rest[..<end.lowerBound]).trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty, !names.contains(name) {
                        names.append(name)
                    }
                }
            }
        }
        return names
    }

    /// 通知里的一句话：「新增：录屏、视频拼缩略图」；没有新增的功能就说修了问题。不是中文界面时不列名字
    static func summary(_ releases: [Release], chinese: Bool = Localization.isChinese) -> String {
        guard chinese else { return String(localized: "点这里看这一版的更新说明。") }
        let names = highlights(releases)
        guard !names.isEmpty else { return String(localized: "修了一些问题，用起来更顺手。点这里看更新内容。") }
        let shown = names.prefix(4).joinedAsList()
        return names.count > 4 ? String(localized: "新增：\(shown) 等 \(names.count) 项。点这里看更新内容。")
            : String(localized: "新增：\(shown)。点这里看更新内容。")
    }

    /// 启动时调用：刚更新过（这次的版本比上次启动的新）就返回要告诉用户的话，第一次装或者降级返回 nil。顺便记下这次的版本
    static func whatsNew(current: String, releases all: [Release], defaults: UserDefaults = .standard) -> String? {
        let previous = defaults.string(forKey: lastVersionKey)
        defaults.set(current, forKey: lastVersionKey)
        guard let previous, AppVersion.isNewer(current, than: previous) else { return nil }
        let baseline = defaults.string(forKey: updatedFromKey)
        // 同一天连着升级，说明从第一次升级前算起，即使没有再发通知也能看到全部改动。
        let from = UpdateNotificationGate.alreadySentToday(defaults: defaults)
            ? baseline.map { AppVersion.isNewer(previous, than: $0) ? $0 : previous } ?? previous
            : previous
        defaults.set(from, forKey: updatedFromKey)
        return summary(releases(all, after: from, upTo: current))
    }

    /// 「更新」页上列出的：从上次更新前的版本到现在的每一版；不知道从哪版更新上来的就只列这一版
    static func recent(current: String, releases all: [Release], defaults: UserDefaults = .standard) -> [Release] {
        if let previous = defaults.string(forKey: updatedFromKey) {
            let list = releases(all, after: previous, upTo: current)
            if !list.isEmpty {
                return list
            }
        }
        return all.filter { $0.version == current }
    }

    /// 未发布开发构建和测试版把累积章节映射到实际构建版本，保留下面的中间稳定版说明。
    static func forBuild(_ text: String, current: String) -> [Release] {
        guard let range = text.range(of: "(?m)^## [^\n]+", options: .regularExpression) else { return parse(text) }
        let first = String(text[range])
        let base = current.split(separator: "-", maxSplits: 1).first.map(String.init)
        guard first == "## 未发布" || first == "## Unreleased" || (current.contains("-") && heading(first)?.version == base) else { return parse(text) }
        return parse(text.replacingCharacters(in: range, with: "## \(current)"))
    }

    /// App 里带着的更新记录，按界面语言
    static let bundled: [Release] = {
        let chinese = load("CHANGELOG")
        return Localization.isChinese ? chinese : localized(chinese, english: load("CHANGELOG.en"))
    }()

    static func load(_ name: String) -> [Release] {
        guard let url = Bundle.main.url(forResource: name, withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return forBuild(text, current: UpdateChecker.currentVersion)
    }

    /// 有英文的版本换成英文，没有的保留中文
    static func localized(_ chinese: [Release], english: [Release]) -> [Release] {
        let byVersion = Dictionary(english.map { ($0.version, $0) }, uniquingKeysWith: { first, _ in first })
        return chinese.map { byVersion[$0.version] ?? $0 }
    }
}
