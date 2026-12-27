import XCTest
@testable import Pop

@MainActor
final class LookupWorkflowTests: XCTestCase {
    private final class Log {
        var checks = 0
        var requests = [String]()
        var lookups = 0

        var services: TranslationServices {
            TranslationServices(unavailableReason: { _ in self.checks += 1; return nil },
                                translate: { _, text, _ in
                self.requests.append(text)
                return AsyncThrowingStream { $0.yield(text); $0.finish() }
            }, checkSystem: { _, _, _ in .needsDownload })
        }
    }

    private func card(_ text: String, _ log: Log, dictionaryFirst: Bool = true,
                      allowsTranslation: Bool = true) -> TranslationModel {
        TranslationModel(text: text, sourceLanguage: "en", targetLanguage: "zh-Hans",
                         engine: .ai, services: log.services, dictionaryFirst: dictionaryFirst,
                         allowsTranslation: allowsTranslation) { selection in
            log.lookups += 1
            return DictionaryLookup.resolve(selection) { word in
                selection.components.contains(word) ? "\(word) noun ① meaning" : nil
            }
        }
    }

    func testOriginalAndPhraseBeforeAnyParts() throws {
        let selection = try XCTUnwrap(LookupSelection("“CamelCase,”"))
        for exact in ["CamelCase", "Camel Case"] {
            var calls = [String]()
            let match = DictionaryLookup.resolve(selection) { word in
                calls.append(word)
                return word == exact ? "complete definition" : nil
            }
            XCTAssertEqual(match.whole?.query, exact)
            XCTAssertEqual(match.plainText, "complete definition")
            XCTAssertTrue(match.parts.isEmpty)
            XCTAssertEqual(calls, exact == "CamelCase" ? [exact] : ["CamelCase", exact])
        }
    }

    func testNumericSuffixOnlyFallsBackInsideThePartsList() throws {
        let term = try XCTUnwrap(LookupSelection("HTTP2Server"))
        let lookup = DictionaryLookup.resolve(term) { ["HTTP": "protocol", "Server": "host"][$0] }
        XCTAssertNil(lookup.whole)
        XCTAssertEqual(lookup.parts.map(\.query), ["HTTP", "Server"])
        XCTAssertEqual(term.expanded, "HTTP2 Server")
    }

    func testKeepAbbreviationsAndCapitalizedFallbackSeparate() throws {
        for term in ["US", "us", "Apple", "RUNNING"] {
            let selection = try XCTUnwrap(LookupSelection(term))
            let match = DictionaryLookup.resolve(selection) { ["us": "pronoun", "apple": "fruit"][$0] }
            XCTAssertEqual(match.whole?.query, ["Apple": "apple", "us": "us"][term])
        }
    }

    func testPinyinCollisionRequiresMatchingHeadword() throws {
        for alternative in ["name | BrE neɪm | noun ① 名字", "other | AmE x | noun ① 其他", "unverified"] {
            let match = DictionaryLookup.resolve(try XCTUnwrap(LookupSelection("user_name"))) {
                ["name": "那么 nàme ① 代词", "names": alternative, "user": "user noun ① 用户"][$0]
            }
            XCTAssertNil(match.whole)
            XCTAssertEqual(match.parts.map(\.query), alternative.hasPrefix("name ") ? ["user", "name"] : ["user"])
            XCTAssertFalse(match.plainText.contains("那么"))
            XCTAssertTrue(match.plainText.contains("user — 用户"))
        }
        let local = DictionaryLookup.resolve(try XCTUnwrap(LookupSelection("那么"))) { _ in "那么 nàme ① 代词" }
        XCTAssertEqual(local.whole?.layout.headword, "那么")
        let translated = DictionaryLookup.resolve(try XCTUnwrap(LookupSelection("name"))) { _ in "名字，名称" }
        XCTAssertEqual(translated.whole?.summary, "名字，名称")
    }

    func testDictionaryFirstDefersTranslationAndReusesLookup() async {
        let log = Log()
        let model = card("camelCase", log)
        model.start()
        model.start()
        await model.waitUntilFinished()
        XCTAssertEqual(log.checks, 0)
        XCTAssertEqual(log.lookups, 1)
        XCTAssertEqual(model.lookup?.parts.map(\.query), ["camel", "Case"])
        XCTAssertTrue(model.handleLookupKey(code: 19, modifiers: .command, isRepeat: false))
        XCTAssertEqual(model.partIndex, 1)
        XCTAssertFalse(model.handleLookupKey(code: 20, modifiers: .command, isRepeat: false))
        XCTAssertTrue(model.handleLookupKey(code: 2, modifiers: .command, isRepeat: false))
        await model.waitUntilFinished()
        XCTAssertEqual(log.requests, ["camel Case"])
        XCTAssertFalse(model.handleLookupKey(code: 18, modifiers: .command, isRepeat: false))
        model.showDictionary(true)
        model.showDictionary(false)
        await model.waitUntilFinished()
        XCTAssertEqual(model.partIndex, 1)
        XCTAssertEqual(log.lookups, 1)
        XCTAssertEqual(log.requests.count, 1)
    }

    func testExpansionTogglesDoNotChangeOriginalOrSavedWord() async {
        for (raw, split) in [("snake_case", "snake case"), ("getUserName", "get User Name"),
                             ("HTTPServerError", "HTTP Server Error"), ("GET_USER_ID", "GET USER ID"),
                             ("parse_HTTPResponse", "parse HTTP Response"), ("__user_name__", "user name")] {
            let log = Log()
            let model = card(raw, log, dictionaryFirst: false)
            model.start()
            await model.waitUntilFinished()
            XCTAssertEqual(model.phase, .done(split))
            XCTAssertTrue(model.handleLookupKey(code: 34, modifiers: .command, isRepeat: true))
            XCTAssertFalse(model.handleLookupKey(code: 34, modifiers: [.command, .shift], isRepeat: false))
            XCTAssertEqual(model.input, split)
            XCTAssertTrue(model.handleLookupKey(code: 34, modifiers: .command, isRepeat: false))
            await model.waitUntilFinished()
            XCTAssertEqual(model.phase, .done(raw))
            XCTAssertEqual(model.savedWord, raw)
            XCTAssertEqual(log.requests, [split, raw])
            XCTAssertEqual(log.lookups, 1)
        }
    }

    func testWrappedIdentifiersKeepPunctuation() async {
        for (raw, term, split) in [("“getUserName,”", "getUserName", "“get User Name,”"),
                                   ("(`snake_case`)", "snake_case", "(`snake case`)"),
                                   ("【camelCase】。", "camelCase", "【camel Case】。")] {
            let log = Log()
            let model = card(raw, log, dictionaryFirst: false)
            model.start()
            await model.waitUntilFinished()
            XCTAssertEqual(model.savedWord, term)
            XCTAssertEqual(model.translatedText, split)
            model.useExpansion(false)
            await model.waitUntilFinished()
            XCTAssertEqual(model.translatedText, raw)
            XCTAssertEqual(log.requests, [split, raw])
        }
    }

    func testCleanedIdentifiersKeepOriginalWrappersInTranslationRequests() async {
        let examples = [
            ("“ﬁleName,”", "fileName", "“file Name,”"),
            ("“get\u{00AD}UserName,”", "getUserName", "“get User Name,”"),
            ("（「get\u{00AD}\n  UserName…」）！", "getUserName", "（「get User Name…」）！"),
            ("\t[«readFileNa-\n  me?»]  ", "readFileName", "\t[«read File Name?»]  "),
            ("【`ofﬁce_na‑\nme`】。", "office_name", "【`office name`】。")
        ]
        for (raw, term, split) in examples {
            let log = Log()
            let model = card(raw, log)
            model.start()
            await model.waitUntilFinished()
            XCTAssertEqual(model.lookup?.term, term)
            XCTAssertTrue(log.requests.isEmpty)

            model.showDictionary(false)
            await model.waitUntilFinished()
            XCTAssertEqual(model.input, split)
            XCTAssertEqual(log.requests, [split])
            model.useExpansion(false)
            await model.waitUntilFinished()
            XCTAssertEqual(model.input, raw)
            model.useExpansion(true)
            await model.waitUntilFinished()
            XCTAssertEqual(model.input, split)
            XCTAssertEqual(model.text, raw)
            XCTAssertEqual(model.savedWord, term)
            XCTAssertEqual(log.requests, [split, raw])
            XCTAssertEqual(log.lookups, 1)
        }
    }

    func testDirectDictionaryWorksWithoutTranslatePlugin() async {
        let log = Log()
        let model = card("foo_bar", log, allowsTranslation: false)
        model.start()
        model.showDictionary(false)
        XCTAssertFalse(model.handleLookupKey(code: 2, modifiers: .command, isRepeat: false))
        await model.waitUntilFinished()
        XCTAssertTrue(model.showsDictionary)
        XCTAssertEqual(log.lookups, 1)
        XCTAssertEqual(log.checks, 0)
    }

    func testRetainTechnicalTermsAndOrdinaryHyphens() async {
        for word in ["GitHub", "SwiftUI", "iOS", "OpenAI", "JavaScript", "US", "well-known", "O’Reilly"] {
            let log = Log()
            let model = card(word, log, dictionaryFirst: false)
            model.start()
            await model.waitUntilFinished()
            XCTAssertEqual(log.requests, [word])
        }
    }

    func testStopAndImmediateRestartKeepOnlyCurrentWork() async {
        let log = Log()
        let model = card("camelCase", log, dictionaryFirst: false)
        model.start()
        model.stop()
        model.start()
        model.useExpansion(false)
        await model.waitUntilFinished()
        XCTAssertEqual(log.requests, ["camelCase"])
        XCTAssertEqual(model.phase, .done("camelCase"))
        XCTAssertEqual(log.lookups, 1)
        model.switchSource(to: "de")
        await model.waitUntilFinished()
        XCTAssertEqual(model.sourceCode, "de")
        XCTAssertEqual(log.requests.count, 1)
    }

    func testSourceChangeDoesNotResendNetworkRequestsInCompareMode() async {
        let log = Log()
        let model = card("camelCase", log, dictionaryFirst: false)
        model.switchMode(to: .compare)
        await model.waitUntilFinished()
        XCTAssertEqual(log.requests.count, 2)
        model.switchSource(to: "de")
        await model.waitUntilFinished()
        XCTAssertEqual(model.phase(of: .system), .needsDownload)
        XCTAssertEqual(log.requests.count, 2)
    }

    func testExampleSwitchOnlyAffectsTheVisibleText() async {
        let original = "word noun ① meaning▸ example ② more"
        let model = TranslationModel(text: "word", sourceLanguage: "en", targetLanguage: "zh-Hans",
                                     dictionaryFirst: true) { selection in
            DictionaryLookup.resolve(selection) { _ in original }
        }
        model.start()
        await model.waitUntilFinished()
        XCTAssertTrue(model.handleLookupKey(code: 14, modifiers: .command, isRepeat: false))
        XCTAssertFalse(model.showExamples)
        let lines = model.lookup?.whole?.layout.displayedLines(showExamples: model.showExamples)
        XCTAssertEqual(lines?.map(\.kind), [.heading, .sense, .sense])
        XCTAssertEqual(model.lookup?.plainText, original)
        let examplesOnly = DictionaryLayout("▸ one▸ two", term: "example")
        XCTAssertFalse(examplesOnly.canHideExamples)
        XCTAssertEqual(examplesOnly.displayedLines(showExamples: false).count, 2)
    }

    func testPluginAndHeadlessPaths() async throws {
        let log = Log()
        let settings = AppSettings()
        let plugin = DictionaryPlugin()
        let context = PluginContext(settings: settings, openSettings: {})
        let raw = "“snake_case,”"
        let outcome = await plugin.run(ContentClassifier.classify(.text(raw)), context: context)
        guard case .lookup(let text, _) = outcome else { return XCTFail("Expected inline dictionary") }
        XCTAssertEqual(text, raw)
        let output = await HeadlessRunner.run(pluginID: plugin.info.id, text: raw,
                                              registry: PluginRegistry(builtins: [plugin]), settings: settings,
                                              services: log.services)
        let local = await LocalDictionary.shared.lookup(try XCTUnwrap(LookupSelection(raw)))
        XCTAssertEqual(output, .success(local.plainText))
        XCTAssertEqual(log.checks, 0)
    }
}

@MainActor
final class TranslationInteractionTests: XCTestCase {
    func testSplitStillWorksWithDictionaryDisabled() async {
        let model = TranslationModel(text: "parse_HTTPResponse", sourceLanguage: "en", targetLanguage: "zh-Hans",
                                     services: TranslationServices(unavailableReason: { _ in nil },
                                        translate: { _,_,_ in AsyncThrowingStream { $0.finish() } },
                                        checkSystem: { _,_,_ in .needsDownload }), allowsDictionary: false,
                                     resolve: { _ in fatalError("Disabled dictionary was accessed") })
        model.start()
        await model.waitUntilFinished()
        XCTAssertEqual(model.input, "parse HTTP Response")
        XCTAssertTrue(model.handleLookupKey(code: 34, modifiers: .command, isRepeat: false))
        XCTAssertEqual(model.input, model.text)
        XCTAssertFalse(model.handleLookupKey(code: 2, modifiers: .command, isRepeat: false))
        model.showDictionary(true)
        XCTAssertFalse(model.showsDictionary)
        model.stop()
    }

    func testBurstDoesNotPublishEveryToken() async {
        let pieces = 4096
        let services = TranslationServices(unavailableReason: { _ in nil }, translate: { _,_,_ in
            AsyncThrowingStream { continuation in
                for _ in 0..<pieces { continuation.yield("a字") }
                continuation.finish()
            }
        }, checkSystem: { _,_,_ in .needsDownload })
        let model = TranslationModel(text: "sample", sourceLanguage: "en", targetLanguage: "zh-Hans",
                                     engine: .ai, services: services, allowsDictionary: false)
        var updates = 0
        var first: String?
        let token = model.$results.sink { result in
            if case .partial(let text) = result[.ai] {
                updates += 1
                if first == nil { first = text }
            }
        }
        model.start()
        await model.waitUntilFinished()
        withExtendedLifetime(token) {
            XCTAssertEqual(first, "a字")
            XCTAssertEqual(model.translatedText, String(repeating: "a字", count: pieces))
            print("STREAM_BURST pieces=\(pieces) partial_updates=\(updates)")
            XCTAssertLessThan(updates, pieces / 4)
        }
    }
}

extension TranslationInteractionTests {
    func testRetryOnlyFailedEngineEvenAfterDoubleClick() async {
        var requests: [TranslationEngine: Int] = [:]
        let services = TranslationServices(unavailableReason: { _ in nil }, translate: { engine,_,_ in
            requests[engine, default: 0] += 1
            let fail = engine == .ai && requests[engine] == 1
            return AsyncThrowingStream { continuation in
                if !fail { continuation.yield("完成") }
                continuation.finish()
            }
        }, checkSystem: { _,_,_ in .needsDownload })
        let model = TranslationModel(text: "sample", sourceLanguage: "en", targetLanguage: "zh-Hans",
                                     services: services, allowsDictionary: false)
        model.switchMode(to: .compare)
        await model.waitUntilFinished()
        guard case .failed = model.phase(of: .ai) else { return XCTFail("Missing failure state") }
        model.retry(.ai)
        model.retry(.ai)
        model.retry(.deepL)
        await model.waitUntilFinished()
        XCTAssertEqual(requests, [.ai: 2, .deepL: 1])
        XCTAssertEqual(model.phase(of: .ai), .done("完成"))
    }

    func testSystemTranslationIgnoresOldSourceAndStaleSession() async {
        let services = TranslationServices(unavailableReason: { _ in nil }, translate: { _,_,_ in
            AsyncThrowingStream { $0.finish() }
        }, checkSystem: { _,_,_ in .installed })
        let model = TranslationModel(text: "hello", sourceLanguage: "en", targetLanguage: "zh-Hans",
                                     services: services, allowsDictionary: false)
        model.start()
        await model.waitUntilFinished()
        let initial = model.systemRevision
        await model.translate(revision: initial) { _ in
            model.switchSource(to: "fr")
            await model.waitUntilFinished()
            return "late"
        }
        XCTAssertEqual(model.phase, .translating)
        XCTAssertNotNil(model.configuration)
        await model.translate(revision: initial) { _ in XCTFail("Stale session"); return "late" }
        await model.translate(revision: model.systemRevision) { _ in " " }
        guard case .failed = model.phase else { return XCTFail("Blank translation must not enable Replace") }
        model.retry(.system)
        await model.waitUntilFinished()
        await model.translate(revision: model.systemRevision) { _ in "完成" }
        XCTAssertEqual(model.phase, .done("完成"))
        XCTAssertNil(model.configuration)
    }

    func testStreamFlushesDuringPauseAndCancelsPendingPreview() async throws {
        var events = [String]()
        let buffer = TranslationStreamBuffer { events.append($0) }
        buffer.append("")
        buffer.append("甲")
        buffer.append("乙")
        buffer.append("丙")
        XCTAssertEqual(events, ["甲"])
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(events, ["甲", "甲乙丙"])
        buffer.append("丁")
        buffer.cancel()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(buffer.text, "甲乙丙丁")
    }
}

extension TranslationInteractionTests {
    func testToggleReusesShortRepliesAndTargetChangeDropsThem() async {
        var calls: [String] = []
        let services = TranslationServices(unavailableReason: { _ in nil }, translate: { _, text, target in
            let reply = text + " / " + target
            calls.append(reply)
            return AsyncThrowingStream { $0.yield(reply); $0.finish() }
        }, checkSystem: { _,_,_ in .needsDownload })
        let model = TranslationModel(text: "getUserName", sourceLanguage: "en", targetLanguage: "fr",
                                     engine: .ai, services: services, allowsDictionary: false)
        model.start()
        await model.waitUntilFinished()
        for expand in [false, true, false, true] {
            model.useExpansion(expand)
            await model.waitUntilFinished()
            XCTAssertEqual(model.translatedText, model.input + " / fr")
        }
        XCTAssertEqual(calls, ["get User Name / fr", "getUserName / fr"])
        model.switchTarget(to: "ja")
        await model.waitUntilFinished()
        model.useExpansion(false)
        await model.waitUntilFinished()
        XCTAssertEqual(model.translatedText, "getUserName / ja")
        XCTAssertEqual(calls.count, 4)
    }

    func testNoSystemCallOnIdenticalPairAndNewSourceRechecksBothSpellings() async {
        var sources = [String]()
        let services = TranslationServices(unavailableReason: { _ in nil }, translate: { _,_,_ in
            AsyncThrowingStream { $0.finish() }
        }, checkSystem: { _,source,_ in sources.append(source ?? "?"); return .installed })
        let model = TranslationModel(text: "snake_case", sourceLanguage: "en", targetLanguage: "en",
                                     services: services, allowsDictionary: false)
        model.start()
        await model.waitUntilFinished()
        XCTAssertTrue(sources.isEmpty)
        XCTAssertNil(model.configuration)
        model.switchTarget(to: "zh-Hans")
        await model.waitUntilFinished()
        await model.translate(revision: model.systemRevision) { _ in "first" }
        model.useExpansion(false)
        await model.waitUntilFinished()
        model.switchSource(to: "de")
        await model.waitUntilFinished()
        model.useExpansion(true)
        await model.waitUntilFinished()
        XCTAssertEqual(sources, ["en", "en", "de", "de"])
        XCTAssertNil(model.translatedText)
    }
}
