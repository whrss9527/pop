import XCTest
@testable import Pop

final class DictionaryLayoutTests: XCTestCase {
    func testPairsPronunciationAndKeepsExamplesOutOfSummary() {
        let raw = "orbit | BrE ˈɔːbɪt, AmE ˈɔrbɪt | A. noun ① a curved path▸ in orbit ② an area • another meaning B. verb ① move around"
        let layout = DictionaryLayout(raw, term: "ORBIT")
        XCTAssertEqual(layout.headword, "orbit")
        XCTAssertEqual(layout.pronunciation, "BrE ˈɔːbɪt, AmE ˈɔrbɪt")
        XCTAssertEqual(layout.lines.map(\.kind), [.heading, .sense, .example, .sense, .sense, .heading, .sense])
        XCTAssertEqual(layout.lines[2].text, "▸ in orbit")
        XCTAssertEqual(layout.summary, "a curved path")
        XCTAssertFalse(layout.truncated)
    }

    func testEnglishDictionaryKeepsBulletedSubsensesAndRecognizesSyllables() {
        for (word, title) in [("case", "case 1"), ("camel", "camel cam·el"),
                              ("camel case", "camel case cam·el case")] {
            let layout = DictionaryLayout("\(title) | xyz | noun 1 primary • secondary ▸ example", term: word)
            XCTAssertEqual(layout.headword, word)
            XCTAssertEqual(layout.pronunciation, "xyz")
            XCTAssertEqual(layout.displayedLines(showExamples: false).map(\.text), ["noun 1 primary", "• secondary"])
        }
    }

    func testKeepsRealHeadwordWhenTermIsAnInflectionOrVariant() {
        for (term, word) in [("cats", "cat"), ("café", "cafe"), ("take off", "take-off"), ("good morning", "good morning")] {
            let layout = DictionaryLayout("\(word) | BrE abc | noun ① sample meaning", term: term)
            XCTAssertEqual(layout.headword, word)
            XCTAssertEqual(layout.summary, "sample meaning")
        }
    }

    func testChineseWordAndPinyinAreSeparateEvenForAnUnrelatedLatinQuery() {
        let layout = DictionaryLayout("那么 nàme ①代 合成释义 | 例一 | 例二 ②副 第二项", term: "name")
        XCTAssertEqual(layout.headword, "那么")
        XCTAssertEqual(layout.pronunciation, "nàme")
        XCTAssertEqual(layout.summary, "代 合成释义 | 例一 | 例二")
        XCTAssertEqual(layout.lines.map(\.kind), [.sense, .sense])
        let chinese = DictionaryLayout("中文 zhōngwén 名 示例文字", term: "中文")
        XCTAssertEqual(chinese.headword, "中文")
        XCTAssertEqual(chinese.pronunciation, "zhōngwén")
        XCTAssertEqual(chinese.summary, "名 示例文字")
    }

    func testOrdinarySentencesNumbersAndUnpairedPipesStayIntact() {
        for text in ["Hello again! Meet A. Lee at 7.30 in 2026. 1.2 m.", "Alpha | beta | gamma", "Alpha | open",
                     "Price ① small, 3.14 or 12.50", "A. Smith works at B. Labs."] {
            let layout = DictionaryLayout(text, term: "Hello")
            XCTAssertNil(layout.headword)
            XCTAssertNil(layout.pronunciation)
            XCTAssertEqual(layout.lines.map(\.text).joined(separator: " "), text)
        }
    }

    func testOriginalLineBreaksAndTechnicalHeadword() {
        let layout = DictionaryLayout("SwiftUI\r\n\r\nFirst sentence.\nSecond sentence.", term: "SwiftUI")
        XCTAssertEqual(layout.headword, "SwiftUI")
        XCTAssertNil(layout.pronunciation)
        XCTAssertEqual(layout.lines.map(\.text), ["First sentence.", "Second sentence."])
        XCTAssertEqual(layout.summary, "First sentence.")
        let short = DictionaryLayout("HTTP abbreviation sample text", term: "HTTP")
        XCTAssertEqual(short.headword, "HTTP")
        XCTAssertEqual(short.summary, "abbreviation sample text")
    }

    func testKeepsFirstSenseWhenHeadingContainsMeaningAndNoNumber() {
        let layout = DictionaryLayout("orbit | BrE abc | A. noun a curved path▶ an example B. verb move around", term: "orbit")
        XCTAssertTrue(layout.summary.contains("a curved path"))
        XCTAssertFalse(layout.summary.contains("example"))
        XCTAssertFalse(layout.summary.contains("BrE"))
    }

    func testScalarBoundariesPreserveGraphemesAndNewlines() {
        let text = "e\u{301}👩‍💻\r\n第一行\u{2028}第二行▸️示例\n① sense"
        let layout = DictionaryLayout(text, term: "test")
        XCTAssertEqual(layout.lines.map(\.text), ["é👩‍💻", "第一行", "第二行", "▸️示例", "① sense"])
    }

    func testLimitsRespectGraphemesAndReportOnlyActualTruncation() {
        let text = String(repeating: "👩‍💻", count: 12_000)
        XCTAssertFalse(DictionaryLayout(text, term: "emoji").truncated)
        let long = DictionaryLayout(text + "x", term: "emoji")
        XCTAssertTrue(long.truncated)
        XCTAssertEqual(long.lines.first?.text, text)
        XCTAssertEqual(long.summary, String(text.prefix(119)) + "…")
        let lines = (1...200).map { "▸ sample \($0)" }.joined(separator: "\n")
        XCTAssertFalse(DictionaryLayout(lines + "\n\n", term: "x").truncated)
        let tooMany = DictionaryLayout(lines + "\n▶ overflow", term: "x")
        XCTAssertTrue(tooMany.truncated)
        XCTAssertEqual(tooMany.lines.count, 200)
        XCTAssertEqual(tooMany.lines.last?.text, "▸ sample 200")
    }

    func testSequentialEnglishSensesAndSectionsAreSeparatedWithoutSplittingQuantities() {
        let raw = "test | test | noun 1 pay 2 dollars in 2026. 2 a second sense. verb 1 ask. 2 try. PHRASES test out ORIGIN 1990s"
        let layout = DictionaryLayout(raw, term: "test")
        XCTAssertEqual(layout.lines.map(\.text), [
            "noun 1 pay 2 dollars in 2026.", "2 a second sense.", "verb 1 ask.", "2 try.",
            "PHRASES", "test out", "ORIGIN", "1990s"
        ])
        XCTAssertEqual(layout.lines.compactMap(\.label), ["noun", "2", "verb", "2"])
        XCTAssertEqual(layout.lines.filter { $0.kind == .heading }.map(\.text), ["PHRASES", "ORIGIN"])
        XCTAssertFalse(layout.summary.contains("2 a second"))
        XCTAssertEqual(DictionaryLayout("Test. 1 item. 2 items. ORIGIN code.", term: "test").lines.count, 1)
    }

    func testPreservesNumberedExamplesAndLongGrammarDetail() {
        let raw = "test | BrE test | A. transitive verb past tense tested ① first▸ 1 item. 2 items. ② other"
        let layout = DictionaryLayout(raw, term: "test")
        XCTAssertEqual(layout.lines.compactMap(\.label), ["A. transitive verb", "①", "②"])
        XCTAssertEqual(layout.lines.first?.text, "A. transitive verb past tense tested")
        XCTAssertEqual(layout.lines[2].text, "▸ 1 item. 2 items.")
        XCTAssertEqual(layout.displayedLines(showExamples: false).map(\.text),
                       ["A. transitive verb past tense tested", "① first", "② other"])
    }

    func testDifferentPronunciationsByPartOfSpeechStayWithTheirHeadings() {
        let layout = DictionaryLayout("use A. noun | BrE juːs | ① a purpose B. verb | BrE juːz | ① to apply", term: "use")
        XCTAssertEqual(layout.headword, "use")
        XCTAssertNil(layout.pronunciation)
        XCTAssertEqual(layout.lines.filter { $0.kind == .heading }.map(\.text),
                       ["A. noun | BrE juːs |", "B. verb | BrE juːz |"])
        XCTAssertEqual(layout.summary, "a purpose")
    }

    func testPreviewSkipsStandaloneCrossReferenceAndTraditionalForm() {
        let english = DictionaryLayout("time | BrE t | → the Times A. noun ① first", term: "time")
        XCTAssertEqual(english.summary, "first")
        XCTAssertEqual(english.lines.first?.text, "→ the Times")
        let chinese = DictionaryLayout("学 xué （學）①动 学习。②名 学校。", term: "学")
        XCTAssertEqual(chinese.summary, "动 学习。")
        XCTAssertEqual(chinese.lines.first?.text, "（學）")
        XCTAssertEqual(chinese.lines[1].label, "①")
    }

    func testCompactPreviewGivesPriorityToTheFirstMeaning() {
        let variant = DictionaryLayout("camel case | ˈkaməl | (also camelCase, CamelCase) noun a naming convention", term: "camelCase")
        XCTAssertEqual(variant.preview, "noun a naming convention")
        XCTAssertTrue(variant.summary.hasPrefix("(also camelCase"))
        XCTAssertTrue(variant.lines[0].text.contains("CamelCase"))
        let verb = DictionaryLayout("run | rʌn | verb (runs, running) 1 move quickly. 2 flow.", term: "run")
        XCTAssertEqual(verb.preview, "verb move quickly.")
        for plain in ["noun 1 000 people", "verb (informal) stop", "(also true) of some words", "a short example"] {
            XCTAssertEqual(DictionaryLayout(plain, term: "term").preview, plain)
        }
    }

    func testEmptyInputAndShortPreview() {
        let layout = DictionaryLayout(" \r\n \n", term: "")
        XCTAssertTrue(layout.lines.isEmpty)
        XCTAssertTrue(layout.summary.isEmpty)
        XCTAssertNil(layout.headword)
        XCTAssertFalse(layout.truncated)
        let exact = String(repeating: "字", count: 120)
        XCTAssertEqual(DictionaryLayout(exact, term: "例").summary, exact)
    }
}
