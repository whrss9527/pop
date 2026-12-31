import Foundation

/// 手势按下点和前台窗口可以属于不同的进程。排除名单、圆盘、选区和插件来源用同一个目标。
struct SelectionTarget {
    struct App: Equatable {
        let pid: pid_t
        let bundleID: String?
        let name: String?
    }

    let app: App?
    let isBackground: Bool

    init(front: App?, hit: App?) {
        app = hit ?? front
        isBackground = app?.pid != front?.pid
    }

    func isExcluded(by excluded: [String]) -> Bool {
        guard let bundleID = app?.bundleID else { return false }
        return excluded.contains(bundleID)
    }

    /// 预查命中过具体窗口时，激活时的目标必须仍是同一进程。
    func matchesPress(_ pid: pid_t?) -> Bool {
        pid == nil || pid == app?.pid
    }

    enum Selection: Equatable {
        case text(String)
        case empty
        case secure
        case unavailable
    }

    enum Read: Equatable {
        case pointer(String)
        case focus(String)
        case copy(allowShortcut: Bool)
        case none
    }

    /// 后台窗口先读命中的元素。只有不支持读取选区时才查同一 App 的焦点，不能向别的 App 发 ⌘C。
    static func read(pointer: Selection?, focus: () -> Selection) -> Read {
        switch pointer {
        case .text(let text): return .pointer(text)
        case .secure, .empty: return .none
        case .unavailable, nil: break
        }
        switch focus() {
        case .text(let text): return .focus(text)
        case .secure: return .none
        case .empty: return .copy(allowShortcut: false)
        case .unavailable: return .copy(allowShortcut: pointer == nil)
        }
    }
}
