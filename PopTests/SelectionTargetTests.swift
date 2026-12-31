import XCTest
@testable import Pop

final class SelectionTargetTests: XCTestCase {
    private let safari = SelectionTarget.App(pid: 11, bundleID: "com.apple.Safari", name: "Safari")
    private let notes = SelectionTarget.App(pid: 22, bundleID: "com.apple.Notes", name: "Notes")

    func testBackgroundTargetDrivesExclusionsAndRing() {
        let target = SelectionTarget(front: safari, hit: notes)
        XCTAssertEqual(target.app, notes)
        XCTAssertTrue(target.isBackground)
        XCTAssertTrue(target.isExcluded(by: ["com.apple.Notes"]))
        XCTAssertFalse(target.isExcluded(by: ["com.apple.Safari"]))
    }

    func testNoHitKeepsFrontmostAppAndSameProcessUsesFocus() {
        for hit in [nil, safari] {
            let target = SelectionTarget(front: safari, hit: hit)
            XCTAssertEqual(target.app, safari)
            XCTAssertFalse(target.isBackground)
            XCTAssertTrue(target.isExcluded(by: ["com.apple.Safari"]))
        }
        XCTAssertTrue(SelectionTarget(front: nil, hit: notes).isBackground)
    }

    func testLosingKnownBackgroundTargetCannotFallBackToAnotherProcess() {
        let missed = SelectionTarget(front: safari, hit: nil)
        XCTAssertFalse(missed.matchesPress(notes.pid))
        XCTAssertTrue(missed.matchesPress(safari.pid))
        XCTAssertTrue(missed.matchesPress(nil))
        XCTAssertTrue(SelectionTarget(front: safari, hit: notes).matchesPress(notes.pid))
        XCTAssertFalse(SelectionTarget(front: nil, hit: nil).matchesPress(notes.pid))
    }

    func testBackgroundSelectionDoesNotReadOtherText() {
        let read = SelectionTarget.read(pointer: .text("Notes")) {
            XCTFail("命中选区后不应再访问焦点")
            return .text("Safari")
        }
        XCTAssertEqual(read, .pointer("Notes"))
    }

    func testSecureAndEmptyPointerSelectionDoNotFallThrough() {
        for selection in [SelectionTarget.Selection.secure, .empty] {
            let read = SelectionTarget.read(pointer: selection) {
                XCTFail("不能改读其他选区")
                return .text("Other")
            }
            XCTAssertEqual(read, .none)
        }
        XCTAssertEqual(SelectionTarget.read(pointer: nil) { .secure }, .none)
    }

    func testUnsupportedBackgroundElementFallsBackWithoutGlobalShortcut() {
        XCTAssertEqual(SelectionTarget.read(pointer: .unavailable) { .text("Notes") }, .focus("Notes"))
        XCTAssertEqual(SelectionTarget.read(pointer: .unavailable) { .unavailable }, .copy(allowShortcut: false))
        XCTAssertEqual(SelectionTarget.read(pointer: .unavailable) { .empty }, .copy(allowShortcut: false))
    }

    func testForegroundStillTriesCopyShortcutOnlyWhenSelectionIsUnavailable() {
        XCTAssertEqual(SelectionTarget.read(pointer: nil) { .text("Safari") }, .focus("Safari"))
        XCTAssertEqual(SelectionTarget.read(pointer: nil) { .empty }, .copy(allowShortcut: false))
        XCTAssertEqual(SelectionTarget.read(pointer: nil) { .unavailable }, .copy(allowShortcut: true))
    }
}
