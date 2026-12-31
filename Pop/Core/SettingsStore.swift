import Combine
import Foundation

/// 设置的唯一来源：本地持久化到 UserDefaults，并把用户的修改通知给 iCloud 同步。
@MainActor
final class SettingsStore: ObservableObject {
    @Published private(set) var settings: AppSettings
    /// 降级或文件损坏时保留本地原始数据，启动迁移和同步都不能用默认设置覆盖它。
    @Published private(set) var isReadOnly: Bool

    /// 用户在本机做的修改（不包括从 iCloud 拉下来的变更），CloudSync 订阅它来上传。
    let localChanges = PassthroughSubject<AppSettings, Never>()

    private let defaults: UserDefaults
    private let storageKey: String
    private var validatedData: Data?

    init(defaults: UserDefaults = .standard, storageKey: String = "pop.settings.v1") {
        self.defaults = defaults
        self.storageKey = storageKey
        let stored = defaults.object(forKey: storageKey)
        let data = stored as? Data
        let decoded = data.flatMap { try? JSONDecoder().decode(AppSettings.self, from: $0) }
        validatedData = data
        isReadOnly = stored != nil && decoded == nil
        settings = decoded ?? AppSettings()
    }

    /// 另一个版本可能在本进程启动后写入了同一个键。只重解码有变化的数据；
    /// 一旦遇到不兼容的设置，保持只读到下次启动，避免用内存中的旧值覆盖它。
    func canWriteSettings() -> Bool {
        guard !isReadOnly else { return false }
        guard let stored = defaults.object(forKey: storageKey) else {
            validatedData = nil
            return true
        }
        guard let data = stored as? Data,
              data == validatedData || (try? JSONDecoder().decode(AppSettings.self, from: data)) != nil else {
            isReadOnly = true
            return false
        }
        validatedData = data
        return true
    }

    /// 修改设置。内容没变时什么都不做；变了会刷新 modifiedAt、保存并触发同步。
    func update(_ mutate: (inout AppSettings) -> Void) {
        guard canWriteSettings() else { return }
        var copy = settings
        mutate(&copy)
        guard !copy.hasSameContent(as: settings) else { return }
        copy.modifiedAt = Date()
        guard persist(copy) else { return }
        localChanges.send(copy)
    }

    /// 应用来自 iCloud 的设置：保留对方的 modifiedAt，也不会再回传。
    func applyRemote(_ remote: AppSettings) {
        guard remote != settings else { return }
        _ = persist(remote)
    }

    func resetToDefaults() {
        update { $0 = AppSettings() }
    }

    private func persist(_ proposed: AppSettings) -> Bool {
        // 编辑闭包运行期间也可能发生外部写入。提交前再核对一次，失败时不发布变更。
        guard let data = try? JSONEncoder().encode(proposed), canWriteSettings() else { return false }
        defaults.set(data, forKey: storageKey)
        validatedData = data
        settings = proposed
        return true
    }
}
