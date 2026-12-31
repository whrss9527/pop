import XCTest
@testable import Pop

final class TriggerPracticeTests: XCTestCase {
    func testPracticeSelectionOnlyUsesRangesFromFixedSamples() {
        let sample = PracticeSample.english
        XCTAssertEqual(sample.selection(NSRange(location: 0, length: 9)), "Practice")
        XCTAssertNil(sample.selection(NSRange(location: 8, length: 1)))
        XCTAssertNil(sample.selection(NSRange(location: 0, length: 0)))
        XCTAssertNil(sample.selection(NSRange(location: 10, length: 80)))
        XCTAssertNil(sample.selection(NSRange(location: NSNotFound, length: 0)))
        XCTAssertNil(PracticeSample(rawValue: "a private text field"))
        let math = PracticeSample.math
        let selected = math.selection(NSRange(location: 0, length: math.rawValue.utf16.count))
        XCTAssertEqual(selected, math.rawValue)
        XCTAssertEqual(selected.flatMap(Calculator.evaluate), 42)
    }

    func testHintUsesTheCurrentGestureInsteadOfTheDefault() {
        var trigger = TriggerSettings()
        XCTAssertTrue(trigger.practiceHint.contains("0.25 秒"))
        trigger.holdDuration = 0.70000000000001
        XCTAssertTrue(trigger.practiceHint.contains("0.7 秒"))
        trigger.mode = .modifierRightClick
        trigger.modifier = .command
        XCTAssertTrue(trigger.practiceHint.contains(trigger.modifier.title))
        trigger.mode = .middleClick
        XCTAssertTrue(trigger.practiceHint.contains("中键"))
        trigger.mode = .disabled
        XCTAssertTrue(trigger.practiceHint.contains("设置一个键盘快捷键"))
        trigger.hotKey = .commandShiftSpace
        XCTAssertTrue(trigger.practiceHint.contains(trigger.hotKey.title))
    }

    func testFirstAttemptCanFailThenSucceedAcrossLaunches() throws {
        let name = "pop.tests.\(UUID().uuidString)"
        let first = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { first.removePersistentDomain(forName: name) }
        TriggerPractice.startFirstLaunch(in: first)
        XCTAssertEqual(TriggerPractice.record(activated: false, in: first), .firstMiss)
        XCTAssertNil(TriggerPractice.record(activated: false, in: first))
        let next = try XCTUnwrap(UserDefaults(suiteName: name))
        XCTAssertEqual(TriggerPractice.record(activated: true, in: next), .retrySuccess)
        XCTAssertNil(TriggerPractice.record(activated: true, in: next))
        XCTAssertNil(TriggerPractice.record(activated: false, in: next))
        XCTAssertEqual(next.string(forKey: TriggerPractice.key), TriggerPractice.completed.rawValue)
    }

    func testFirstSuccessIsLoggedOnceAndOnlyForNewInstalls() throws {
        let name = "pop.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        // 升级安装可以完成练习，不记首次尝试。
        XCTAssertNil(TriggerPractice.record(activated: false, in: defaults))
        XCTAssertNil(TriggerPractice.record(activated: true, in: defaults))
        XCTAssertEqual(defaults.string(forKey: TriggerPractice.key), TriggerPractice.completed.rawValue)
        defaults.removePersistentDomain(forName: name)
        TriggerPractice.startFirstLaunch(in: defaults)
        XCTAssertEqual(TriggerPractice.record(activated: true, in: defaults), .firstSuccess)
        XCTAssertNil(TriggerPractice.record(activated: true, in: defaults))
    }
}
