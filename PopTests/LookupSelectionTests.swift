import XCTest
@testable import Pop

final class LookupSelectionTests: XCTestCase {
    func testWrappedSelectionKeepsCaseAndDropsOnlyOuterPunctuation() throws {
        for (raw, expected) in [("  “Apple,”\n", "Apple"), ("「【你好！】」", "你好"),
                                ("(café).", "café"), ("‘don't’", "don't"), ("…Hello…", "Hello")] {
            let selection = try XCTUnwrap(LookupSelection(raw))
            XCTAssertEqual(selection.term, expected)
            XCTAssertEqual(selection.candidates.first, expected)
            XCTAssertTrue(selection.isWord)
        }
    }

    func testUnpairedCodeTicksAndDecoratedSelections() {
        for invalid in ["`", "```", "  `  ", "「`」", "`foo", "foo`", "foo\u{200B}bar", "...options"] {
            XCTAssertNil(LookupSelection(invalid), invalid)
        }
        for (raw, term) in [("`snake_case`", "snake_case"), ("—Apple—", "Apple"), ("¡Hola!", "Hola"),
                            ("¿Qué?", "Qué"), ("\u{FEFF}Apple\u{200B}", "Apple")] {
            XCTAssertEqual(LookupSelection(raw)?.term, term)
        }
    }

    func testPDFLigaturesAndHardHyphenFallbacks() {
        XCTAssertEqual(LookupSelection("oﬃce")?.term, "office")
        XCTAssertEqual(LookupSelection("ﬁleName")?.expanded, "file Name")
        for raw in ["well-\nknown", "well‐\r\n   known", "well‑\nknown"] {
            XCTAssertEqual(LookupSelection(raw)?.candidates, ["wellknown", "well-known"])
        }
        XCTAssertEqual(LookupSelection("seren\u{AD}\ndipity")?.candidates, ["serendipity"])
        XCTAssertNil(LookupSelection("chapter-\n\nnext"))
        XCTAssertNil(LookupSelection("foo-\nBar"))
    }

    func testSentenceInitialFallbacksDoNotFoldNamesOrAbbreviations() {
        XCTAssertEqual(LookupSelection("“Don’t!”")?.candidates, ["Don’t", "Don't", "don't"])
        XCTAssertEqual(LookupSelection("Well-known")?.candidates, ["Well-known", "well-known", "Well known"])
        XCTAssertEqual(LookupSelection("Take care.")?.candidates, ["Take care", "take care"])
        XCTAssertEqual(LookupSelection("New York")?.candidates, ["New York"])
        XCTAssertEqual(LookupSelection("O’Reilly")?.candidates, ["O’Reilly", "O'Reilly"])
        for (raw, fallback) in [("U.S.", "US"), ("U.S.A.", "USA"), ("U.K", "UK")] {
            XCTAssertEqual(LookupSelection(raw)?.candidates, [raw, fallback])
        }
    }

    func testSoftHyphenPDFBreakAndWhitespace() throws {
        for raw in ["seren\u{AD}dipity", "seren\u{AD}\r\n   dipity", "seren-\ndipity"] {
            XCTAssertEqual(LookupSelection(raw)?.term, "serendipity")
        }
        XCTAssertEqual(LookupSelection("CAM\u{AD}\nERA")?.term, "CAMERA")
        XCTAssertEqual(LookupSelection("mother-in-law")?.term, "mother-in-law")
        let phrase = try XCTUnwrap(LookupSelection("  take\t it\u{A0} for   granted! "))
        XCTAssertEqual(phrase.term, "take it for granted")
        XCTAssertTrue(phrase.isPhrase)
        XCTAssertFalse(phrase.isWord)
        XCTAssertTrue(phrase.components.isEmpty)
        XCTAssertNil(phrase.expanded)
    }

    func testTechnicalNamesAndAbbreviationsStayIntact() throws {
        for term in ["iPhone", "iOS", "macOS", "eBay", "C++", "C#", ".NET", "HTTP", "US", "i.e.", "e.g.", "p.m."] {
            let selection = try XCTUnwrap(LookupSelection("“\(term)”"), term)
            XCTAssertEqual(selection.term, term)
            XCTAssertFalse(selection.isIdentifier)
            XCTAssertTrue(selection.components.isEmpty)
            XCTAssertNil(selection.expanded)
            XCTAssertTrue(selection.isWord)
            XCTAssertEqual(selection.candidates, [term])
        }
    }

    func testIdentifierBoundariesKeepAcronymsAndOriginalSpelling() throws {
        let cases = [
            ("parseOpenAIResponse", ["parse", "OpenAI", "Response"]),
            ("mySwiftUIApp", ["my", "SwiftUI", "App"]), ("setGitHubURL", ["set", "GitHub", "URL"]),
            ("get_JavaScriptCore", ["get", "JavaScript", "Core"]), ("caféMenu", ["café", "Menu"]),
            ("camelCase", ["camel", "Case"]), ("snake_case", ["snake", "case"]),
            ("HTTP2Server", ["HTTP2", "Server"]), ("getUserID2", ["get", "User", "ID2"]),
            ("version_2_name", ["version", "2", "name"]),
            ("getUserName", ["get", "User", "Name"]), ("PascalCase", ["Pascal", "Case"]),
            ("HTTPServerURL", ["HTTP", "Server", "URL"]), ("HTTPServerError", ["HTTP", "Server", "Error"]),
            ("XMLHttpRequest", ["XML", "Http", "Request"]), ("user_name", ["user", "name"]),
            ("__user_name__", ["user", "name"]), ("_getUserName_", ["get", "User", "Name"]),
            ("parse_HTTPServerURL", ["parse", "HTTP", "Server", "URL"]),
            ("xAxis", ["x", "Axis"]), ("iPhoneModel", ["iPhone", "Model"]),
            ("macOSVersion", ["macOS", "Version"]), ("GET_USER_BY_ID", ["GET", "USER", "BY", "ID"])
        ]
        for (term, parts) in cases {
            let selection = try XCTUnwrap(LookupSelection(term), term)
            XCTAssertEqual(selection.term, term)
            XCTAssertTrue(selection.isWord)
            XCTAssertTrue(selection.isIdentifier)
            XCTAssertEqual(selection.components, parts)
            XCTAssertEqual(selection.expanded, parts.joined(separator: " "))
            XCTAssertEqual(selection.candidates.first, term)
            XCTAssertTrue(selection.candidates.contains(parts.joined(separator: " ")))
            XCTAssertTrue(Set(selection.candidates).isDisjoint(with: parts))
        }
    }

    func testHyphenatedWordsAreNotCodeAndPossessiveFallbackIsConservative() throws {
        let compound = try XCTUnwrap(LookupSelection("state-of-the-art"))
        XCTAssertTrue(compound.isWord)
        XCTAssertFalse(compound.isIdentifier)
        XCTAssertEqual(compound.components, ["state", "of", "the", "art"])
        XCTAssertEqual(compound.candidates, ["state-of-the-art", "state of the art"])
        XCTAssertEqual(LookupSelection("kebab-case")?.expanded, "kebab case")
        XCTAssertEqual(LookupSelection("well‑known")?.candidates, ["well‑known", "well-known", "well known"])
        XCTAssertEqual(LookupSelection("Apple")?.candidates, ["Apple", "apple"])
        XCTAssertEqual(LookupSelection("Teacher’s")?.candidates, ["Teacher’s", "Teacher's", "Teacher", "teacher"])
        XCTAssertEqual(LookupSelection("don’t")?.candidates, ["don’t", "don't"])
        XCTAssertEqual(LookupSelection("it's")?.candidates, ["it's"])
        XCTAssertEqual(LookupSelection("O'Reilly")?.candidates, ["O'Reilly"])
    }

    func testPhraseWithIdentifierDoesNotTriggerWholeSelectionExpansion() throws {
        let phrase = try XCTUnwrap(LookupSelection("点击 get_user_name"))
        XCTAssertTrue(phrase.isPhrase)
        XCTAssertFalse(phrase.isIdentifier)
        XCTAssertTrue(phrase.components.isEmpty)
        XCTAssertNil(phrase.expanded)
    }

    func testSingleWordRouteIsMoreSelectiveThanExplicitLookup() {
        for term in ["a", "hello world", "こんにちは", "안녕", "React组件"] {
            XCTAssertEqual(LookupSelection(term)?.isWord, false, term)
        }
        XCTAssertEqual(LookupSelection("字")?.isWord, true)
    }

    func testRejectsStructuredInputSentencesAndExcessivelyLongSelections() {
        for raw in ["", "   ", "…", "___", "https://example.invalid", "someone@example.invalid", "www.example.com",
                    "file.swift", "user-_name", "user--name", "foo() {}", "f()", "foo(bar)", "if (ready) {}", "user.name", "let x = 1", "a + b", "C++++",
                    "123", "a1b2c3", "abc123def456ghi789", "ABC123456_ID", "3.14", "2026-12-27", "hello, world", "a\n\nparagraph", "many words in an entire sentence here",
                    String(repeating: "w", count: 61), String(repeating: "字", count: 24), String(repeating: " ", count: 4096) + "ok"] {
            XCTAssertNil(LookupSelection(raw), raw)
        }
    }
}
