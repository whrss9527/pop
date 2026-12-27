import AppKit
import Combine
import SwiftUI

/// 列表卡片的回车和 ⌘1–9 共用同一套执行规则。方向键和搜索文字由各自的卡片处理。
enum PickerActivation {
    static func handle(_ event: NSEvent, onReturn: () -> Void, onShortcut: (Int) -> Void) -> Bool {
        // 上一个菜单里按下的键可能在新卡片中继续连发。吞掉连发，避免执行、安装或粘贴。
        if event.keyCode == 36 || event.keyCode == 76 {
            if !event.isARepeat { onReturn() }
            return true
        }
        guard event.modifierFlags.contains(.command),
              let characters = event.charactersIgnoringModifiers,
              let digit = Int(characters), (1...9).contains(digit) else { return false }
        if !event.isARepeat { onShortcut(digit - 1) }
        return true
    }
}

/// 「全部功能」列表：列出能处理当前内容的所有功能，可以搜索（支持拼音首字母）。
/// 搜索时也列出没装的插件包，点一下装上，装好就用。
@MainActor
final class PluginChooserModel: ObservableObject {
    /// 搜索用的字：名字（原文、拼音、首字母）和说明。名字对得上的排在只有说明对得上的前面
    private struct Entry {
        let info: PluginInfo
        let nameKeys: [String]
        let keys: [String]
    }

    private struct PackageEntry {
        let package: PluginPackage
        let nameKeys: [String]
        let keys: [String]
    }

    private let entries: [Entry]
    private let packageEntries: [PackageEntry]
    @Published var query = "" {
        didSet { refilter() }
    }
    @Published private(set) var results: [PluginInfo]
    /// 和搜索的字对得上、还没装的插件包（排在已装的功能后面）
    @Published private(set) var packages: [PluginPackage] = []
    /// 选中的行：先是已装的功能，接着是没装的插件包
    @Published var selection = 0
    var onRun: (PluginInfo) -> Void = { _ in }
    var onInstall: (PluginPackage) -> Void = { _ in }
    /// 最近用过的功能（排在列表前面，行上带一个小钟）
    let recent: Set<String>
    /// 插件包的安装状态、下载大小从这里读
    let manager: PluginManager?
    private var managerChanges: AnyCancellable?

    init(plugins: [PluginInfo], recent: Set<String> = [], packages: [PluginPackage] = [], manager: PluginManager? = nil) {
        entries = plugins.map { info in
            let names = SearchText.keys(for: info.name)
            return Entry(info: info, nameKeys: names, keys: names + [info.summary.lowercased()])
        }
        // 插件包的 ID 和功能 ID 也能搜（zip、jwt 这样的），和名字一样排在前面
        packageEntries = packages.map { package in
            let names = SearchText.keys(for: package.name) + [package.id.lowercased()] + package.functions.map { $0.lowercased() }
            return PackageEntry(package: package, nameKeys: names, keys: names + [package.summary.lowercased()])
        }
        results = plugins
        self.recent = recent
        self.manager = manager
        // 正在下载、装好了、装失败了：列表跟着变
        managerChanges = manager?.objectWillChange.sink { [weak self] _ in
            MainActor.assumeIsolated {
                self?.objectWillChange.send()
            }
        }
    }

    private func refilter() {
        // 名字对得上的在前，只有说明里提到的在后（搜「sound」时「声音设备」排在说明里提到声音的「录屏」前面），各自保持原来的顺序
        let matched = entries.filter { SearchText.matches(query, keys: $0.keys) }
        results = Self.namesFirst(matched) { SearchText.matches(query, keys: $0.nameKeys) }.map(\.info)
        // 没装的只在搜索时列出来，不然列表太长
        let searching = !query.allSatisfy(\.isWhitespace)
        let packageMatches = searching ? packageEntries.filter { SearchText.matches(query, keys: $0.keys) } : []
        packages = Self.namesFirst(packageMatches) { SearchText.matches(query, keys: $0.nameKeys) }.map(\.package)
        selection = 0
    }

    /// 稳定地把名字对得上的挪到前面
    private static func namesFirst<T>(_ items: [T], byName: (T) -> Bool) -> [T] {
        items.filter(byName) + items.filter { !byName($0) }
    }

    private var rowCount: Int {
        results.count + packages.count
    }

    func move(_ delta: Int) {
        guard rowCount > 0 else { return }
        selection = min(max(selection + delta, 0), rowCount - 1)
    }

    /// 已装的功能直接用，没装的插件包先装上
    func activate(_ index: Int) {
        if results.indices.contains(index) {
            onRun(results[index])
        } else if packages.indices.contains(index - results.count) {
            onInstall(packages[index - results.count])
        }
    }

    /// 选中那一行在列表里的 ID（滚动到它用）
    var selectedRowID: String? {
        if results.indices.contains(selection) {
            return results[selection].id
        }
        guard packages.indices.contains(selection - results.count) else { return nil }
        return Self.rowID(packages[selection - results.count])
    }

    static func rowID(_ package: PluginPackage) -> String {
        "package-\(package.id)"
    }

    func status(of package: PluginPackage) -> PluginManager.Status {
        manager?.status(of: package) ?? .notInstalled
    }

    func downloadSize(of package: PluginPackage) -> Int64? {
        manager?.index?.entry(id: package.id)?.size
    }

    /// ↑↓ 选择，回车执行，⌘1–9 直接执行。返回 true 表示已处理。
    func handleKey(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 125:
            move(1)
            return true
        case 126:
            move(-1)
            return true
        default:
            break
        }
        return PickerActivation.handle(event, onReturn: {
            activate(selection)
        }, onShortcut: { index in
            if results.indices.contains(index) {
                onRun(results[index])
            }
        })
    }
}

struct PluginChooserView: View {
    @ObservedObject var model: PluginChooserModel
    var onClose: () -> Void
    @FocusState private var searchFocused: Bool
    @Namespace private var selectionSpace

    var body: some View {
        CardContainer(title: String(localized: "全部功能"), subtitle: String(localized: "↑↓ 选择 · ⏎ 执行"), onClose: onClose) {
            TextField("搜索功能，比如 fy 找到翻译", text: $model.query)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(model.results.enumerated()), id: \.element.id) { index, info in
                            actionRow(info, index: index)
                        }
                        if !model.packages.isEmpty {
                            Text("没装的插件 · 点一下装上就能用")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.top, model.results.isEmpty ? 0 : 8)
                                .padding(.bottom, 2)
                            ForEach(Array(model.packages.enumerated()), id: \.element.id) { offset, package in
                                let index = model.results.count + offset
                                packageRow(package, index: index)
                            }
                        }
                    }
                    .animation(Motion.selection, value: model.selection)
                }
                .frame(height: 300)
                .overlay {
                    if model.results.isEmpty && model.packages.isEmpty {
                        Text("没有匹配的功能")
                            .foregroundStyle(.secondary)
                    }
                }
                .onChange(of: model.selection) { _, _ in
                    guard let id = model.selectedRowID else { return }
                    proxy.scrollTo(id)
                }
                .onChange(of: model.query) { _, _ in
                    // 重新搜索时索引可能仍为 0，但旧的手动滚动位置不能藏住新选中的首项。
                    guard let id = model.selectedRowID else { return }
                    proxy.scrollTo(id, anchor: .top)
                }
            }
        }
        .task {
            searchFocused = true
        }
    }

    private func actionRow(_ info: PluginInfo, index: Int) -> some View {
        Button {
            model.onRun(info)
        } label: {
            PluginChooserRow(info: info, index: index, isRecent: model.recent.contains(info.id))
        }
        .buttonStyle(.plain)
        .selectionHighlight(index == model.selection, in: selectionSpace)
        .id(info.id)
        .accessibilityLabel(Text(info.name))
        .accessibilityHint(Text(info.summary))
        .accessibilityAddTraits(index == model.selection ? .isSelected : [])
        .accessibilityIdentifier("chooser-action-\(info.id)")
    }

    private func packageRow(_ package: PluginPackage, index: Int) -> some View {
        let status = model.status(of: package)
        return Button {
            model.activate(index)
        } label: {
            PluginPackageChooserRow(package: package, status: status, downloadSize: model.downloadSize(of: package))
        }
        .buttonStyle(.plain)
        .selectionHighlight(index == model.selection, in: selectionSpace)
        .id(PluginChooserModel.rowID(package))
        .disabled(status == .installing)
        .accessibilityLabel(Text(package.name))
        .accessibilityHint(Text(package.summary))
        .accessibilityValue(Text(PluginPackageChooserRow.statusDescription(status)))
        .accessibilityAddTraits(index == model.selection ? .isSelected : [])
        .accessibilityIdentifier("chooser-package-\(package.id)")
    }
}

struct PluginChooserRow: View {
    let info: PluginInfo
    let index: Int
    var isRecent = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: info.symbol)
                .font(.system(size: 15))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(info.name)
                Text(info.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if isRecent {
                Image(systemName: "clock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("最近用过")
            }
            if info.source == .user {
                Text("插件")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if index < 9 {
                Text("⌘\(index + 1)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// 「全部功能」里没装的插件包：写着装上要下载多大；正在下载、装失败也显示在这一行
struct PluginPackageChooserRow: View {
    let package: PluginPackage
    let status: PluginManager.Status
    let downloadSize: Int64?

    static func statusDescription(_ status: PluginManager.Status) -> String {
        switch status {
        case .notInstalled: return String(localized: "未安装")
        case .installing: return String(localized: "正在下载…")
        case .installed: return String(localized: "已安装")
        case .failed(let message): return String(localized: "装不上：\(message)")
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: package.symbol)
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(package.name)
                    .foregroundStyle(.secondary)
                if case .failed(let message) = status {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                        .help(message)
                } else {
                    Text(package.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            trailing
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var trailing: some View {
        switch status {
        case .installing:
            ProgressView()
                .controlSize(.small)
        case .installed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            badge(String(localized: "重试"))
        case .notInstalled:
            badge(downloadSize.map { String(localized: "安装 · \(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file))") }
                  ?? String(localized: "安装"))
        }
    }

    private func badge(_ title: String) -> some View {
        Text(title)
            .font(.caption)
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.accentColor.opacity(0.14)))
    }
}
