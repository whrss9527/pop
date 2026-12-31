import Foundation

/// 练习文字固定、只读。只从示例本身取子串，不能把其他输入框里的文字带进来。
enum PracticeSample: String, CaseIterable {
    case english = "Practice makes perfect."
    case math = "6 × (4 + 3)"

    func selection(_ range: NSRange) -> String? {
        guard range.length > 0, let range = Range(range, in: rawValue) else { return nil }
        let text = rawValue[range].trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

/// 只写本机偏好，不进 AppSettings、iCloud 或导出的备份。升级用户可以完成练习，但不记为新装。
enum TriggerPractice: String {
    case waiting, missed, completed

    static let key = "pop.triggerPractice"

    enum Milestone {
        case firstMiss, firstSuccess, retrySuccess
    }

    static func startFirstLaunch(in defaults: UserDefaults = .standard) {
        defaults.set(waiting.rawValue, forKey: key)
    }

    /// 失败只认练习区收到的普通点击；系统其他地方的短按右键可能只是想打开菜单。
    static func record(activated: Bool, in defaults: UserDefaults = .standard) -> Milestone? {
        let previous = defaults.string(forKey: key).flatMap(Self.init(rawValue:))
        guard previous != .completed else { return nil }
        if activated {
            defaults.set(completed.rawValue, forKey: key)
            guard let previous else { return nil }
            return previous == .waiting ? .firstSuccess : .retrySuccess
        }
        guard previous == .waiting else { return nil }
        defaults.set(missed.rawValue, forKey: key)
        return .firstMiss
    }
}

extension TriggerSettings {
    var practiceHint: String {
        switch mode {
        case .longPressRight:
            let seconds = holdDuration.formatted(.number.locale(Localization.locale).precision(.fractionLength(1...2)))
            return String(localized: "选中下面的英文或算式，按住右键 \(seconds) 秒。短按仍会打开系统菜单。")
        case .modifierRightClick:
            return String(localized: "选中下面的英文或算式，按住 \(modifier.title) 再点右键。")
        case .middleClick:
            return String(localized: "选中下面的英文或算式，点击鼠标中键。")
        case .disabled:
            return hotKey == .none
                ? String(localized: "鼠标唤起已关闭，可以在下面设置一个键盘快捷键。")
                : String(localized: "选中下面的英文或算式，按 \(hotKey.title)。")
        }
    }
}
