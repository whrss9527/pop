import XCTest
@testable import Pop

final class PasteTargetTests: XCTestCase {
    func testRechecksFocusAfterWaitingForModifiers() {
        var focus: pid_t? = 11
        let sent = Paster.pressPaste(expectedPID: 11, writtenChange: 7,
                                     wait: { focus = 22 }, focusedPID: { focus },
                                     currentChange: { 7 }, press: { _ in XCTFail("不能发给刚切换到的应用") })
        XCTAssertFalse(sent)
    }

    func testUnknownTargetOrFocusNeverSendsPaste() {
        for pid: pid_t? in [nil, 0, -1, 11] {
            XCTAssertFalse(Paster.pressPaste(expectedPID: pid, writtenChange: 7,
                                             wait: {}, focusedPID: { nil },
                                             currentChange: { 7 }, press: { _ in XCTFail("不能猜测粘贴目标") }))
        }
    }

    func testNewClipboardContentsAreNotPasted() {
        XCTAssertFalse(Paster.pressPaste(expectedPID: 11, writtenChange: 7,
                                         wait: {}, focusedPID: { 11 },
                                         currentChange: { 8 }, press: { _ in XCTFail("不能粘贴用户刚复制的其他内容") }))
    }

    func testReturningFocusSendsOnlyToTheOriginalProcess() {
        var focus: pid_t? = nil
        var sent: [pid_t] = []
        XCTAssertTrue(Paster.pressPaste(expectedPID: 11, writtenChange: 7,
                                        wait: { focus = 11 }, focusedPID: { focus },
                                        currentChange: { 7 }, press: { sent.append($0) }))
        XCTAssertEqual(sent, [11])
    }
}
