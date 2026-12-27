import XCTest
@testable import Pop

@MainActor
final class LanguagePackRequestTests: XCTestCase {
    func testLeaveBeforeCheckThenReopenShouldRequireFreshIntent() {
        let request = TranslationDownloadRequest()
        request.request(source: "en", target: "zh-Hans")
        let previous = request.pair
        XCTAssertTrue(request.pendingAutoStart)
        XCTAssertNil(request.activeDownload)
        request.leavePage()
        XCTAssertFalse(request.pendingAutoStart)
        XCTAssertNotEqual(request.pair, previous)
        XCTAssertEqual(request.source, previous.source)
        XCTAssertEqual(request.target, previous.target)
        request.receive(.needsDownload, for: previous)
        XCTAssertNil(request.status)
        request.receive(.needsDownload, for: request.pair)
        XCTAssertNil(request.activeDownload)
        XCTAssertTrue(request.canDownload)
        request.startDownload()
        XCTAssertNotNil(request.activeDownload)
    }

    func testNavigationAndWindowCloseInvalidateChecksButAllowFreshRequests() throws {
        for closeWindow in [false, true] {
            let request = TranslationDownloadRequest()
            let navigation = SettingsNavigation(downloads: request)
            request.request(source: "ja", target: "fr")
            navigation.tab = .translation
            let first = request.pair
            navigation.tab = .translation
            XCTAssertEqual(first, request.pair)
            XCTAssertTrue(request.pendingAutoStart)
            if closeWindow { navigation.windowClosed() } else { navigation.tab = .general }
            XCTAssertFalse(request.pendingAutoStart)
            navigation.tab = .translation
            let reopened = request.pair
            request.receive(.needsDownload, for: reopened)
            XCTAssertNil(request.activeDownload)
            request.request(source: "ja", target: "fr")
            request.receive(.installed, for: first)
            request.receive(.needsDownload, for: reopened)
            XCTAssertNil(request.status)
            XCTAssertTrue(request.pendingAutoStart)
            request.receive(.needsDownload, for: request.pair)
            let download = try XCTUnwrap(request.activeDownload)
            let current = request.pair
            if closeWindow { navigation.windowClosed() } else { navigation.tab = .plugins }
            XCTAssertNil(request.activeDownload)
            XCTAssertNil(request.status)
            navigation.tab = .translation
            request.receive(.installed, for: current, download: download)
            request.finish(download, message: "late")
            XCTAssertNil(request.message)
            XCTAssertNil(request.status)
            request.receive(.needsDownload, for: request.pair)
            XCTAssertNil(request.activeDownload)
            XCTAssertTrue(request.canDownload)
        }
    }

    func testLeavingWithUnknownSourceDoesNotReuseEarlierPair() {
        let request = TranslationDownloadRequest()
        request.request(source: nil, target: "fr")
        request.leavePage()
        request.leavePage()
        XCTAssertEqual(request.source, "")
        XCTAssertEqual(request.target, "fr")
        request.receive(.needsDownload, for: request.pair)
        XCTAssertFalse(request.canDownload)
        XCTAssertNil(request.activeDownload)
    }

    func testAutomaticDetectionDoesNotReuseTheLastSourceOrQueueAnImplicitDownload() {
        let request = TranslationDownloadRequest()
        request.request(source: "ja", target: "en")
        let old = request.pair
        XCTAssertTrue(request.pendingAutoStart)
        request.request(source: nil, target: "de")
        XCTAssertTrue(request.source.isEmpty)
        XCTAssertEqual(request.target, "de")
        XCTAssertFalse(request.pendingAutoStart)
        request.receive(.needsDownload, for: old)
        XCTAssertNil(request.status)
        XCTAssertFalse(request.canDownload)
        request.source = "fr"
        request.receive(.needsDownload, for: request.pair)
        XCTAssertTrue(request.canDownload)
        XCTAssertNil(request.activeDownload)
    }

    func testRequireSupportedMissingPairAndStartExactlyOnce() throws {
        let request = TranslationDownloadRequest()
        request.request(source: "ja", target: "zh-Hans")
        request.startDownload()
        XCTAssertNil(request.activeDownload)
        request.receive(.needsDownload, for: request.pair)
        let first = try XCTUnwrap(request.activeDownload)
        XCTAssertFalse(request.canDownload)
        request.request(source: "ja", target: "zh-Hans")
        request.startDownload()
        XCTAssertEqual(request.activeDownload, first)
        request.receive(.installed, for: request.pair, download: first)
        request.finish(first, message: "OK")
        XCTAssertEqual(request.status, .installed)
        XCTAssertFalse(request.canDownload)
        XCTAssertNil(request.activeDownload)
    }

    func testLateResultsCannotOverwriteNewPairOrRetry() throws {
        let request = TranslationDownloadRequest()
        request.request(source: "en", target: "fr")
        let firstPair = request.pair
        request.receive(.needsDownload, for: firstPair)
        let first = try XCTUnwrap(request.activeDownload)
        request.target = "de"
        request.target = "fr"
        request.receive(.installed, for: firstPair, download: first)
        request.receive(.installed, for: firstPair)
        request.finish(first, message: "late")
        XCTAssertNil(request.status)
        XCTAssertNil(request.message)
        request.receive(.needsDownload, for: request.pair)
        request.startDownload()
        let retry = try XCTUnwrap(request.activeDownload)
        request.finish(retry, message: "failed")
        request.startDownload()
        request.receive(.installed, for: request.pair, download: retry)
        request.finish(retry, message: "late")
        XCTAssertEqual(request.status, .needsDownload)
        XCTAssertNotNil(request.activeDownload)
        XCTAssertNil(request.message)
    }

    func testNoDownloadForInstalledUnsupportedFailedOrIdenticalLanguages() {
        for status in [SystemTranslationStatus.installed, .unsupported, .failed("error")] {
            let request = TranslationDownloadRequest()
            request.request(source: "en", target: "fr")
            request.receive(status, for: request.pair)
            XCTAssertFalse(request.pendingAutoStart)
            XCTAssertNil(request.activeDownload)
            XCTAssertFalse(request.canDownload)
        }
        let request = TranslationDownloadRequest()
        request.request(source: "en", target: "en")
        request.receive(.needsDownload, for: request.pair)
        XCTAssertNil(request.activeDownload)
        XCTAssertFalse(request.canDownload)
    }
}
