import Foundation

/// 系统词典只返回纯文本。只解析有明确标记的结构，不修改用于复制的原文。
struct DictionaryLayout: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case heading, sense, example, body }

    struct Line: Equatable, Sendable {
        let text: String
        let kind: Kind

        /// 保留原文，把标号或词性作为独立列展示，换行时正文仍然对齐。
        var label: String? {
            guard let first = text.first else { return nil }
            if kind == .sense && isSense(first) { return String(first) }
            if kind == .sense && first.isASCII && first.isNumber {
                let digits = text.prefix(2).prefix(while: \.isNumber)
                if text.dropFirst(digits.count).first?.isWhitespace == true { return String(digits) }
            }
            guard kind != .example, first.isASCII else { return nil }
            let title = heading(text[...]) ? 3 : 0
            let words = text.dropFirst(title).prefix(42).split(maxSplits: 2, whereSeparator: \.isWhitespace)
            guard let word = words.first, grammar.contains(word) else { return nil }
            let end = words.count > 1 && grammar.contains(words[1]) ? words[1].endIndex : word.endIndex
            return String(text[..<end])
        }
    }

    let pronunciation: String?
    let headword: String?
    let summary: String
    let preview: String
    let lines: [Line]
    let truncated: Bool
    let canHideExamples: Bool

    func displayedLines(showExamples: Bool) -> [Line] {
        showExamples || !canHideExamples ? lines : lines.filter { $0.kind != .example }
    }

    init(_ definition: String, term: String) {
        // 先截取再解析。词典里的常见动词有时有数万字，不能对整篇文本反复替换。
        var definition = definition
        definition.makeContiguousUTF8()
        let end = definition.index(definition.startIndex, offsetBy: 12_000, limitedBy: definition.endIndex) ?? definition.endIndex
        var body = definition[..<end].drop(while: \.isWhitespace)
        let header = Self.takeHeader(from: &body, term: term)
        headword = header.word
        pronunciation = header.sound
        // 一些英英词库只用阿拉伯数字分隔义项。双语词典的例句也有数字，仍按明确标记解析。
        let english = header.word?.first?.isASCII == true
            && header.sound?.hasPrefix("BrE ") != true && header.sound?.hasPrefix("AmE ") != true
            && !Self.heading(body.drop(while: \.isWhitespace))
        let result = Self.split(body, english: english)
        lines = result.lines
        canHideExamples = result.lines.contains { $0.kind == .example }
            && result.lines.contains { $0.kind == .sense || $0.kind == .body }
        truncated = result.overflow || end < definition.endIndex
        // 避免把「→ the Times」或「（學）」这样的跳转和异体字单独存进生词本。
        let first = lines.first { $0.kind == .sense || ($0.kind == .body && !$0.text.hasPrefix("→")) }
            ?? lines.first { $0.kind == .body || $0.kind == .example }
        let meaning = (first?.text ?? "").drop { $0.isWhitespace || Self.isSense($0) || Self.isExample($0) }
        summary = Self.abbreviate(meaning)
        preview = english ? Self.compactPreview(meaning, fallback: summary) : summary
    }

    private static func abbreviate(_ text: Substring) -> String {
        let prefix = text.prefix(121)
        return prefix.count > 120 ? String(prefix.prefix(119)) + "…" : String(prefix)
    }

    /// 两行预览先给释义。仅对已识别的英文词条跳过明确的变体和编号，保留完整词典与收藏文本。
    private static func compactPreview(_ meaning: Substring, fallback: String) -> String {
        var text = meaning.prefix(320)
        if text.hasPrefix("(also "), let close = text.firstIndex(of: ")") {
            text = text[text.index(after: close)...].drop(while: \.isWhitespace)
        }
        guard startsGrammar(text) else { return fallback }
        let label = text.prefix { !$0.isWhitespace }
        var body = text[label.endIndex...].drop(while: \.isWhitespace)
        if label == "verb", body.first == "(", let close = body.firstIndex(of: ")"),
           body[..<close].contains(",") {
            let tail = body[body.index(after: close)...].drop(while: \.isWhitespace)
            if tail.hasPrefix("1 ") { body = tail }
        }
        if body.hasPrefix("1 "), body.dropFirst(2).first?.isLetter == true { body = body.dropFirst(2) }
        guard !body.isEmpty else { return fallback }
        return abbreviate((String(label) + " " + body)[...])
    }

    /// 只看开头，避免把例句里的竖线、普通句子的第一个单词误当词头。
    private static func takeHeader(from body: inout Substring, term: String) -> (word: String?, sound: String?) {
        let prefix = body.prefix(384)
        let first = prefix.prefix { !$0.isNewline }
        let parts = first.split(whereSeparator: \.isWhitespace)
        guard let word = parts.first else { return (nil, nil) }

        // 中文词典可能通过拼音命中，如 Name 查到「那么 nàme」。保留实际词头供调用者辨别。
        if parts.count >= 2, word.unicodeScalars.allSatisfy({ (0x3400...0x9FFF).contains($0.value) }) {
            let pinyin = parts[1]
            if pinyin.contains(where: { "āáǎàēéěèīíǐìōóǒòūúǔùǖǘǚǜńňǹḿ".contains($0) }),
               pinyin.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "’" }) {
                body = body[pinyin.endIndex...]
                return (String(word), String(pinyin))
            }
        }

        let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
        if let open = first.firstIndex(of: "|"),
           let close = first[first.index(after: open)...].firstIndex(of: "|") {
            let title = first[..<open].trimmingCharacters(in: .whitespaces)
            let sound = first[first.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
            let rest = prefix[first.index(after: close)...].drop(while: \.isWhitespace)
            // 允许词形、重音和空格变化，如 cats → cat、café → cafe、take off → take-off。
            // 中文辞书里也用 | 分隔例句，不能把任意两根竖线当音标。
            let titleParts = title.split(separator: " ")
            let base = titleParts.first.map(String.init) ?? ""
            // 分词性标音的词条可能以“use A. noun | … |”开头，词性不可并入词头。
            let titleTail = title.dropFirst(base.count).drop(while: \.isWhitespace)
            if base.caseInsensitiveCompare(query) == .orderedSame, heading(titleTail) || startsGrammar(titleTail) {
                body = body[parts[0].endIndex...]
                return (base, nil)
            }
            let hasSuffix = titleParts.count == 2 && (titleParts[1].allSatisfy(\.isNumber)
                || titleParts[1].replacingOccurrences(of: "·", with: "").caseInsensitiveCompare(base) == .orderedSame)
            var word = hasSuffix && base.caseInsensitiveCompare(query) == .orderedSame ? base : title
            // 英英词典也会把多词词头和断音重复在一起，如 camel case cam·el case。
            if titleParts.count >= 4, titleParts.count.isMultiple(of: 2), title.contains("·") {
                let half = titleParts.count / 2
                let phrase = titleParts.prefix(half).joined(separator: " ")
                let syllables = titleParts.suffix(half).joined(separator: " ").replacingOccurrences(of: "·", with: "")
                if phrase.caseInsensitiveCompare(syllables) == .orderedSame { word = phrase }
            }
            if !title.isEmpty, title.count <= 80, !sound.isEmpty,
               title.first?.isLetter == true,
               sound.hasPrefix("BrE ") || sound.hasPrefix("AmE ") ||
               sound.unicodeScalars.contains(where: { (0x0250...0x02FF).contains($0.value) }) ||
               (word.caseInsensitiveCompare(query) == .orderedSame && startsGrammar(rest)) {
                body = body[first.index(after: close)...]
                return (word, sound)
            }
        }

        // 技术词典通常独占一行。无音标的普通词条只在跟着词性时取词头。
        let title = first.trimmingCharacters(in: .whitespaces)
        if first.endIndex < prefix.endIndex, title.caseInsensitiveCompare(query) == .orderedSame {
            body = body[first.endIndex...]
            return (title, nil)
        }
        if word.caseInsensitiveCompare(query) == .orderedSame,
           startsGrammar(first[word.endIndex...].drop(while: \.isWhitespace)) {
            body = body[word.endIndex...]
            return (String(word), nil)
        }
        return (nil, nil)
    }

    private static let grammar: Set<Substring> = [
        "noun", "verb", "adjective", "adverb", "pronoun", "preposition", "conjunction", "determiner",
        "interjection", "exclamation", "abbreviation", "prefix", "suffix", "article", "plural", "singular",
        "transitive", "intransitive", "possessive", "phrasal", "auxiliary", "modal", "proper", "名", "动", "形", "副", "代"
    ]

    private static func startsGrammar(_ text: Substring) -> Bool {
        grammar.contains(text.prefix(20).prefix { !$0.isWhitespace })
    }

    private static func isSense(_ c: Character) -> Bool {
        guard !c.isASCII, let value = c.unicodeScalars.first?.value else { return false }
        return isSenseScalar(value)
    }

    private static func isSenseScalar(_ value: UInt32) -> Bool {
        switch value {
        case 0x2022: return true // 英英词典中的 • 常是独立的补充义项
        case 0x2460...0x2473, 0x3251...0x325F, 0x32B1...0x32BF, 0x2776...0x277F: return true
        default: return false
        }
    }

    private static func isExample(_ c: Character) -> Bool {
        guard !c.isASCII, let value = c.unicodeScalars.first?.value else { return false }
        return isExampleScalar(value)
    }

    private static func isExampleScalar(_ value: UInt32) -> Bool {
        value == 0x25B8 || value == 0x25B6
    }

    /// 只识别带词性的 “A. noun” 等标题，保留人名缩写、句号、年份和小数。
    private static func heading(_ text: Substring) -> Bool {
        guard let initial = text.first, initial.isASCII, initial.isUppercase, text.dropFirst().hasPrefix(". ") else {
            return false
        }
        return startsGrammar(text.dropFirst(3))
    }

    private static let sections = ["PHRASAL VERBS ", "PHRASES ", "DERIVATIVES ", "ORIGIN ", "USAGE "]

    private static func split(_ body: Substring, english: Bool) -> (lines: [Line], overflow: Bool) {
        var lines = [Line]()
        var start = body.startIndex
        func append(until end: String.Index) -> Bool {
            let part = body[start..<end].drop(while: \.isWhitespace)
            guard let first = part.first else { return true }
            guard lines.count < 200 else { return false }
            let text = part.trimmingCharacters(in: .whitespacesAndNewlines)
            let kind: Kind
            if isSense(first) || (english && first.isASCII && first.isNumber && text.prefix(3).contains(" ")) {
                kind = .sense
            } else if isExample(first) {
                kind = .example
            } else if grammar.contains(text[...]) || (end < body.endIndex && isSense(body[end])
                        && text.hasPrefix("（") && text.hasSuffix("）")) {
                kind = .heading
            } else if heading(part) {
                // 有些词性后面直接跟释义，没有圈号。整行仍可作为第一条释义。
                let beforeSense = end < body.endIndex && isSense(body[end])
                let onlyGrammar = text.dropFirst(3).split(whereSeparator: \.isWhitespace).allSatisfy { grammar.contains($0) }
                kind = beforeSense || onlyGrammar ? .heading : .sense
            } else { kind = .body }
            lines.append(Line(text: text, kind: kind))
            return true
        }
        // 只在潜在分隔符上解析字素。正文里的汉字、拼音和英文无需逐个解析。
        let scalars = body.unicodeScalars
        var boundary = true
        var previous: UInt32 = 0
        var nextSense = 0
        for index in scalars.indices where index >= start {
            let scalar = scalars[index]
            let value = scalar.value
            let newline = (10...13).contains(value) || value == 0x85 || value == 0x2028 || value == 0x2029
            let possibleHeading = boundary && (65...90).contains(value)
            // 仅识别英英词典中的独立章节和顺序编号。年份、小数和例句里的数量不换行。
            let afterStop = previous == 46 && boundary
            if english && boundary && index.samePosition(in: body.base) != nil {
                if possibleHeading, let section = sections.first(where: { body[index...].hasPrefix($0) }) {
                    guard append(until: index), lines.count < 200 else { return (lines, true) }
                    lines.append(Line(text: String(section.dropLast()), kind: .heading))
                    start = body.index(index, offsetBy: section.count - 1)
                    nextSense = 0
                    previous = 0
                    continue
                }
                if afterStop && (97...122).contains(value), startsGrammar(body[index...]), !heading(body[start...]) {
                    guard append(until: index) else { return (lines, true) }
                    start = index
                    nextSense = 0
                } else if (49...57).contains(value), (nextSense == 0 || afterStop) {
                    let prefix = body[index...].prefix(3)
                    let digits = prefix.prefix { $0.isASCII && $0.isNumber }
                    if prefix.dropFirst(digits.count).first?.isWhitespace == true,
                       let number = Int(digits) {
                        if number == 1 && nextSense == 0 && startsGrammar(body[start..<index].drop(while: \.isWhitespace)) {
                            nextSense = 2
                        } else if number == nextSense {
                            guard append(until: index) else { return (lines, true) }
                            start = index
                            nextSense += 1
                        }
                    }
                }
            }
            boundary = scalar.properties.isWhitespace
            if !boundary { previous = value }
            guard newline || isSenseScalar(value) || isExampleScalar(value) || possibleHeading,
                  index.samePosition(in: body.base) != nil else { continue }
            if possibleHeading && !heading(body[index...]) { continue }
            guard append(until: index) else { return (lines, true) }
            start = newline ? body.index(after: index) : index
        }
        let complete = append(until: body.endIndex)
        return (lines, !complete)
    }
}
