import AppKit
import ApplicationServices
import Combine
import ServiceManagement

enum Permissions {
    static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    /// 弹出系统的辅助功能授权提示（只在未授权时出现）。
    /// App Store 版开了沙盒，弹不出这个提示，Pop 也不会自己出现在列表里，只能请用户在列表下面点「+」加进去（见 revealApp）。
    static func requestAccessibility() {
        guard !Distribution.isAppStore else { return }
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// 在访达里选中 Pop.app：App Store 版授权时可以直接把它拖进辅助功能列表
    static func revealApp() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// 清除系统里 Pop 的辅助功能授权记录。本地签名的测试包每个版本签名都不一样，
    /// 更新后列表里的旧记录（开关还是打开的）对新版本不生效，要先清掉再重新授权。
    static func resetAccessibility() async -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        let result = await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/tccutil"),
                                             arguments: ["reset", "Accessibility", bundleID],
                                             stdin: nil, environment: [:], timeout: 10)
        if case .success(let output) = result, output.status == 0 {
            return true
        }
        return false
    }
}

/// 辅助功能授权状态。未授权时每 2 秒查一次，等用户在系统设置里打开开关；授权以后不再轮询，
/// 系统授权列表变化、Pop 被激活和电脑唤醒时补查，空闲时不再每秒唤醒一次。
@MainActor
final class PermissionMonitor: ObservableObject {
    @Published private(set) var isTrusted: Bool
    /// 鼠标拦截是否已经生效。偶尔刚授权时拦截还建立不起来，需要重启 Pop。
    @Published var isTriggerRunning = false
    private let readTrust: () -> Bool
    private let center: NotificationCenter
    private var lastReportedTrust: Bool?
    private var timer: Timer?
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    private static let untrustedInterval: TimeInterval = 2

    convenience init() {
        self.init(readTrust: { Permissions.isAccessibilityTrusted }, center: .default)
    }

    init(readTrust: @escaping () -> Bool, center: NotificationCenter) {
        self.readTrust = readTrust
        self.center = center
        isTrusted = readTrust()
    }

    func start() {
        guard observers.isEmpty else { return }
        let distributed = DistributedNotificationCenter.default()
        // 系统在授权列表变化时发这个通知；记录写进去要一会儿，稍后再查一次
        observe(distributed, Notification.Name("com.apple.accessibility.api")) { monitor in
            monitor.refresh()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak monitor] in
                MainActor.assumeIsolated { monitor?.refresh() }
            }
        }
        observe(NotificationCenter.default, NSApplication.didBecomeActiveNotification) { $0.refresh() }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification) { $0.refresh() }
        refresh()
    }

    func refresh() {
        let trusted = readTrust()
        if trusted != isTrusted {
            isTrusted = trusted
        }
        if trusted {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            let timer = Timer(timeInterval: Self.untrustedInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            timer.tolerance = 0.5
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        // 插件可能先于监控器装载，首次检查也同步一次。后续只在变化时通知。
        if lastReportedTrust != trusted {
            lastReportedTrust = trusted
            center.post(name: Notification.Name("io.github.whrss9527.pop.accessibilityTrustDidChange"), object: nil)
        }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ handle: @escaping @MainActor (PermissionMonitor) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                handle(self)
            }
        }
        observers.append((center, token))
    }
}

enum AppRelauncher {
    /// 退出后重新打开自己（等当前进程真正退出后由 shell 重新 open）。
    @MainActor
    static func relaunch() {
        do {
            try UpdateInstaller.relaunch(Bundle.main.bundleURL)
            NSApp.terminate(nil)
        } catch {
            let alert = NSAlert()
            alert.messageText = String(localized: "无法重新启动 Pop")
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: String(localized: "好"))
            alert.runModal()
        }
    }
}

enum LaunchAtLogin {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}
