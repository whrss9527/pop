import Foundation
import NaturalLanguage
import UniformTypeIdentifiers

/// 把原始选中内容归类，供分发规则和插件匹配使用。
enum ContentClassifier {
    static func classify(_ selection: SelectionContent) -> ClassifiedContent {
        switch selection {
        case .none:
            return .empty
        case .image:
            return ClassifiedContent(selection: selection, kinds: [.image], text: nil, language: nil, url: nil, files: [])
        case .files(let urls):
            guard !urls.isEmpty else { return .empty }
            var kinds: Set<ContentKind> = [.files]
            if urls.allSatisfy(isImageFile) {
                kinds.insert(.imageFile)
            }
            return ClassifiedContent(selection: selection, kinds: kinds, text: nil, language: nil, url: nil, files: urls)
        case .text(let raw):
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return .empty }
            return classifyText(text)
        }
    }

    /// 很长的文字（10 万字节以上）算长：识别、数字数、看每个功能能不能处理都放到后台
    static let longTextBytes = 100_000

    /// 选中了很长的文字（整份日志、几 MB 的 JSON）时要看好一会儿：识别内容、数字数、看 catalog 里每个功能能不能处理
    /// 都放到后台，免得卡住圆盘。短的照旧当场看
    static func classifyOffMain(_ selection: SelectionContent, catalog: [PluginInfo]) async -> ClassifiedContent {
        guard case .text(let text) = selection, text.utf8.count > longTextBytes else { return classify(selection) }
        return await runInBackground {
            var content = classify(selection)
            guard let classified = content.text else { return content }
            var handled: [String: Bool] = [:]
            for info in catalog where handled[info.id] == nil {
                handled[info.id] = info.canHandle(content)
            }
            content.checked = CheckedLongText(characterCount: classified.count, handled: handled)
            return content
        }
    }

    private static func classifyText(_ text: String) -> ClassifiedContent {
        var content = ClassifiedContent(selection: .text(text), kinds: [.text], text: text, language: nil, url: nil, files: [])

        // 结构化文本（链接、JSON、颜色、时间、带单位的数值、数字、算式、路径）不再算作自然语言，避免被「外文直接翻译」误触发。
        if let url = detectLink(text) {
            content.url = url
            content.kinds.insert(url.scheme?.lowercased() == "mailto" ? .email : .url)
        } else if JSONFormatter.isJSON(text) {
            content.kinds.insert(.json)
        } else if ColorValue.parse(text) != nil {
            content.kinds.insert(.color)
        } else if TimestampConverter.date(from: text) != nil {
            content.kinds.insert(.timestamp)
        } else if let path = detectFilePath(text) {
            content.files = [path]
            content.kinds.insert(.files)
            if isImageFile(path) {
                content.kinds.insert(.imageFile)
            }
        } else if DateParser.parse(text) != nil {
            content.kinds.insert(.dateTime)
        } else if UnitConverter.parse(text) != nil {
            content.kinds.insert(.measurement)
        } else if NumberConverter.parse(text) != nil {
            content.kinds.insert(.number)
        } else if looksLikeMath(text) {
            content.kinds.insert(.math)
        } else if ColorContrast.isColorPair(text) {
            // 两个颜色（文字和背景）：只当普通文字，不算外文（免得被「外文直接翻译」接走）
        } else if looksLikeToken(text) {
            // 令牌、哈希、密钥这类串只当普通文字，不算外文（免得被「外文直接翻译」接走）
        } else if XMLFormatter.isXML(text) || SQLFormatter.looksLikeSQL(text) {
            // XML、SQL 这类代码也只当普通文字
        } else {
            let profile = ScriptProfile(text)
            if profile.hasLetters {
                let lookup = LookupSelection(text)
                content.kinds.insert(profile.isChinese ? .chineseText : .foreignText)
                content.language = dominantLanguage(text, profile: profile, lookup: lookup)
                if lookup?.isWord == true { content.kinds.insert(.word) }
            }
        }
        return content
    }

    /// 没有空白、又长又混着字母和数字的串：JWT、哈希、API Key、提交号、订单号……
    static func looksLikeToken(_ text: String) -> Bool {
        guard text.count >= 16, !text.contains(where: \.isWhitespace) else { return false }
        return text.contains(where: { $0.isASCII && $0.isNumber }) && text.contains(where: { $0.isASCII && $0.isLetter })
            && ScriptProfile(text).han == 0
    }

    /// 与词典共用短选区的清理和分词规则，不修改原始选区。
    static func isSingleWord(_ text: String) -> Bool {
        LookupSelection(text)?.isWord == true
    }

    /// 选中的是一个本机上存在的路径（/ 或 ~/ 开头）。
    static func detectFilePath(_ text: String) -> URL? {
        guard text.count < 1024, text.hasPrefix("/") || text.hasPrefix("~/"), !text.contains(where: \.isNewline) else { return nil }
        let path = (text as NSString).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    static func isImageFile(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }

    /// 整段文字是一个链接或邮箱时返回对应 URL。
    /// 只认带协议头、www. 开头或邮箱，避免把 README.md、main.py 这类文件名当成域名。
    static func detectLink(_ text: String) -> URL? {
        guard text.count < 2048, !text.contains(where: { $0.isWhitespace }) else { return nil }
        let lowered = text.lowercased()
        let explicit = lowered.contains("://") || lowered.hasPrefix("www.") || lowered.hasPrefix("mailto:") || text.contains("@")
        guard explicit,
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = detector.firstMatch(in: text, options: [], range: range),
              match.range == range else { return nil }
        return match.url
    }

    /// 形如 `1+2*3`、`(3.5 - 1) / 2`、`200*15%` 的算式。
    /// 只有减号或斜杠、且没有空格的串（2026-09-28、138-0000-0000、9/28）当作日期或编号。
    static func looksLikeMath(_ text: String) -> Bool {
        guard text.count <= 200 else { return false }
        let chars = Calculator.normalize(text)
        guard chars.count >= 3 else { return false }
        let binaryOperators: Set<Character> = ["+", "-", "*", "/", "^"]
        let allowed = chars.allSatisfy { ($0.isASCII && $0.isNumber) || binaryOperators.contains($0) || "%.()".contains($0) }
        guard allowed, chars.contains(where: { $0.isASCII && $0.isNumber }) else { return false }
        let operators = chars.dropFirst().filter { binaryOperators.contains($0) }
        guard !operators.isEmpty else { return false }
        let looksLikeIdentifier = !text.contains(" ") && !chars.contains("(")
            && (operators.allSatisfy { $0 == "-" } || operators.allSatisfy { $0 == "/" })
        guard !looksLikeIdentifier else { return false }
        return Calculator.evaluate(text) != nil
    }

    /// 截图、剪贴板和选词翻译共用语种判断。显式翻译仍只分析开头的短样本。
    static func dominantLanguage(_ text: String) -> String? {
        let sample = String(text.prefix(2000))
        return dominantLanguage(sample, profile: ScriptProfile(sample), lookup: LookupSelection(sample))
    }

    private static let technicalTerms: Set<String> = [
        "API", "HTTP", "HTTPS", "JSON", "XML", "URL", "HTML", "SQL", "UUID", "UTF",
        "CSV", "PDF", "CSS", "SDK", "CPU", "GPU", "DNS", "TCP", "UDP", "SSH"
    ]

    // 短代码中，技术缩写和英语组成词同时出现才作为额外证据。不要用 URL 覆盖法语等语境。
    private static let codeWords: Set<String> = [
        "get", "set", "parse", "by", "user", "file", "name", "document", "parser", "server", "request",
        "response", "error", "status", "address", "code", "token", "client", "network", "enabled", "is",
        "valid", "load", "save", "data", "to", "from", "read", "write", "key", "database", "string"
    ]

    private static func isEnglishCode(_ lookup: LookupSelection) -> Bool {
        guard lookup.isIdentifier else { return false }
        var technical = false, english = false
        for word in lookup.components {
            let base = word.trimmingCharacters(in: .decimalDigits)
            if technicalTerms.contains(base) || base.lowercased() == "id" {
                technical = true
            } else if codeWords.contains(base.lowercased()) {
                english = true
            } else {
                return false
            }
        }
        return technical && english
    }

    // 只对界面常见的短命令放宽英语排名，仍要求系统给出足够的英语置信度。
    private static let interfaceVerbs: Set<String> = [
        "cancel", "delete", "update", "reset", "send", "hide", "retry", "close", "save", "open", "copy",
        "paste", "undo", "download", "share", "edit", "continue", "allow", "apply", "search", "print"
    ]

    /// 只在系统无法翻译当前语言对时使用，提示用户确认，不更改识别结果。
    static func alternateSource(for text: String, source: String?, target: String) -> String? {
        guard let source, text.utf8.count <= 256 else { return nil }
        if source == "zh-Hant" || source == "zh-Hans" {
            let other = source == "zh-Hant" ? "zh-Hans" : "zh-Hant"
            let transform = StringTransform(source == "zh-Hant" ? "Hant-Hans" : "Hans-Hant")
            guard !target.hasPrefix("zh"), ScriptProfile(text).isChinese,
                  text.applyingTransform(transform, reverse: false) == text else { return nil }
            return other
        }
        guard source != "en", target != "en", text.utf8.count <= 80,
              text.contains(where: { $0.isLetter }),
              text.allSatisfy({ $0.isASCII || $0.isPunctuation }) else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let scores = recognizer.languageHypotheses(withMaximum: 5)
        guard let english = scores[.english], let best = scores.values.max(),
              english >= 0.08, english * 4 >= best else { return nil }
        return "en"
    }

    private static func dominantLanguage(_ text: String, profile: ScriptProfile, lookup: LookupSelection?) -> String? {
        guard profile.hasLetters else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(lookup?.term ?? String(text.prefix(2000)))
        let detected = recognizer.dominantLanguage?.rawValue
        if profile.isChinese {
            return detected?.hasPrefix("zh") == true ? detected : "zh-Hans"
        }

        if detected != "en", let lookup, lookup.isWord, lookup.term.utf8.allSatisfy({ $0 < 128 }) {
            if lookup.isProductName || technicalTerms.contains(lookup.term) || isEnglishCode(lookup) { return "en" }
            if interfaceVerbs.contains(lookup.term.lowercased()) {
                let scores = recognizer.languageHypotheses(withMaximum: 4)
                if let english = scores[.english], let best = scores.values.max(),
                   best < 0.5, english >= 0.1, english * 3 >= best { return "en" }
            }
            // 先看拆开的自然语言。HTTPServerError 连写时可能被识别成挪威语，
            // 但不要用 HTTP 覆盖明确的非英语语境。
            if lookup.isIdentifier, let expanded = lookup.expanded {
                recognizer.reset()
                recognizer.processString(expanded)
                if recognizer.dominantLanguage == .english { return "en" }
                if lookup.components.contains(where: { technicalTerms.contains($0.trimmingCharacters(in: .decimalDigits)) }),
                   (recognizer.languageHypotheses(withMaximum: 1).values.first ?? 0) < 0.5 {
                    return "en"
                }
            }
            // 单个拉丁词的第一候选经常不可靠。英文须在前两位且与低分首选足够接近。
            // 对高置信度、带变音符号的词或短语保留系统判断。
            let scores = recognizer.languageHypotheses(withMaximum: 2)
            if let english = scores[.english], let best = scores.values.max(),
               best < (lookup.isIdentifier ? 0.5 : 0.4), english >= 0.1, english * 3 >= best { return "en" }
        }
        return detected?.hasPrefix("zh") == true ? nil : detected
    }
}
