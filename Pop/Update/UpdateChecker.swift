import Foundation

/// GitHub 上的一个发布版本，以及一键更新需要的附件。
struct ReleaseInfo: Equatable {
    var version: String
    var tag: String
    var title: String
    var pageURL: URL
    var notes: String
    var publishedAt: Date?
    var isPrerelease: Bool
    /// 一键更新下载的压缩包（Pop-版本号.zip）
    var archiveURL: URL?
    var archiveName: String?
    var archiveSize: Int?
    /// SHA256SUMS.txt：每行「哈希  文件名」
    var checksumsURL: URL?

    /// 有压缩包和校验文件才能在 Pop 里直接安装，否则只能去发布页手动下载。
    var canInstall: Bool { archiveURL != nil && checksumsURL != nil }
}

enum UpdateError: LocalizedError, Equatable {
    case server(Int)
    case badResponse
    case noArchive
    case checksumsMissing
    case checksumMismatch
    case extract(String)
    case appNotFound
    case wrongApp(String)
    case notInstallable(String)
    case install(String)
    case cancelledByUser
    /// macOS 不让替换（「App 管理」权限或者别的系统保护）
    case appManagement
    /// 新版本的签名和当前版本不是同一个证书
    case wrongSigner

    var errorDescription: String? {
        switch self {
        case .server(let code): return String(localized: "GitHub 返回了 \(code)")
        case .badResponse: return String(localized: "读不懂 GitHub 返回的内容")
        case .noArchive: return String(localized: "这个版本没有可以直接安装的附件，请到发布页手动下载")
        case .checksumsMissing: return String(localized: "校验文件里没有这个附件的校验和")
        case .checksumMismatch: return String(localized: "下载的文件校验和不对，可能没下载完整或者被篡改了")
        case .extract(let text): return String(localized: "解压失败：\(text)")
        case .appNotFound: return String(localized: "压缩包里没有 Pop.app")
        case .wrongApp(let text): return String(localized: "下载的程序不对：\(text)")
        case .notInstallable(let text): return text
        case .install(let text): return String(localized: "替换程序失败：\(text)")
        case .cancelledByUser: return String(localized: "已取消授权，Pop 没有改动")
        case .appManagement: return String(localized: "macOS 不允许 Pop 替换自己：到「系统设置 → 隐私与安全性 → App 管理」里打开 Pop，再点重试")
        case .wrongSigner: return String(localized: "新版本和当前版本不是用同一个证书签名的，为了安全没有安装。可以到发布页确认后手动下载")
        }
    }
}

/// 从 GitHub Releases 检查新版本。
enum UpdateChecker {
    static let repository = "whrss9527/pop"
    static let checksumsName = "SHA256SUMS.txt"
    /// 测试用：指向一个返回 GitHub releases 格式 JSON 的地址（数组或单个发布都行），就能在本机假装发布新版本。
    static let overrideVariable = "POP_UPDATE_URL"

    static var releasesPageURL: URL {
        URL(string: "https://github.com/\(repository)/releases")!
    }

    static var overrideURL: URL? {
        ProcessInfo.processInfo.environment[overrideVariable].flatMap(URL.init(string:))
    }

    /// 测试版（预发布）也要能收到，所以查发布列表，而不是只返回正式版的 releases/latest。
    static var apiURL: URL {
        overrideURL ?? URL(string: "https://api.github.com/repos/\(repository)/releases?per_page=20")!
    }

    static var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.0.0"
    }

    static var userAgent: String { "Pop/\(currentVersion) (macOS)" }

    /// 最新的可用版本；includePrereleases 为 false 时跳过测试版。一个发布都没有时返回 nil。
    static func latest(includePrereleases: Bool) async throws -> ReleaseInfo? {
        let data = try await fetch(apiURL, accept: "application/vnd.github+json")
        guard let releases = parseReleases(data) else { throw UpdateError.badResponse }
        return newest(releases, includePrereleases: includePrereleases)
    }

    /// 新版本标签上的更新记录。走 API 而不是 raw.githubusercontent.com：有些网络连不上后者。
    static func changelogURL(tag: String, file: String = "CHANGELOG.md") -> URL? {
        var components = URLComponents(string: "https://api.github.com/repos/\(repository)/contents/\(file)")
        components?.queryItems = [URLQueryItem(name: "ref", value: tag)]
        return components?.url
    }

    /// 比 current 新、不比 release 新的每一版的更新记录，新的在前。英文界面再取英文的记录，有英文的版本换成英文。
    /// 设了 POP_UPDATE_URL 时不联网，返回空。
    static func changes(since current: String, upTo release: ReleaseInfo,
                        english: Bool = !Localization.isChinese) async throws -> [Changelog.Release] {
        guard overrideURL == nil, let url = changelogURL(tag: release.tag) else { return [] }
        let data = try await fetch(url, accept: "application/vnd.github.raw")
        let chinese = changes(in: String(decoding: data, as: UTF8.self), since: current, upTo: release.version)
        // 0.74.0 以前的标签上没有英文的记录，取不到就用中文的
        guard english, let englishURL = changelogURL(tag: release.tag, file: "CHANGELOG.en.md"),
              let englishData = try? await fetch(englishURL, accept: "application/vnd.github.raw") else { return chinese }
        let translated = changes(in: String(decoding: englishData, as: UTF8.self), since: current, upTo: release.version)
        return Changelog.localized(chinese, english: translated)
    }

    /// 测试版标签上的「未发布」章节算作这个测试版自己的记录。
    static func changes(in changelog: String, since current: String, upTo version: String) -> [Changelog.Release] {
        Changelog.releases(Changelog.forBuild(changelog, current: version), after: current, upTo: version)
    }

    private static func fetch(_ url: URL, accept: String) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw UpdateError.server(http.statusCode)
        }
        return data
    }

    /// 解析 GitHub releases 接口的 JSON：发布列表（数组）或单个发布（对象）都可以。草稿会被跳过。
    static func parseReleases(_ data: Data) -> [ReleaseInfo]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        if let list = json as? [[String: Any]] {
            return list.compactMap(parseRelease)
        }
        if let single = json as? [String: Any] {
            return [parseRelease(single)].compactMap { $0 }
        }
        return nil
    }

    static func parseRelease(_ json: [String: Any]) -> ReleaseInfo? {
        guard let tag = json["tag_name"] as? String, !tag.isEmpty, (json["draft"] as? Bool) != true else { return nil }
        let version = tag.hasPrefix("v") || tag.hasPrefix("V") ? String(tag.dropFirst()) : tag
        let assets = (json["assets"] as? [[String: Any]]) ?? []
        func name(_ asset: [String: Any]) -> String { (asset["name"] as? String) ?? "" }
        // 压缩包：Pop 开头的 .zip，优先文件名里带版本号的那个
        let archives = assets.filter {
            let lower = name($0).lowercased()
            return lower.hasPrefix("pop") && lower.hasSuffix(".zip")
        }
        let archive = archives.first { name($0).contains(version) } ?? archives.first
        let checksums = assets.first { name($0) == checksumsName }
        let publishedAt = (json["published_at"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
        return ReleaseInfo(
            version: version,
            tag: tag,
            title: (json["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Pop \(version)",
            pageURL: (json["html_url"] as? String).flatMap(URL.init(string:)) ?? releasesPageURL,
            notes: (json["body"] as? String) ?? "",
            publishedAt: publishedAt,
            isPrerelease: (json["prerelease"] as? Bool) ?? false,
            archiveURL: archive.flatMap { ($0["browser_download_url"] as? String).flatMap(URL.init(string:)) },
            archiveName: archive.map(name),
            archiveSize: archive?["size"] as? Int,
            checksumsURL: checksums.flatMap { ($0["browser_download_url"] as? String).flatMap(URL.init(string:)) }
        )
    }

    static func newest(_ releases: [ReleaseInfo], includePrereleases: Bool) -> ReleaseInfo? {
        var best: ReleaseInfo?
        for release in releases where includePrereleases || !release.isPrerelease {
            if let current = best, !isNewer(release.version, than: current.version) { continue }
            best = release
        }
        return best
    }

    /// first 比 second 新时返回 true。数字逐段比较；带 -beta 之类后缀的比同号的正式版旧。
    static func isNewer(_ first: String, than second: String) -> Bool {
        let a = components(first)
        let b = components(second)
        for index in 0..<max(a.numbers.count, b.numbers.count) {
            let x = index < a.numbers.count ? a.numbers[index] : 0
            let y = index < b.numbers.count ? b.numbers[index] : 0
            if x != y { return x > y }
        }
        if a.prerelease.isEmpty || b.prerelease.isEmpty {
            return a.prerelease.isEmpty && !b.prerelease.isEmpty
        }
        for (x, y) in zip(a.prerelease, b.prerelease) where x != y {
            switch (Int(x), Int(y)) {
            case (let lhs?, let rhs?): return lhs > rhs
            case (_?, nil): return false
            case (nil, _?): return true
            case (nil, nil): return x > y
            }
        }
        return a.prerelease.count > b.prerelease.count
    }

    private static func components(_ version: String) -> (numbers: [Int], prerelease: [String]) {
        var text = version.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("v") || text.hasPrefix("V") {
            text.removeFirst()
        }
        text = String(text.split(separator: "+", maxSplits: 1).first ?? "")
        let parts = text.split(separator: "-", maxSplits: 1)
        let numbers = (parts.first ?? "").split(separator: ".").map { Int($0) ?? 0 }
        return (numbers, parts.count > 1 ? parts[1].split(separator: ".").map(String.init) : [])
    }
}
