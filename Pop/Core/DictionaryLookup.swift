import Foundation
import CoreServices

/// 一次选区的查询结果。只由这张卡片持有，不保存查词记录。
struct DictionaryLookup: Sendable, Equatable {
    struct Entry: Sendable, Equatable {
        let query: String
        let definition: String
        let layout: DictionaryLayout

        var summary: String { layout.summary.isEmpty ? String(definition.prefix(120)) : layout.summary }
    }

    let term: String
    let whole: Entry?
    let parts: [Entry]

    var entries: [Entry] { whole.map { [$0] } ?? parts }
    var plainText: String {
        if let whole { return whole.definition }
        if !parts.isEmpty {
            return parts.map { $0.query + " — " + $0.summary }.joined(separator: "\n")
        }
        return String(localized: "系统词典里没有找到「\(term)」。可以在「词典」App 的设置里启用更多词典。")
    }

    static func url(for term: String) -> URL? {
        guard let encoded = term.addingPercentEncoding(withAllowedCharacters: .popURLValueAllowed) else { return nil }
        return URL(string: "dict://\(encoded)")
    }

    static func resolve(_ selection: LookupSelection, definition: (String) -> String?) -> Self {
        var attempted = Set<String>()
        func entry(_ query: String) -> Entry? {
            let query = query.precomposedStringWithCanonicalMapping
            guard !Task.isCancelled, attempted.insert(query).inserted,
                  let raw = definition(query), !raw.allSatisfy(\.isWhitespace) else { return nil }
            let layout = DictionaryLayout(raw, term: query)
            // 部分中文词典把 name、run 等当作拼音。只在检测到汉字词头和拼音时
            // 尝试用词形消歧，并要求返回的词头精确还原原词，避免误收邻近词条。
            if query.allSatisfy({ $0.isASCII }), let head = layout.headword, layout.pronunciation != nil,
               head.unicodeScalars.allSatisfy({ (0x3400...0x9FFF).contains($0.value) }) {
                guard query.count >= 3, query.allSatisfy(\.isLetter), query.dropFirst().allSatisfy(\.isLowercase),
                      !Task.isCancelled, let alternative = definition(query.lowercased() + "s") else { return nil }
                let checked = DictionaryLayout(alternative, term: query)
                guard checked.headword?.caseInsensitiveCompare(query) == .orderedSame else { return nil }
                return Entry(query: query, definition: alternative, layout: checked)
            }
            return Entry(query: query, definition: raw, layout: layout)
        }
        for query in selection.candidates {
            if let match = entry(query) {
                return Self(term: selection.term, whole: match, parts: [])
            }
        }
        var parts: [Entry] = []
        // 仅当整词/短语都未命中，才展示明确标出的组成词，限制词典调用和卡片体积。
        let tokens = selection.isPhrase ? selection.term.split(separator: " ").map(String.init) : selection.components
        if (2...6).contains(tokens.count) {
            for token in tokens {
                // HTTP2、ID2 只在分词区补查有意义的字母部分，数字仍保留在原文和译文输入中。
                let base = token.trimmingCharacters(in: .decimalDigits)
                guard let word = LookupSelection(base) else { continue }
                let candidates = base == token ? word.candidates : [token] + word.candidates
                for candidate in candidates {
                    if let match = entry(candidate) {
                        parts.append(match)
                        break
                    }
                }
            }
        }
        return Self(term: selection.term, whole: nil, parts: parts)
    }
}

/// 系统词典首次访问可能需要几十毫秒。串行查询，避免占用主线程与并发初始化。
actor LocalDictionary {
    static let shared = LocalDictionary()

    static func resolve(_ selection: LookupSelection) async -> DictionaryLookup {
        await shared.lookup(selection)
    }

    func lookup(_ selection: LookupSelection) -> DictionaryLookup {
        DictionaryLookup.resolve(selection) { query in
            let range = CFRange(location: 0, length: query.utf16.count)
            return DCSCopyTextDefinition(nil, query as CFString, range)?.takeRetainedValue() as String?
        }
    }
}
