import Foundation
import XCTest
@testable import Pop

@MainActor
final class PermissionMonitorTests: XCTestCase {
    func testPluginsFollowHostAndVerifyTrustBeforeStarting() throws {
        let suite = "PopPermissionTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = NotificationCenter()
        var trusted = false
        var checks = 0
        let readTrust = { checks += 1; return trusted }
        let hold = HoldToQuit(defaults: defaults, isLive: false, isTrusted: readTrust,
                              permissionCenter: center, isInstalled: { _ in false })
        let wheel = MouseWheel(defaults: defaults, isLive: false, isTrusted: readTrust, permissionCenter: center)
        defer { hold.shutDown(); wheel.shutDown() }
        hold.startIfNeeded()
        wheel.setReverse(true)
        wheel.setSpeed(2)
        XCTAssertTrue(hold.needsPermission && wheel.needsPermission)

        // 插件先装载，授权变化发生在宿主开始监听之前。
        trusted = true
        let monitor = PermissionMonitor(readTrust: { trusted }, center: center)
        checks = 0
        monitor.refresh()
        XCTAssertTrue(hold.isRunning && wheel.isRunning)
        XCTAssertEqual(checks, 2)
        monitor.refresh()
        XCTAssertEqual(checks, 2)
        hold.frontmostApp = { .init(pid: 42, bundleID: "org.example.app", name: "App") }
        XCTAssertTrue(hold.decide(isDown: true, keyCode: 12, isRepeat: false, isQuitShortcut: true))
        XCTAssertTrue(hold.quitGuard.isWaiting)

        trusted = false
        monitor.refresh()
        XCTAssertFalse(hold.isRunning)
        XCTAssertFalse(wheel.isRunning)
        XCTAssertFalse(hold.quitGuard.isWaiting)
        XCTAssertNil(hold.trackedKeyCode)
        XCTAssertFalse(hold.decide(isDown: true, keyCode: 12, isRepeat: false, isQuitShortcut: true))
        XCTAssertNil(hold.prompt)
        XCTAssertTrue(hold.needsPermission && wheel.needsPermission)
        monitor.refresh()
        XCTAssertEqual(checks, 4)

        // 进程内收到伪造的「已授权」消息也不能开始拦截。
        center.post(name: .init("io.github.whrss9527.pop.accessibilityTrustDidChange"), object: true)
        XCTAssertEqual(checks, 6)
        XCTAssertFalse(hold.isRunning)
        XCTAssertFalse(wheel.isRunning)
        trusted = true
        monitor.refresh()
        XCTAssertEqual(checks, 8)
        XCTAssertTrue(hold.isRunning && wheel.isRunning)
        XCTAssertFalse(hold.needsPermission)
        XCTAssertFalse(wheel.needsPermission)

        hold.setEnabled(false)
        wheel.shutDown()
        trusted = false
        monitor.refresh()
        trusted = true
        monitor.refresh()
        XCTAssertEqual(checks, 8)
        XCTAssertFalse(hold.isRunning)
        XCTAssertFalse(wheel.isRunning)
    }

    func testOnlyFailedTapsScheduleOneRetryAndStopCancelsIt() throws {
        let observer = TapPermissionObserver(center: NotificationCenter())
        defer { observer.stop() }
        var attempts = 0
        let update = { attempts += 1 }
        observer.observe(update)
        XCTAssertNil(observer.retryTimer)
        observer.retryTap()
        let retry = try XCTUnwrap(observer.retryTimer)
        observer.retryTap()
        XCTAssertTrue(observer.retryTimer === retry)
        retry.fire()
        XCTAssertEqual(attempts, 1)
        XCTAssertNil(observer.retryTimer)
        observer.retryTap()
        let stale = try XCTUnwrap(observer.retryTimer)
        observer.observe(update)
        XCTAssertFalse(stale.isValid)
        observer.retryTap()
        let pending = try XCTUnwrap(observer.retryTimer)
        observer.stop()
        XCTAssertFalse(pending.isValid)
        XCTAssertNil(observer.retryTimer)
        pending.fire()
        XCTAssertEqual(attempts, 1)
    }
}
