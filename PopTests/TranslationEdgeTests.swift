import XCTest
@testable import Pop

@MainActor
final class TranslationEdgeTests: XCTestCase {
    func testPreservesTechnicalUnitsAcrossCaseBoundaries() async {
        for (raw, expected) in [("IPv6Address", "IPv6 Address"), ("isIPv6Enabled", "is IPv6 Enabled"),
                                ("IPv4Address", "IPv4 Address"), ("OAuth2Token", "OAuth2 Token"),
                                ("refreshOAuthToken", "refresh OAuth Token"), ("SQLiteDatabase", "SQLite Database"),
                                ("parseOpenAIResponse", "parse OpenAI Response"), ("HTTP2Server", "HTTP2 Server")] {
            XCTAssertEqual(LookupSelection(raw)?.expanded, expected, raw)
        }
    }

    func testVersionedTechnicalTermsDoNotBecomeFragments() async {
        for raw in ["IPv6", "IPv4", "OAuth2"] {
            XCTAssertEqual(LookupSelection(raw)?.term, raw)
            XCTAssertNil(LookupSelection(raw)?.expanded)
        }
        for raw in ["abc123", "abc123def456ghi789", "parseIPv6Address", "OAuth2AccessToken"] {
            XCTAssertNil(LookupSelection(raw), raw)
        }
    }

    func testEnglishCodeAndUnrelatedLanguages() async {
        for raw in ["user_id", "USER_ID", "getURLByID", "URL", "HTTP", "SQL", "userId", "PDFDocument", "CSVParser"] {
            XCTAssertEqual(ContentClassifier.dominantLanguage(raw), "en", raw)
        }
        for (raw, language) in [("GutenTag","de"), ("BonjourMonde","fr"), ("Hola","es"), ("über","de")] {
            XCTAssertEqual(ContentClassifier.dominantLanguage(raw), language, raw)
        }
    }

    func testOptionalPDFRejoinRetainsRawSelectionAndPunctuation() async {
        for (raw, joined) in [("“infor-\nmation,”", "“information,”"), ("inter-\r\n  national", "international"),
                              ("「seren\u{ad}\n  dipity」", "「serendipity」")] {
            let model = TranslationModel(text: raw, sourceLanguage: "en", targetLanguage: "zh-Hans")
            XCTAssertEqual(model.text, raw)
            model.useExpansion(true)
            XCTAssertEqual(model.input, joined)
            model.useExpansion(false)
            XCTAssertEqual(model.input, raw)
            model.stop()
        }
    }

    func testLiteralLinesAndAmbiguousHyphensStayIntact() async {
        for raw in ["well-\nknown", "re-\ncover", "well-known", "First line.\nSecond line.", "A\n\nB", "getUser-\nName"] {
            let model = TranslationModel(text: raw, sourceLanguage: "en", targetLanguage: "zh-Hans")
            XCTAssertEqual(model.input, raw)
        }
    }

    func testEnglishCommandsAndLanguageCounterexamples() async {
        for raw in ["Cancel", "DELETE", "“Update…”", "send", "Reset"] {
            XCTAssertEqual(ContentClassifier.dominantLanguage(raw), "en", raw)
        }
        for (raw, language) in [("Bonjour","fr"), ("Hola","es"), ("Danke","de"), ("Ciao","it"),
                                ("Guardar archivo","es"), ("Bonjour le monde !","fr")] {
            XCTAssertEqual(ContentClassifier.dominantLanguage(raw), language, raw)
        }
    }

    func testExplicitSourceSuggestionNeedsInstalledPairAndUserAction() async {
        for first in [SystemTranslationStatus.unsupported, .needsDownload] {
            var sources: [String] = []
            var services = TranslationServices.systemOnly
            services.checkSystem = { _, source, _ in
                sources.append(source ?? "-")
                return source == "en" ? .installed : first
            }
            let model = TranslationModel(text: "Please log in again.", sourceLanguage: "vi", targetLanguage: "zh-Hans",
                                         services: services, allowsDictionary: false)
            model.start()
            await model.waitUntilFinished()
            XCTAssertEqual(sources, ["vi", "en"])
            XCTAssertEqual(model.sourceCode, "vi")
            XCTAssertEqual(model.suggestedSource, "en")
            XCTAssertNil(model.configuration)
            model.switchSource(to: "en")
            await model.waitUntilFinished()
            XCTAssertNil(model.suggestedSource)
            XCTAssertNotNil(model.configuration)
            model.switchSource(to: "vi")
            await model.waitUntilFinished()
            XCTAssertNil(model.suggestedSource)
            XCTAssertEqual(sources, ["vi", "en", "en", "vi"])
            model.stop()
        }
    }

    func testSharedChineseSourceDoesNotChangeTraditionalOrSimplifiedCharacters() async {
        XCTAssertEqual(ContentClassifier.alternateSource(for: "你好，世界！", source: "zh-Hant", target: "en"), "zh-Hans")
        XCTAssertNil(ContentClassifier.alternateSource(for: "請儲存檔案。", source: "zh-Hant", target: "en"))
        XCTAssertNil(ContentClassifier.alternateSource(for: "文件已关闭", source: "zh-Hans", target: "en"))
        XCTAssertNil(ContentClassifier.alternateSource(for: "完成", source: "zh-Hant", target: "zh-Hans"))
        XCTAssertNil(ContentClassifier.alternateSource(for: "こんにちは", source: "ja", target: "zh-Hans"))
        XCTAssertNil(ContentClassifier.alternateSource(for: "Bonjour", source: "fr", target: "zh-Hans"))
        XCTAssertNil(ContentClassifier.alternateSource(for: "Please log in again.", source: "vi", target: "en"))
        XCTAssertNil(ContentClassifier.alternateSource(for: String(repeating: "test ", count: 100), source: "vi", target: "zh-Hans"))
    }

    func testSuggestionNeverAppearsIfUnavailableOrAlreadyTranslatable() async {
        for status in [SystemTranslationStatus.installed, .needsDownload, .failed("offline")] {
            var services = TranslationServices.systemOnly
            var checks = 0
            services.checkSystem = { _, _, _ in checks += 1; return status }
            let model = TranslationModel(text: "完成", sourceLanguage: "zh-Hant", targetLanguage: "en",
                                         services: services, allowsDictionary: false)
            model.start()
            await model.waitUntilFinished()
            XCTAssertEqual(checks, status == .needsDownload ? 2 : 1)
            XCTAssertNil(model.suggestedSource)
            model.stop()
        }
    }

    func testSuggestionInvalidatedDuringLanguageChange() async {
        var services = TranslationServices.systemOnly
        var resumed: CheckedContinuation<Void, Never>?
        let started = expectation(description: "checking alternate")
        services.checkSystem = { _, source, _ in
            if source == "zh-Hans" {
                await withCheckedContinuation { resumed = $0; started.fulfill() }
                return .installed
            }
            return .needsDownload
        }
        let model = TranslationModel(text: "完成", sourceLanguage: "zh-Hant", targetLanguage: "en",
                                     services: services, allowsDictionary: false)
        model.start()
        await fulfillment(of: [started], timeout: 2)
        model.switchTarget(to: "zh-Hans")
        resumed?.resume()
        await model.waitUntilFinished()
        await Task.yield()
        XCTAssertNil(model.suggestedSource)
        XCTAssertEqual(model.sourceCode, "zh-Hant")
        model.stop()
    }

    func testRejoinWithShortcutKeepsDictionaryAndCachedOriginal() async {
        var requests = [String]()
        var services = TranslationServices.systemOnly
        services.unavailableReason = { _ in nil }
        services.translate = { _, text, _ in
            requests.append(text)
            return AsyncThrowingStream { $0.yield(text); $0.finish() }
        }
        let raw = "“infor-\nmation,”"
        let model = TranslationModel(text: raw, sourceLanguage: "en", targetLanguage: "zh-Hans",
                                     engine: .ai, services: services, allowsDictionary: false)
        model.start()
        await model.waitUntilFinished()
        XCTAssertEqual(model.translatedText, raw)
        for expected in ["“information,”", raw, "“information,”"] {
            XCTAssertTrue(model.handleLookupKey(code: 34, modifiers: .command, isRepeat: false))
            await model.waitUntilFinished()
            XCTAssertEqual(model.translatedText, expected)
            XCTAssertEqual(model.savedWord, "information")
            XCTAssertEqual(model.text, raw)
        }
        XCTAssertEqual(requests, [raw, "“information,”"])
        model.stop()
    }

    func testKnownHyphenatedEntryKeepsItsSpellingWhenRejoining() async {
        for (raw, query, expected) in [("“well-\nknown,”", "well-known", "“well-known,”"),
                                       ("state-of-the-\nart", "state-of-the-art", "state-of-the-art"),
                                       ("up-\nto-date", "up-to-date", "up-to-date"),
                                       ("re-\ncover", "recover", "recover")] {
            var services = TranslationServices.systemOnly
            services.checkSystem = { _,_,_ in .needsDownload }
            let model = TranslationModel(text: raw, sourceLanguage: "en", targetLanguage: "zh-Hans",
                                         services: services) { selection in
                DictionaryLookup.resolve(selection) { $0 == query ? query + " noun" : nil }
            }
            model.start()
            await model.waitUntilFinished()
            XCTAssertEqual(model.lookup?.whole?.query, query)
            XCTAssertEqual(model.input, raw)
            model.useExpansion(true)
            XCTAssertEqual(model.input, expected)
            model.useExpansion(false)
            XCTAssertEqual(model.input, raw)
            model.stop()
        }
    }

    func testAlternateSourceAlsoRecognizesCleanedWord() async {
        var services = TranslationServices.systemOnly
        services.checkSystem = { _, src, _ in src == "en" ? .installed : .needsDownload }
        let model = TranslationModel(text: "com-\nputer", sourceLanguage: "nl", targetLanguage: "zh-Hans",
                                     services: services, allowsDictionary: false)
        model.start()
        await model.waitUntilFinished()
        XCTAssertEqual(model.suggestedSource, "en")
        model.stop()
    }
}
