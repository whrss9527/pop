import Foundation

/// 词典、划词翻译和单词路由共用的选区。只处理短文本，不访问系统词库或应用设置。
struct LookupSelection: Equatable, Sendable {
    let term: String
    let components: [String]
    let isIdentifier: Bool
    private let hyphenated: String?
    /// 用于自动路由，显式查词仍可以查询短语、单字母和其他语种。
    let isWord: Bool
    var isPhrase: Bool { term.contains(" ") }
    var expanded: String? { components.isEmpty ? nil : components.joined(separator: " ") }

    init?(_ raw: String) {
        guard raw.utf8.count <= 512, let text = Self.clean(raw), text.count <= 60 else { return nil }
        let words = text.split(separator: " ")
        // 仅接受短标识符中的数字。长字母数字串沿用令牌保护，避免误送给翻译。
        let hasNumber = text.contains(where: \.isNumber)
        if hasNumber, text.utf8.count >= 16 || words.count != 1 { return nil }
        guard (1...6).contains(words.count), words.allSatisfy(Self.validWord) else { return nil }
        let profile = ScriptProfile(text)
        guard profile.han + profile.kana + profile.hangul <= 16 else { return nil }
        term = text
        // PDF 里的硬连字符可能属于复合词。先查拼接形式，再尝试保留原连字符。
        if raw.contains(where: \.isNewline), raw.contains("-") || raw.contains("‐") || raw.contains("‑"),
           let alternate = Self.clean(raw, keepHyphens: true), alternate != text, alternate.count <= 60 {
            hyphenated = alternate
        } else {
            hyphenated = nil
        }
        isWord = words.count == 1 && text.count <= 40 && (profile.han > 0
            ? profile.han == text.count && profile.han <= 8
            : text.count >= 2 && profile.kana == 0 && profile.hangul == 0)

        // 短语保持整句。单个标识符与连字符复合词可供界面展示拆分结果。
        let tokens = words.count == 1 ? text.split(whereSeparator: Self.isSeparator) : []
        let parts = tokens.flatMap(Self.splitCase)
        if hasNumber && !Self.names.contains(text) {
            guard parts.count > 1, parts.contains(where: { $0.allSatisfy(\.isLetter) }),
                  text.filter(\.isNumber).count <= 3 else { return nil }
        }
        components = parts.count > 1 ? parts : []
        isIdentifier = words.count == 1 && (text.contains("_") || parts.count > tokens.count)
    }

    /// 依次查原词、常见排印变体、所有格原形和拆词后的完整短语。不能拿子词释义冒充整词。
    var candidates: [String] {
        var result = [term]
        func add(_ value: String) {
            if !result.contains(value) { result.append(value) }
        }
        let plain = String(term.map { character -> Character in
            if character == "’" { return "'" }
            if Self.isSeparator(character) && character != "_" { return "-" }
            return character
        }).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        add(plain)
        if let hyphenated { add(hyphenated) }
        // U.S. ➝ US，不能变成 us。小写 e.g. 和 i.e. 省略点后容易误命中，保留原样。
        if plain.contains("."), Self.isAbbreviation(plain[...]), plain.allSatisfy({ $0 == "." || $0.isUppercase }) {
            add(plain.filter { $0 != "." })
        }
        var base = plain
        if !isPhrase && plain.lowercased().hasSuffix("'s") {
            let stem = String(plain.dropLast(2))
            let contractions = ["it", "he", "she", "that", "there", "what", "where", "who", "how", "let", "here", "when", "why"]
            if stem.count >= 2 && !contractions.contains(stem.lowercased()) {
                base = stem
                add(base)
            }
        }
        // 只对句首大写的普通单词或短语回退。US、iPhone、O'Reilly 等不整体转小写。
        if base.first?.isUppercase == true, base.dropFirst().first?.isLowercase == true,
           base.dropFirst().allSatisfy({ $0.isLowercase || $0 == "'" || $0 == "-" || $0 == " " }) {
            add(base.lowercased())
        }
        if let expanded { add(expanded) }
        return result
    }

    private static func clean(_ raw: String, keepHyphens: Bool = false) -> String? {
        var text = raw
        // 只展开 PDF 常见的拉丁排印连字，避免全局兼容分解改写符号和数字。
        if text.unicodeScalars.contains(where: { (0xFB00...0xFB06).contains($0.value) }) {
            text = text.unicodeScalars.map { scalar in
                (0xFB00...0xFB06).contains(scalar.value)
                    ? String(scalar).decomposedStringWithCompatibilityMapping : String(scalar)
            }.joined()
        }
        if text.contains(where: \.isNewline) {
            // PDF 软连字符可能后接缩进换行。可见连字符只在续行以小写字母开头时消除。
            guard text.range(of: #"\R\h*\R"#, options: .regularExpression) == nil else { return nil }
            text = text.replacingOccurrences(of: #"(?<=\p{L})\x{00AD}\h*\R\h*(?=\p{L})"#,
                                             with: "", options: .regularExpression)
            text = text.replacingOccurrences(of: #"(?<=\p{L})[-‐‑]\h*\R\h*(?=\p{Ll})"#,
                                             with: keepHyphens ? "-" : "", options: .regularExpression)
        }
        if text.contains("\u{AD}") { text.removeAll { $0 == "\u{AD}" } }
        if text.contains(where: \.isWhitespace) {
            text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let slice = unwrapped(text)
        return slice.isEmpty ? nil : String(slice)
    }

    /// 可见连字符可能属于原词，只提供可逆预览。软连字符是排版标记，可默认合并。
    func rejoinedInput(in raw: String, matching query: String? = nil) -> String? {
        guard isWord, !isIdentifier, raw.contains(where: \.isNewline) else { return nil }
        let body = Self.unwrapped(raw)
        guard body.contains(where: \.isNewline), hyphenated != nil || body.contains("\u{AD}") else { return nil }
        // 只接受从当前原文推导出的两种拼写，不让任意词典词头改写选区。
        let word = hyphenated.flatMap { $0 == query ? $0 : nil } ?? term
        return raw.replacingCharacters(in: body.startIndex..<body.endIndex, with: word)
    }

    var hasHardBreak: Bool { hyphenated != nil }

    /// 词头可能经过连字展开或跨行拼接。用原文的边界替换，保留原始标点和空白。
    func expandedInput(in raw: String) -> String? {
        guard let expanded else { return nil }
        let body = Self.unwrapped(raw)
        return raw.replacingCharacters(in: body.startIndex..<body.endIndex, with: expanded)
    }

    private static func unwrapped(_ text: String) -> Substring {
        var slice = text[...]
        let punctuation = " ,!?;:¿¡，。！？；：、…—–\"'“”‘’«»「」『』《》\u{200B}\u{FEFF}"
        while let first = slice.first, let last = slice.last {
            if first.isWhitespace || punctuation.contains(first) { slice.removeFirst() }
            else if last.isWhitespace || punctuation.contains(last) || (last == "." && !isAbbreviation(slice)) { slice.removeLast() }
            else if slice.startIndex != slice.index(before: slice.endIndex),
                    ["()", "[]", "（）", "【】", "``"].contains(String([first, last])) {
                slice.removeFirst()
                slice.removeLast()
            } else { break }
        }
        return slice
    }

    private static func isSeparator(_ c: Character) -> Bool {
        c == "_" || c == "-" || c == "‐" || c == "‑"
    }

    private static func isAbbreviation(_ text: Substring) -> Bool {
        guard text.utf8.count <= 12, text.contains(".") else { return false }
        let dotted = text.last == "."
        let pieces = (dotted ? text.dropLast() : text).split(separator: ".", omittingEmptySubsequences: false)
        return (2...6).contains(pieces.count) && pieces.allSatisfy {
            $0.count == 1 && $0.first?.isLetter == true && (dotted || $0.first?.isUppercase == true)
        }
    }

    private static func validWord(_ word: Substring) -> Bool {
        if ["C++", "C#", "F#", ".NET"].contains(word.uppercased()) || isAbbreviation(word) { return true }
        let pieces = word.split(separator: "_")
        return !pieces.isEmpty && pieces.allSatisfy { piece in
            if piece.allSatisfy({ $0.isASCII && $0.isNumber }) { return true }
            var afterLetter = false
            for c in piece {
                if c.isLetter { afterLetter = true }
                else if afterLetter && c.isASCII && c.isNumber { continue }
                else if afterLetter && (isSeparator(c) || c == "'" || c == "’") { afterLetter = false }
                else { return false }
            }
            return afterLetter
        }
    }

    // 避免把常用产品名拆成单个字母或平台后缀。较长名称放前面。
    var isProductName: Bool { Self.names.contains(term) }

    private static let names = [
        "IPv4", "IPv6", "OAuth2", "OAuth", "SQLite", "GraphQL", "OpenID", "WiFi", "WebSocket",
        "GitHub", "SwiftUI", "JavaScript", "TypeScript", "OpenAI", "YouTube", "ChatGPT",
        "iPadOS", "watchOS", "visionOS", "macOS", "tvOS", "iOS", "iPhone", "iPad", "iPod", "iMac", "iCloud", "eBay"
    ]

    private static let namesByInitial = Dictionary(grouping: names, by: { $0[$0.startIndex] })

    private static func splitCase(_ token: Substring) -> [String] {
        guard token.allSatisfy({ $0.isUppercase || $0.isLowercase || ($0.isASCII && $0.isNumber) }) else {
            return [String(token)]
        }
        guard token.contains(where: \.isUppercase) else { return [String(token)] }
        let letters = Array(token)
        var result: [String] = []
        var start = 0
        while start < letters.count {
            // 每到一个实际词边界都检查产品名，包括 setGitHubURL 中间的 GitHub。
            if let name = namesByInitial[letters[start]]?.first(where: { name in
                let end = start + name.count
                return (end == letters.count || (end < letters.count && letters[end].isUppercase))
                    && letters[start...].starts(with: name)
            }) {
                result.append(name)
                start += name.count
                continue
            }
            var end = start + 1
            while end < letters.count {
                if letters[end].isUppercase,
                   letters[end - 1].isLowercase || letters[end - 1].isNumber
                    || (end + 1 < letters.count && letters[end + 1].isLowercase) { break }
                end += 1
            }
            result.append(String(letters[start..<end]))
            start = end
        }
        return result
    }
}
