import Combine
import XCTest
@testable import Pop

final class SettingsSchemaTests: XCTestCase {
    private func sample() -> AppSettings {
        var settings = AppSettings()
        settings.modifiedAt = Date(timeIntervalSince1970: 1_800_000_000)
        settings.appRings = [AppRing(bundleID: "com.apple.Notes", layout: RingLayout(slots: ["search", nil, nil, nil]))]
        settings.toolbar.enabled = true
        settings.toolbar.excludedBundleIDs = ["com.apple.Safari"]
        settings.setHotKey(KeyCombo(keyCode: 17, modifiers: 256), for: "translate")
        return settings
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func data(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
    }

    func testSyncAndBackupWriteBothMarkersAndReadLegacyFiles() throws {
        let settings = sample()
        let cloud = try JSONEncoder().encode(SyncEnvelope(device: "A", settings: settings))
        let backup = try SettingsBackup(settings: settings, plugins: []).encoded()
        for original in [cloud, backup] {
            var root = try object(original)
            var nested = try XCTUnwrap(root["settings"] as? [String: Any])
            XCTAssertEqual(root.removeValue(forKey: "schema") as? Int, AppSettings.currentSchema)
            XCTAssertEqual(nested.removeValue(forKey: "schema") as? Int, AppSettings.currentSchema)
            root["settings"] = nested
            let legacy = try data(root)
            if original == cloud {
                XCTAssertEqual(try JSONDecoder().decode(SyncEnvelope.self, from: legacy).settings, settings)
            } else {
                XCTAssertEqual(try SettingsBackup.decode(legacy).settings, settings)
            }
        }
    }

    func testFutureCloudSettingsNeverReachLastWriterWins() throws {
        let settings = sample()
        let envelope = try object(JSONEncoder().encode(SyncEnvelope(device: "A", settings: settings)))
        let nested = try XCTUnwrap(envelope["settings"] as? [String: Any])
        let future = AppSettings.currentSchema + 1
        for key in ["schema", "version", "nested"] {
            var root = envelope
            if key == "nested" {
                var copy = nested
                copy["schema"] = future
                root["settings"] = copy
            } else {
                root[key] = future
            }
            let remote = try data(root)
            for stamp in [Date.distantPast, Date.distantFuture] {
                var local = AppSettings()
                local.modifiedAt = stamp
                XCTAssertThrowsError(try SyncResolver.resolve(local: local, remoteValue: remote)) { error in
                    guard case SettingsFormatError.newer = error else { return XCTFail("Unexpected error: \(error)") }
                }
            }
        }
    }

    func testInvalidRemoteIsDifferentFromMissingRemote() throws {
        let local = sample()
        XCTAssertEqual(try SyncResolver.resolve(local: local, remoteValue: nil).action, .pushLocal)
        XCTAssertThrowsError(try SyncResolver.resolve(local: local, remoteValue: "bad"))
        XCTAssertThrowsError(try SyncResolver.resolve(local: local, remoteValue: Data("{".utf8)))
        for invalid in [0, -1, "2", NSNull(), true] as [Any] {
            var root = try object(JSONEncoder().encode(SyncEnvelope(device: "A", settings: local)))
            root["schema"] = invalid
            XCTAssertThrowsError(try SyncResolver.resolve(local: local, remoteValue: data(root)))
        }
    }

    func testFutureBackupReportsFieldsWithoutDisclosingValues() throws {
        let root = try object(SettingsBackup(settings: sample(), plugins: []).encoded())
        var settings = try XCTUnwrap(root["settings"] as? [String: Any])
        var toolbar = try XCTUnwrap(settings["toolbar"] as? [String: Any])
        toolbar["newOption"] = "PRIVATE_VALUE"
        settings["toolbar"] = toolbar
        settings["newFeature"] = "PRIVATE_VALUE"
        for key in ["schema", "version", "nested"] {
            var copy = root
            var nested = settings
            if key == "nested" {
                nested["schema"] = AppSettings.currentSchema + 1
            } else {
                copy[key] = AppSettings.currentSchema + 1
            }
            copy["settings"] = nested
            XCTAssertThrowsError(try SettingsBackup.decode(data(copy))) { error in
                guard let failure = error as? SettingsBackup.Failure else { return XCTFail("Unexpected error: \(error)") }
                XCTAssertTrue(failure.requiresUpdate)
                XCTAssertTrue(failure.message.contains("settings.toolbar.newOption"))
                XCTAssertTrue(failure.message.contains("settings.newFeature"))
                XCTAssertFalse(failure.message.contains("PRIVATE_VALUE"))
            }
        }
    }

    @MainActor
    func testUnreadableLocalValueIsNeverTreatedAsFreshInstall() async throws {
        let suite = "pop.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(SettingsStore(defaults: defaults, storageKey: "settings").isReadOnly)
        for badValue in ["bad" as NSString, Data("{".utf8) as NSData] as [NSObject] {
            defaults.set(badValue, forKey: "settings")
            let store = SettingsStore(defaults: defaults, storageKey: "settings")
            XCTAssertTrue(store.isReadOnly)
            store.applyRemote(sample())
            XCTAssertEqual(defaults.object(forKey: "settings") as? NSObject, badValue)
        }
    }

    @MainActor
    func testExternalUpgradeWhileRunningBlocksEveryWriteAndUpload() async throws {
        let suite = "pop.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let initial = sample()
        var newer = try object(JSONEncoder().encode(initial))
        newer["schema"] = AppSettings.currentSchema + 1
        newer["newFeature"] = true
        let original = try data(newer)
        enum Operation: CaseIterable { case edit, reset, remote, delayedUpload, duringEdit }
        for operation in Operation.allCases {
            defaults.set(try JSONEncoder().encode(initial), forKey: "settings")
            let store = SettingsStore(defaults: defaults, storageKey: "settings")
            XCTAssertFalse(store.isReadOnly)
            var changes: [AppSettings] = []
            let subscription = store.localChanges.sink { changes.append($0) }
            defer { subscription.cancel() }
            if operation != .duringEdit {
                defaults.set(original, forKey: "settings")
            }
            switch operation {
            case .edit:
                store.update { $0.searchEngine = .bing }
            case .reset:
                store.resetToDefaults()
            case .remote:
                store.applyRemote(AppSettings())
            case .delayedUpload:
                XCTAssertFalse(store.canWriteSettings())
            case .duringEdit:
                store.update {
                    $0.searchEngine = .bing
                    defaults.set(original, forKey: "settings")
                }
            }
            XCTAssertTrue(store.isReadOnly, "\(operation)")
            XCTAssertEqual(store.settings, initial, "\(operation)")
            XCTAssertEqual(defaults.data(forKey: "settings"), original, "\(operation)")
            XCTAssertTrue(changes.isEmpty, "\(operation)")
        }
    }

    @MainActor
    func testDowngradePreservesNewerLocalBytesForNextLaunch() async throws {
        let suite = "pop.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let current = sample()
        var newer = try object(JSONEncoder().encode(current))
        newer["schema"] = AppSettings.currentSchema + 1
        newer["newFeature"] = true
        let original = try data(newer)
        defaults.set(original, forKey: "settings")
        let old = SettingsStore(defaults: defaults, storageKey: "settings")
        XCTAssertTrue(old.isReadOnly)
        old.update { $0.searchEngine = .bing }
        old.applyRemote(current)
        old.resetToDefaults()
        let kept = try XCTUnwrap(defaults.data(forKey: "settings"))
        XCTAssertEqual(kept, original)
        // 新版本再次打开，验证它关心的字段仍可读。
        struct NewReader: Decodable {
            let appRings: [AppRing]
            let toolbar: ToolbarSettings
            let pluginHotKeys: [PluginHotKey]
            let newFeature: Bool
        }
        let restored = try JSONDecoder().decode(NewReader.self, from: kept)
        XCTAssertEqual(restored.appRings, current.appRings)
        XCTAssertEqual(restored.toolbar, current.toolbar)
        XCTAssertEqual(restored.pluginHotKeys, current.pluginHotKeys)
        XCTAssertTrue(restored.newFeature)
    }
}
