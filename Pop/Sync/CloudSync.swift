import Combine
import Foundation
import Security
import SystemConfiguration

/// 上传到 iCloud 的内容：设置本身 + 来自哪台设备（显示用）。
struct SyncEnvelope: Codable, Equatable {
    private(set) var version = 1
    private(set) var schema = AppSettings.currentSchema
    var device: String
    var settings: AppSettings

    init(device: String, settings: AppSettings) {
        self.device = device
        self.settings = settings
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try c.checkSettingsSchema(.schema, version: .version)
        device = try c.decode(String.self, forKey: .device)
        settings = try c.decode(AppSettings.self, forKey: .settings)
    }
}

/// 上传到 iCloud 的用户插件列表（和设置分开存，插件多了也不影响设置的同步）。
struct PluginSyncEnvelope: Codable, Equatable {
    var version = 1
    var device: String
    var modifiedAt: Date
    var plugins: [PluginManifest]
}

/// 决定本地和云端谁更新（最后修改者优先）。
enum SyncResolver {
    enum Action: Equatable {
        /// 云端更新，采用云端
        case applyRemote
        /// 本地更新（或云端没有），上传本地
        case pushLocal
        case none
    }

    static func resolve(localModifiedAt: Date, remoteModifiedAt: Date?, sameContent: Bool) -> Action {
        guard let remoteModifiedAt else {
            // 云端还没有数据：本地改过才上传，全新安装的默认设置不去覆盖别人。
            return localModifiedAt > .distantPast ? .pushLocal : .none
        }
        if remoteModifiedAt > localModifiedAt {
            return sameContent ? .none : .applyRemote
        }
        if localModifiedAt > remoteModifiedAt {
            return .pushLocal
        }
        return .none
    }

    /// 缺少云端数据和读不懂已有数据必须分开，后者禁止上传。延迟写入也经过这里。
    static func resolve(local: AppSettings, remoteValue: Any?) throws -> (action: Action, remote: SyncEnvelope?) {
        let remote = try remoteValue.map { value in
            guard let data = value as? Data else { throw SettingsFormatError.invalid }
            return try JSONDecoder().decode(SyncEnvelope.self, from: data)
        }
        return (resolve(local: local, remote: remote?.settings), remote)
    }

    static func resolve(local: AppSettings, remote: AppSettings?) -> Action {
        resolve(localModifiedAt: local.modifiedAt, remoteModifiedAt: remote?.modifiedAt,
                sameContent: remote?.hasSameContent(as: local) ?? false)
    }
}

/// 通过 iCloud 键值存储（NSUbiquitousKeyValueStore）在多台 Mac 之间同步设置和用户插件。
/// 数据很小（几 KB），键值存储最合适：不用建 CloudKit 表结构，系统负责推送和离线合并。
@MainActor
final class CloudSync: ObservableObject {
    @Published private(set) var isEnabled: Bool
    @Published private(set) var statusText = String(localized: "未开启")
    @Published private(set) var settingsWarning: String?
    @Published private(set) var lastSyncDate: Date?
    @Published private(set) var lastRemoteDevice: String? = nil

    /// 当前构建是否带有 iCloud 键值存储能力（没有付费开发者账号签名时没有）。
    let isAvailableInBuild: Bool

    private let settingsStore: SettingsStore
    private let pluginStore: PluginStore
    private var store: NSUbiquitousKeyValueStore?
    private var cancellables = Set<AnyCancellable>()
    private var settingsPush: DispatchWorkItem?
    private var pluginsPush: DispatchWorkItem?
    private var externalChangeObserver: NSObjectProtocol?

    private static let settingsKey = "pop.settings.v1"
    private static let pluginsKey = "pop.plugins.v1"
    private static let enabledKey = "pop.icloudSyncEnabled"
    private static let lastSyncKey = "pop.icloudLastSync"
    static let entitlement = "com.apple.developer.ubiquity-kvstore-identifier"

    init(settingsStore: SettingsStore, pluginStore: PluginStore) {
        self.settingsStore = settingsStore
        self.pluginStore = pluginStore
        isAvailableInBuild = Self.hasEntitlement(Self.entitlement)
        isEnabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
        lastSyncDate = UserDefaults.standard.object(forKey: Self.lastSyncKey) as? Date

        settingsStore.localChanges
            .sink { [weak self] _ in
                self?.scheduleSettingsPush()
            }
            .store(in: &cancellables)
        pluginStore.localChanges
            .sink { [weak self] _ in
                self?.schedulePluginsPush()
            }
            .store(in: &cancellables)
    }

    func start() {
        guard isAvailableInBuild else {
            statusText = String(localized: "当前构建未启用 iCloud")
            return
        }
        guard isEnabled else {
            statusText = String(localized: "未开启")
            return
        }
        let store = self.store ?? NSUbiquitousKeyValueStore.default
        if self.store == nil {
            self.store = store
            externalChangeObserver = NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                                                            object: store, queue: .main) { [weak self] notification in
                let reason = notification.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
                MainActor.assumeIsolated {
                    self?.handleExternalChange(reason: reason)
                }
            }
        }
        if FileManager.default.ubiquityIdentityToken == nil {
            statusText = String(localized: "没有登录 iCloud（登录后会自动同步）")
        } else {
            statusText = String(localized: "已开启")
        }
        _ = store.synchronize()
        reconcile()
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        if enabled {
            start()
        } else {
            settingsPush?.cancel()
            pluginsPush?.cancel()
            settingsWarning = nil
            statusText = String(localized: "未开启")
        }
    }

    func syncNow() {
        guard isEnabled, isAvailableInBuild else { return }
        _ = store?.synchronize()
        reconcile()
    }

    // MARK: - 内部

    private func handleExternalChange(reason: Int?) {
        guard isEnabled else { return }
        switch reason {
        case NSUbiquitousKeyValueStoreQuotaViolationChange:
            statusText = String(localized: "iCloud 存储空间超出配额")
        case NSUbiquitousKeyValueStoreAccountChange:
            statusText = FileManager.default.ubiquityIdentityToken == nil ? String(localized: "iCloud 账号已退出") : String(localized: "iCloud 账号已切换")
            reconcile()
        default:
            reconcile()
        }
    }

    /// 比较本地和云端，决定采用哪一边。设置和插件各自独立判断。
    private func reconcile() {
        guard let store, isEnabled else { return }
        reconcileSettings(store)
        reconcilePlugins(store)
    }

    private func reconcileSettings(_ store: NSUbiquitousKeyValueStore) {
        guard isEnabled, settingsStore.canWriteSettings() else { return }
        do {
            let (action, remote) = try SyncResolver.resolve(local: settingsStore.settings,
                                                            remoteValue: store.object(forKey: Self.settingsKey))
            settingsWarning = nil
            lastRemoteDevice = remote?.device
            switch action {
            case .applyRemote:
                if let remote {
                    settingsStore.applyRemote(remote.settings)
                    markSynced()
                }
            case .pushLocal:
                pushSettings()
            case .none:
                markSynced()
            }
        } catch {
            settingsPush?.cancel()
            lastRemoteDevice = nil
            if case SettingsFormatError.newer = error {
                settingsWarning = String(localized: "另一台 Mac 的 Pop 更新了。请更新这台 Mac 上的 Pop，再同步设置。")
            } else {
                settingsWarning = String(localized: "无法读取云端设置，已暂停同步设置。")
            }
        }
    }

    private func reconcilePlugins(_ store: NSUbiquitousKeyValueStore) {
        let remote = store.data(forKey: Self.pluginsKey).flatMap { try? JSONDecoder().decode(PluginSyncEnvelope.self, from: $0) }
        let action = SyncResolver.resolve(localModifiedAt: pluginStore.modifiedAt,
                                          remoteModifiedAt: remote?.modifiedAt,
                                          sameContent: remote?.plugins == pluginStore.manifests)
        switch action {
        case .applyRemote:
            if let remote {
                pluginStore.applyRemote(remote.plugins, modifiedAt: remote.modifiedAt)
                markSynced()
            }
        case .pushLocal:
            pushPlugins()
        case .none:
            break
        }
    }

    /// 拖动滑块、连续编辑之类的修改合并成一次上传
    private func scheduleSettingsPush() {
        guard isEnabled, isAvailableInBuild else { return }
        settingsPush?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let store = self.store else { return }
                self.reconcileSettings(store)
            }
        }
        settingsPush = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
    }

    private func schedulePluginsPush() {
        guard isEnabled, isAvailableInBuild else { return }
        pluginsPush?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.pushPlugins()
            }
        }
        pluginsPush = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
    }

    private func pushSettings() {
        guard let store, isEnabled else { return }
        let envelope = SyncEnvelope(device: Self.deviceName, settings: settingsStore.settings)
        guard let data = try? JSONEncoder().encode(envelope), settingsStore.canWriteSettings() else { return }
        store.set(data, forKey: Self.settingsKey)
        _ = store.synchronize()
        lastRemoteDevice = envelope.device
        markSynced()
    }

    private func pushPlugins() {
        guard let store, isEnabled else { return }
        let envelope = PluginSyncEnvelope(device: Self.deviceName, modifiedAt: pluginStore.modifiedAt, plugins: pluginStore.manifests)
        guard let data = try? JSONEncoder().encode(envelope) else { return }
        store.set(data, forKey: Self.pluginsKey)
        _ = store.synchronize()
        markSynced()
    }

    private func markSynced() {
        // 单独同步了插件，不能把受阻的设置也标记为已同步。
        guard settingsWarning == nil, !settingsStore.isReadOnly else { return }
        let now = Date()
        lastSyncDate = now
        UserDefaults.standard.set(now, forKey: Self.lastSyncKey)
    }

    /// 「系统设置 → 通用 → 共享」里的电脑名称（Host.current() 可能会做网络查询，比较慢）。
    private static let deviceName: String = {
        (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
    }()

    /// 读取自身签名里的 entitlement，判断这次构建是否启用了 iCloud。
    private static func hasEntitlement(_ name: String) -> Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task, name as CFString, nil) != nil
    }
}
