import AppKit

/// 设置里选的外观，Pop 所有的窗口都跟着它。只存在本机，不跟着设置导出和 iCloud 同步。
enum InterfaceAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    static let defaultsKey = "interfaceAppearance"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return String(localized: "跟随系统")
        case .light: return String(localized: "浅色")
        case .dark: return String(localized: "深色")
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    static func stored(in defaults: UserDefaults = .standard) -> InterfaceAppearance {
        defaults.string(forKey: defaultsKey).flatMap(InterfaceAppearance.init(rawValue:)) ?? .system
    }

    static func store(_ value: InterfaceAppearance, in defaults: UserDefaults = .standard) {
        if value == .system {
            defaults.removeObject(forKey: defaultsKey)
        } else {
            defaults.set(value.rawValue, forKey: defaultsKey)
        }
    }

    /// 立刻应用到所有窗口
    @MainActor
    func apply() {
        NSApp.appearance = appearance
    }
}
