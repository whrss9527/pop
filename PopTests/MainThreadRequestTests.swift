import XCTest
@testable import Pop

final class MainThreadRequestTests: XCTestCase {
    /// 测试跑在主线程上，主线程这时没空：后台放弃后，排进主线程的那一步不能再做。
    func testAbandonedRequestNeverRunsOnMain() {
        let request = MainThreadRequest<Int>()
        let ran = Flag()
        DispatchQueue.main.async {
            guard request.begin() else { return }
            ran.set()
            request.finish(1)
        }
        XCTAssertNil(request.wait(timeout: 0.05))
        let drained = expectation(description: "主线程排着的任务都执行过了")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2)
        XCTAssertFalse(ran.value)
    }

    /// 主线程已经开始做了，后台就一直等到做完，哪怕超过了等待时间。
    func testStartedRequestIsAlwaysAwaited() {
        let request = MainThreadRequest<Int>()
        let result = Box()
        let done = expectation(description: "后台拿到结果")
        XCTAssertTrue(request.begin())
        DispatchQueue.global().async {
            result.value = request.wait(timeout: 0.01)
            done.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.1)
        request.finish(7)
        wait(for: [done], timeout: 2)
        XCTAssertEqual(result.value, 7)
    }

    func testWaitReturnsTheValueWhenMainIsFree() {
        let request = MainThreadRequest<Int?>()
        let result = Box2()
        let done = expectation(description: "后台拿到结果")
        DispatchQueue.global().async {
            result.value = request.wait(timeout: 1)
            done.fulfill()
        }
        DispatchQueue.main.async {
            guard request.begin() else { return }
            request.finish(nil)
        }
        wait(for: [done], timeout: 2)
        XCTAssertEqual(result.value, .some(nil))
        XCTAssertFalse(request.begin())
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var raw = false
    var value: Bool { lock.withLock { raw } }
    func set() { lock.withLock { raw = true } }
}

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var raw: Int?
    var value: Int? {
        get { lock.withLock { raw } }
        set { lock.withLock { raw = newValue } }
    }
}

private final class Box2: @unchecked Sendable {
    private let lock = NSLock()
    private var raw: Int??
    var value: Int?? {
        get { lock.withLock { raw } }
        set { lock.withLock { raw = newValue } }
    }
}
