import Foundation

/// 把设置（圆盘、规则、快捷键、常用短语……）和自己写的插件导出成一个 JSON 文件，
/// 换一台 Mac、或者用的是没有 iCloud 同步的版本时再导入。AI 的 API Key 存在钥匙串里，不会导出。
struct SettingsBackup: Codable {
    static let formatName = "pop-settings"

    var format = SettingsBackup.formatName
    private(set) var version = 1
    private(set) var schema = AppSettings.currentSchema
    var exportedAt: Date
    /// 导出时 Pop 的版本
    var appVersion: String?
    var settings: AppSettings
    var plugins: [PluginManifest]

    struct Failure: Error, Equatable {
        let message: String
        var requiresUpdate = false
    }

    init(settings: AppSettings, plugins: [PluginManifest], appVersion: String? = nil, exportedAt: Date = Date()) {
        self.settings = settings
        self.plugins = plugins
        self.appVersion = appVersion
        self.exportedAt = exportedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard try c.decode(String.self, forKey: .format) == Self.formatName else {
            throw Failure(message: String(localized: "这不是 Pop 导出的设置文件"))
        }
        try c.checkSettingsSchema(.schema, version: .version)
        settings = try c.decode(AppSettings.self, forKey: .settings)
        exportedAt = try c.decode(Date.self, forKey: .exportedAt)
        appVersion = try c.decodeIfPresent(String.self, forKey: .appVersion)
        plugins = try c.decode([PluginManifest].self, forKey: .plugins)
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) throws -> SettingsBackup {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(SettingsBackup.self, from: data)
        } catch SettingsFormatError.newer {
            let fields = incompatibleFields(in: data, decoder: decoder)
            let message = fields.isEmpty
                ? String(localized: "备份由新版 Pop 创建，当前版本无法保留全部设置。未导入任何设置或插件。")
                : String(localized: "当前版本可能丢失这些字段：\(fields.joinedAsList())。未导入任何设置或插件。")
            throw Failure(message: message, requiresUpdate: true)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure(message: String(localized: "读不了这个文件：不是 Pop 导出的设置，或者文件已经损坏"))
        }
    }

    /// 仅用副本预览旧版编解码会舍弃的字段名，绝不返回可导入的降级配置或显示字段的值。
    private static func incompatibleFields(in data: Data, decoder: JSONDecoder) -> [String] {
        guard var source = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var settings = source["settings"] as? [String: Any] else { return [] }
        source["version"] = 1
        source.removeValue(forKey: "schema")
        settings.removeValue(forKey: "schema")
        source["settings"] = settings
        guard let copy = try? JSONSerialization.data(withJSONObject: source),
              let preview = try? decoder.decode(SettingsBackup.self, from: copy),
              let encoded = try? preview.encoded(),
              let projected = try? JSONSerialization.jsonObject(with: encoded) else { return [] }

        var paths: [String] = []
        func compare(_ original: Any, _ restored: Any?, at path: String) {
            guard paths.count < 8 else { return }
            if let fields = original as? [String: Any], let result = restored as? [String: Any] {
                for key in fields.keys.sorted() {
                    let name = String(key.prefix(64)).components(separatedBy: .controlCharacters).joined()
                    guard let field = fields[key] else { continue }
                    compare(field, result[key], at: path.isEmpty ? name : "\(path).\(name)")
                }
            } else if let values = original as? [Any], let result = restored as? [Any], values.count == result.count {
                for index in values.indices {
                    compare(values[index], result[index], at: "\(path)[\(index)]")
                }
            } else if (original as? NSObject)?.isEqual(restored) != true {
                paths.append(path)
            }
        }
        compare(source, projected, at: "")
        return paths
    }

    /// 导出文件的默认名字：「Pop 设置 2026-09-29.json」
    static func suggestedFileName(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return String(localized: "Pop 设置 \(formatter.string(from: date)).json")
    }

    /// 导入前给用户看的说明
    var summary: String {
        var parts = [String(localized: "圆盘、直达规则、唤起方式和快捷键、翻译、剪贴板、AI 接口设置")]
        if !settings.snippets.isEmpty { parts.append(String(localized: "\(settings.snippets.count) 条常用短语")) }
        if !plugins.isEmpty { parts.append(String(localized: "\(plugins.count) 个自己写的插件")) }
        return parts.joinedAsList()
    }
}
