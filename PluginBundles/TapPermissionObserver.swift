import Foundation

/// 与两个插件一起编译，监听宿主 PermissionMonitor 的进程内通知，不依赖新的宿主接口。
/// 通知只提醒重新核验，不能代替系统的授权判断。
@MainActor
final class TapPermissionObserver {
    private let center: NotificationCenter?
    private var observer: NSObjectProtocol?
    private var update: (@MainActor () -> Void)?
    private(set) var retryTimer: Timer?

    init(center: NotificationCenter?) {
        self.center = center
    }

    /// 设置或授权变化都会立刻重试，取消之前排队的那一次。
    func observe(_ update: @escaping @MainActor () -> Void) {
        retryTimer?.invalidate()
        retryTimer = nil
        guard let center, observer == nil else { return }
        self.update = update
        let name = Notification.Name("io.github.whrss9527.pop.accessibilityTrustDidChange")
        observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update?() }
        }
    }

    /// 只在已经授权但系统没能建立 tap 时安排一次重试。
    func retryTap() {
        guard observer != nil, retryTimer == nil else { return }
        let timer = Timer(fire: Date(timeIntervalSinceNow: 3), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.retryTimer = nil
                self?.update?()
            }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        retryTimer = timer
    }

    func stop() {
        retryTimer?.invalidate()
        retryTimer = nil
        if let observer { center?.removeObserver(observer) }
        observer = nil
        update = nil
    }
}
