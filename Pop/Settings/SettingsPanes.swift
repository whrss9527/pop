import AppKit
import SwiftUI
import Translation
import UniformTypeIdentifiers

// MARK: - 通用

struct GeneralSettingsView: View {
    @EnvironmentObject private var store: SettingsStore
    @EnvironmentObject private var permissions: PermissionMonitor
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var learnsUsage = PluginUsage.shared.isLearning
    @State private var launchError: String? = nil
    @State private var interfaceLanguage = InterfaceLanguage.stored()
    @State private var interfaceAppearance = InterfaceAppearance.stored()

    var body: some View {
        Form {
            Section("快速上手") {
                QuickStartRow(number: 1, title: String(localized: "授予辅助功能权限"),
                              detail: String(localized: "Pop 要靠它识别长按右键、读取选中的内容，所有处理都在本机完成。"))
                QuickStartRow(number: 2, title: String(localized: "按住右键，不要松开"),
                              detail: triggerHint)
                QuickStartRow(number: 3, title: String(localized: "菜单栏里的 ◎ 就是 Pop"),
                              detail: String(localized: "点它可以打开设置、暂停或退出。菜单栏图标太多时可能被刘海挡住；macOS 26 也可能在「系统设置 → 菜单栏」里把它隐藏了。找不到图标时，再次打开 Pop 应用就会弹出这个窗口。"))
            }

            Section("权限") {
                HStack(spacing: 10) {
                    Image(systemName: permissionSymbol)
                        .foregroundStyle(permissionReady ? Color.green : Color.orange)
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(permissionTitle)
                        Text(permissionDetail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !permissions.isTrusted {
                        Button("去授权") {
                            Permissions.requestAccessibility()
                            Permissions.openAccessibilitySettings()
                            if Distribution.isAppStore {
                                Permissions.revealApp()
                            }
                        }
                    } else if !permissions.isTriggerRunning {
                        Button("重启 Pop") {
                            AppRelauncher.relaunch()
                        }
                    }
                }
                // App Store 版：在访达里选中的文件，要先允许 Pop 访问所在的文件夹才读得了（见 FolderAccess）
                if Distribution.isAppStore {
                    FolderAccessRow()
                }
                // App Store 版的签名不会变，也不能在沙盒里清除授权记录
                if !permissions.isTrusted && !Distribution.isAppStore {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("列表里已经有 Pop、开关也打开了，但还是不生效？多半是更新后签名变了：先清除旧的授权记录，再授权一次。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("清除旧的授权记录") {
                            Task {
                                _ = await Permissions.resetAccessibility()
                                Permissions.requestAccessibility()
                                Permissions.openAccessibilitySettings()
                            }
                        }
                    }
                }
            }

            Section {
                Picker("鼠标", selection: store.binding(\.trigger.mode)) {
                    ForEach(TriggerMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                if store.settings.trigger.mode == .longPressRight {
                    LabeledContent("长按时长") {
                        HStack {
                            Slider(value: store.binding(\.trigger.holdDuration), in: TriggerSettings.holdDurationRange, step: 0.05)
                            Text("\(Int((store.settings.trigger.holdDuration * 1000).rounded())) ms")
                                .monospacedDigit()
                                .frame(width: 64, alignment: .trailing)
                        }
                    }
                    Toggle("松开右键后圆盘保持打开", isOn: store.binding(\.trigger.keepsRingOpen))
                }
                if store.settings.trigger.mode == .modifierRightClick {
                    Picker("修饰键", selection: store.binding(\.trigger.modifier)) {
                        ForEach(TriggerModifier.allCases) { modifier in
                            Text(modifier.title).tag(modifier)
                        }
                    }
                }
                Picker("键盘快捷键", selection: store.binding(\.trigger.hotKey)) {
                    ForEach(HotKeyPreset.available(keeping: store.settings.trigger.hotKey)) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                Toggle("拖着文件左右晃几下，打开暂存架", isOn: store.binding(\.trigger.shakeToOpenShelf))
            } header: {
                Text("唤起方式")
            } footer: {
                Text(triggerFooter)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("选中文字后显示工具条", isOn: store.binding(\.toolbar.enabled))
                if store.settings.toolbar.enabled {
                    BundleIDListView(keyPath: \.toolbar.excludedBundleIDs)
                }
            } header: {
                Text("选中文字后")
            } footer: {
                Text("拖着选中一段文字、双击选词或者三击选段后，在选区上方显示圆盘里前几个能处理这段文字的功能，点一下就执行，点「更多」打开完整的圆盘。只用辅助功能读取选中的文字，不碰剪贴板，读不到选区的 App 里不会出现；上面列出的 App 里也不出现。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                ExcludedAppsView()
            } header: {
                Text("排除的 App")
            } footer: {
                Text("在这些 App 里不响应鼠标唤起，比如依赖右键拖拽的游戏、远程桌面和虚拟机。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("其他") {
                Picker("外观", selection: $interfaceAppearance) {
                    ForEach(InterfaceAppearance.allCases) { appearance in
                        Text(appearance.title).tag(appearance)
                    }
                }
                .onChange(of: interfaceAppearance) { _, newValue in
                    InterfaceAppearance.store(newValue)
                    newValue.apply()
                }
                Picker("界面语言", selection: $interfaceLanguage) {
                    ForEach(InterfaceLanguage.allCases) { language in
                        Text(language.title).tag(language)
                    }
                }
                .onChange(of: interfaceLanguage) { _, newValue in
                    InterfaceLanguage.store(newValue)
                }
                if interfaceLanguage != InterfaceLanguage.atLaunch {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("重新启动 Pop 后生效")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("立即重新启动") {
                            AppRelauncher.relaunch()
                        }
                    }
                }
                Toggle("按使用习惯把常用的功能排在「全部功能」前面", isOn: $learnsUsage)
                    .onChange(of: learnsUsage) { _, on in
                        PluginUsage.shared.isLearning = on
                    }
                Button("清空功能使用记录") {
                    PluginUsage.shared.clear()
                }
                .help("使用记录只存在这台 Mac 上，不同步，也不在导出的设置里")
                Toggle("登录时自动启动", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, newValue in
                        guard newValue != LaunchAtLogin.isEnabled else { return }
                        do {
                            try LaunchAtLogin.setEnabled(newValue)
                            launchError = nil
                        } catch {
                            launchError = error.localizedDescription
                            launchAtLogin = LaunchAtLogin.isEnabled
                        }
                    }
                if let launchError {
                    Text(launchError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Button("恢复默认设置", role: .destructive) {
                    store.resetToDefaults()
                }
            }
        }
        .formStyle(.grouped)
    }
}

extension GeneralSettingsView {
    private var triggerFooter: String {
        let trigger = store.settings.trigger
        switch trigger.mode {
        case .longPressRight:
            let release = trigger.keepsRingOpen
                ? String(localized: "在圆心松开时圆盘保持打开，可以再用鼠标点选，点圆心或按 Esc 关闭。")
                : String(localized: "在圆心松开就关闭圆盘；想松开后再用鼠标点选的话，打开「松开右键后圆盘保持打开」。")
            return String(localized: "长按右键：短按仍然是系统右键菜单，按住超过设定时长才唤起 Pop。圆盘出来后按住不放，往某个方向一划再松开，就执行那一格的功能；") + release
        case .modifierRightClick, .middleClick:
            return String(localized: "按住时往某个方向一划再松开，可以直接执行那一格的功能；点一下的话圆盘保持打开，用鼠标点选，点圆心或按 Esc 关闭。")
        case .disabled:
            return String(localized: "只用键盘快捷键唤起：圆盘出来后用鼠标点选，或者按数字键选择，Esc 关闭。")
        }
    }

    private var permissionReady: Bool {
        permissions.isTrusted && permissions.isTriggerRunning
    }

    private var permissionSymbol: String {
        permissionReady ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
    }

    private var permissionTitle: String {
        if !permissions.isTrusted { return String(localized: "需要辅助功能权限") }
        return permissions.isTriggerRunning ? String(localized: "已获得辅助功能权限，Pop 已就绪") : String(localized: "已授权，但鼠标拦截还没生效")
    }

    private var permissionDetail: String {
        if !permissions.isTrusted {
            if Distribution.isAppStore {
                return String(localized: "点「去授权」，在打开的「辅助功能」列表下面点「+」选中 Pop（访达里已经选好了，也可以直接把它拖进列表），再打开开关。授权后不用重启，几秒内自动生效。")
            }
            return String(localized: "点「去授权」，在「系统设置 → 隐私与安全性 → 辅助功能」里打开 Pop。授权后不用重启，几秒内自动生效。")
        }
        if !permissions.isTriggerRunning {
            return String(localized: "偶尔刚授权时系统还没放行，点「重启 Pop」即可。")
        }
        return String(localized: "所有处理都在本机完成。")
    }

    private var triggerHint: String {
        let trigger = store.settings.trigger
        switch trigger.mode {
        case .longPressRight:
            let ms = Int((trigger.holdDuration * 1000).rounded())
            let ring = trigger.keepsRingOpen
                ? String(localized: "往要用的功能方向一划再松开，或者松开后再点选")
                : String(localized: "按住不放往要用的功能方向一划再松开即可，在圆心松开就关闭")
            return String(localized: "按住鼠标右键约 \(ms) 毫秒：选中了外文会直接翻译；其他情况弹出圆盘，\(ring)。普通点一下右键仍然是系统菜单。")
        case .modifierRightClick:
            return String(localized: "按住 \(trigger.modifier.title) 再点鼠标右键唤起 Pop。")
        case .middleClick:
            return String(localized: "点击鼠标中键唤起 Pop。")
        case .disabled:
            return trigger.hotKey == .none ? String(localized: "鼠标唤起已关闭，可以在下面设置一个键盘快捷键。") : String(localized: "用键盘快捷键 \(trigger.hotKey.title) 唤起 Pop。")
        }
    }
}

/// App Store 版：允许 Pop 读写的文件夹
private struct FolderAccessRow: View {
    @ObservedObject private var access = FolderAccess.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: access.folders.isEmpty ? "folder.badge.questionmark" : "folder")
                    .foregroundStyle(access.folders.isEmpty ? Color.orange : Color.green)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("文件夹访问")
                    Text(access.folders.isEmpty
                         ? String(localized: "在访达里选中文件再唤起 Pop，要先允许 Pop 访问文件所在的文件夹（一般选个人文件夹）。")
                         : String(localized: "Pop 能读写这些文件夹里的文件："))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("允许访问文件夹…") {
                    access.requestAccess()
                }
            }
            ForEach(access.folders, id: \.self) { folder in
                HStack {
                    Text(folder.path(percentEncoded: false))
                        .font(.caption)
                        .textSelection(.enabled)
                    Spacer()
                    Button("移除") {
                        access.remove(folder)
                    }
                    .controlSize(.small)
                }
            }
        }
    }
}

private struct QuickStartRow: View {
    let number: Int
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.accentColor))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .fontWeight(.medium)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }
}

struct ExcludedAppsView: View {
    var body: some View {
        BundleIDListView(keyPath: \.trigger.excludedBundleIDs)
    }
}

/// 一组 App（按 Bundle ID 保存），可以添加和移除。
struct BundleIDListView: View {
    @EnvironmentObject var store: SettingsStore
    let keyPath: WritableKeyPath<AppSettings, [String]>

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(store.settings[keyPath: keyPath], id: \.self) { bundleID in
                HStack(spacing: 8) {
                    if let icon = AppInfo.icon(for: bundleID) {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 18, height: 18)
                    }
                    Text(AppInfo.name(for: bundleID))
                    Text(bundleID)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        store.update { $0[keyPath: keyPath].removeAll { $0 == bundleID } }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                }
            }
            Button("添加 App…", action: addApps)
        }
    }

    private func addApps() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK else { return }
        let bundleIDs = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        let keyPath = self.keyPath
        store.update { settings in
            for id in bundleIDs where !settings[keyPath: keyPath].contains(id) {
                settings[keyPath: keyPath].append(id)
            }
        }
    }
}

// MARK: - 圆盘布局

struct RingSettingsView: View {
    @EnvironmentObject var store: SettingsStore
    let catalog: [PluginInfo]
    /// 正在编辑哪个 App 的圆盘；nil 是默认圆盘（所有没单独设置的 App）
    @State private var editing: String? = nil
    /// 左边列表的搜索词、分类（nil 是全部分类）、放没放上圆盘
    @State private var query = ""
    @State private var category: BuiltinCategory? = nil
    @State private var placement: RingFunctionFilter.Placement = .all
    @State private var selectedSlot = 0
    @State private var nameDraft = ""
    @FocusState private var nameFocused: Bool
    /// 放上或关掉提示后让提示重新计算（使用记录不是可观察的）
    @State private var suggestionRevision = 0

    private var installed: [PluginInfo] {
        catalog.filter { store.settings.isInstalled($0.id) }
    }

    /// 正在编辑的布局
    private var layout: RingLayout {
        editing.flatMap { id in store.settings.appRings.first { $0.bundleID == id }?.layout } ?? store.settings.ring
    }

    private func updateLayout(_ change: @escaping (inout RingLayout) -> Void) {
        let editing = self.editing
        store.update { settings in
            if let editing, let index = settings.appRings.firstIndex(where: { $0.bundleID == editing }) {
                change(&settings.appRings[index].layout)
            } else {
                change(&settings.ring)
            }
        }
    }

    private var slotCount: Binding<Int> {
        Binding(
            get: { layout.slotCount },
            set: { count in updateLayout { $0.setSlotCount(count) } }
        )
    }

    private var selectedPluginID: String? {
        layout.slots.indices.contains(selectedSlot) ? layout.slots[selectedSlot] : nil
    }

    private var selectedInfo: PluginInfo? {
        selectedPluginID.flatMap { id in catalog.first(where: { $0.id == id }) }
    }

    private func refreshNameDraft() {
        nameDraft = selectedPluginID.flatMap { layout.customDisplayName(for: $0) } ?? ""
    }

    private var appearanceControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("圆盘外观").font(.headline)
                Spacer()
                Button { updateLayout { $0.resetAppearance() } } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .frame(width: 24, height: 24)
                }
                    .buttonStyle(.borderless)
                    .help("恢复外观")
                    .accessibilityLabel(Text("恢复外观"))
                    .disabled(layout.appearance == .default)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("按钮形状").font(.caption).foregroundStyle(.secondary)
                Picker("按钮形状", selection: Binding(
                    get: { layout.appearance.shape },
                    set: { shape in updateLayout { $0.appearance.shape = shape } }
                )) {
                    Text("圆角").tag(RingButtonShape.roundedRectangle)
                    Text("圆形").tag(RingButtonShape.circle)
                    Text("方形").tag(RingButtonShape.square)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(maxWidth: .infinity)
            }
            VStack(spacing: 4) {
                HStack {
                    Text("按钮大小")
                    Spacer()
                    Text(layout.appearance.normalized.scale, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .frame(width: 48, alignment: .trailing)
                }
                Slider(value: Binding(
                    get: { layout.appearance.normalized.scale },
                    set: { scale in updateLayout { $0.appearance.scale = scale } }
                ), in: RingAppearance.scaleRange, step: 0.05)
                    .accessibilityLabel(Text("按钮大小"))
            }
            Divider()
            if let pluginID = selectedPluginID, let info = catalog.first(where: { $0.id == pluginID }) {
                HStack {
                    Text("显示名称").font(.caption).layoutPriority(1)
                    Spacer(minLength: 4)
                    Text("功能：\(info.name)").font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).layoutPriority(-1)
                }
                HStack {
                    TextField("显示名称", text: Binding(
                        get: { nameDraft },
                        set: { name in
                            nameDraft = String(name.prefix(RingLayout.maximumCustomNameLength))
                            let draft = nameDraft
                            updateLayout { $0.setCustomName(draft, for: pluginID) }
                        }
                    ), prompt: Text(info.name))
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel(Text("显示名称"))
                        .focused($nameFocused)
                        .onSubmit { nameFocused = false; refreshNameDraft() }
                        .help("只改变这个圆盘中的名称，留空使用原名。")
                    Button {
                        updateLayout { $0.setCustomName(nil, for: pluginID) }
                        nameDraft = ""
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.borderless)
                    .help("恢复名称")
                    .accessibilityLabel(Text("恢复名称"))
                    .disabled(layout.customDisplayName(for: pluginID) == nil)
                }
            } else {
                Text("选择一个功能修改名称").font(.caption).foregroundStyle(.secondary)
            }
            RingButtonAppearancePreview(appearance: layout.appearance, slotCount: layout.slotCount,
                                        name: selectedInfo.map { layout.customDisplayName(for: $0.id) ?? $0.name } ?? String(localized: "功能"),
                                        symbol: selectedInfo?.symbol ?? "plus")
                .frame(height: 104)
                .frame(maxWidth: .infinity)
            Text("实际大小").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
        }
        .frame(maxWidth: 400)
    }

    /// 常从「全部功能」里用、却不在正在编辑的圆盘上的功能
    private var suggestion: PluginInfo? {
        _ = suggestionRevision
        let onRing = Set(layout.slots.compactMap { $0 })
        return PluginUsage.shared.suggestions(excluding: onRing)
            .lazy.compactMap { id in installed.first { $0.id == id } }.first
    }

    /// 放到第一个空格子；没有空格子时加到下一档格子数，已经 12 格且都满了就放不下
    private func canPlace(_ layout: RingLayout) -> Bool {
        layout.slots.contains(nil) || RingLayout.allowedSlotCounts.contains { $0 > layout.slotCount }
    }

    private func place(_ info: PluginInfo) {
        updateLayout { layout in
            if let empty = layout.slots.firstIndex(where: { $0 == nil }) {
                layout.place(info.id, at: empty)
            } else if let next = RingLayout.allowedSlotCounts.first(where: { $0 > layout.slotCount }) {
                let index = layout.slotCount
                layout.setSlotCount(next)
                layout.place(info.id, at: index)
            }
        }
        suggestionRevision += 1
    }

    private func suggestionBanner(_ info: PluginInfo) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "lightbulb")
                .foregroundStyle(.secondary)
            Text("「\(info.name)」常从「全部功能」里用，可以放到圆盘上。")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("放到圆盘") { place(info) }
                .disabled(!canPlace(layout))
                .help(canPlace(layout) ? "" : String(localized: "圆盘已经满了，先拖掉一个功能"))
            Button {
                PluginUsage.shared.dismissSuggestion(info.id)
                suggestionRevision += 1
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("不再提示这个功能")
            .accessibilityLabel(Text("不再提示这个功能"))
        }
        .controlSize(.small)
        .padding(8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                if let suggestion {
                    suggestionBanner(suggestion)
                }
                Text("已安装的功能")
                    .font(.headline)
                Text("拖到右边的格子上放置；拖到已占用的格子会互换位置。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TextField("搜索功能", text: $query, prompt: Text("搜索功能，支持拼音首字母"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                HStack(spacing: 6) {
                    Picker("分类", selection: $category) {
                        Text("全部分类").tag(BuiltinCategory?.none)
                        Divider()
                        ForEach(BuiltinCategory.allCases) { category in
                            Text(category.title).tag(Optional(category))
                        }
                    }
                    .labelsHidden()
                    Picker("显示", selection: $placement) {
                        ForEach(RingFunctionFilter.Placement.allCases) { placement in
                            Text(placement.title).tag(placement)
                        }
                    }
                    .labelsHidden()
                }
                .controlSize(.small)
                // 按分类分组；搜索、过滤以后只列对得上的
                let sections = RingFunctionFilter.sections(installed, layout: layout, query: query, category: category, placement: placement)
                List {
                    if sections.isEmpty {
                        Text("没有匹配的功能")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(sections, id: \.category) { section in
                        Section(section.category.title) {
                            ForEach(section.functions) { info in
                                PluginRow(info: info, slotIndex: layout.index(of: info.id))
                                    .draggable(info.id)
                            }
                        }
                    }
                }
                .listStyle(.bordered)
            }
            .frame(width: 250)

            ScrollView {
              VStack(spacing: 14) {
                appPicker
                HStack(alignment: .center, spacing: 16) {
                    VStack(spacing: 12) {
                        RingEditorCanvas(layout: layout, catalog: catalog, installed: installed, selectedSlot: selectedSlot,
                                         onSelect: { selectedSlot = $0 }) { pluginID, index in
                            updateLayout { $0.place(pluginID, at: index) }
                        }
                        Text("点击预览中的按钮可修改名称。")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("圆盘预览已缩放；右侧显示按钮实际大小。")
                            .font(.caption2).foregroundStyle(.secondary)
                        Picker("格子数", selection: slotCount) {
                            ForEach(RingLayout.allowedSlotCounts, id: \.self) { count in
                                Text("\(count) 格").tag(count)
                            }
                        }
                        .pickerStyle(.menu)
                        .frame(width: 260)
                    }
                    .frame(width: 260)
                    appearanceControls.frame(width: 200)
                }
                HStack {
                    Text("格子上点右键可以直接选择功能或清空。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if editing == nil {
                        Button("恢复默认布局") {
                            nameFocused = false
                            store.update { $0.ring = .default }
                        }
                        .controlSize(.small)
                    } else {
                        Button("和默认圆盘一样") {
                            nameFocused = false
                            let base = store.settings.ring
                            updateLayout { $0 = base }
                        }
                        .controlSize(.small)
                    }
                }
              }
              .padding(.bottom, 8)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(20)
        .onAppear { refreshNameDraft() }
        .onChange(of: selectedPluginID) { refreshNameDraft() }
        .onChange(of: editing) { nameFocused = false; refreshNameDraft() }
        .onChange(of: nameFocused) { _, focused in if !focused { refreshNameDraft() } }
        .onChange(of: layout.slots.count) { _, count in selectedSlot = min(selectedSlot, max(0, count - 1)) }
        .onChange(of: layout.customNames) { if !nameFocused { refreshNameDraft() } }
        .onChange(of: store.settings.appRings) {
            // 正在编辑的 App 圆盘被删掉了（比如从另一台 Mac 同步过来）：回到默认圆盘
            if let editing, !store.settings.appRings.contains(where: { $0.bundleID == editing }) {
                self.editing = nil
            }
        }
    }

    /// 选择编辑默认圆盘还是某个 App 专用的圆盘
    private var appPicker: some View {
        HStack(spacing: 8) {
            Picker("圆盘", selection: $editing) {
                Text("默认（所有 App）").tag(String?.none)
                ForEach(store.settings.appRings) { appRing in
                    Text(AppInfo.name(for: appRing.bundleID)).tag(Optional(appRing.bundleID))
                }
            }
            .frame(width: 260)
            Button("为 App 单独设置…", action: addAppRing)
                .controlSize(.small)
            if let editing {
                Button("删除") {
                    store.update { $0.appRings.removeAll { $0.bundleID == editing } }
                    self.editing = nil
                }
                .controlSize(.small)
                .help("这个 App 改回用默认圆盘")
            }
        }
    }

    /// 选一个 App，从默认圆盘复制一份给它单独调整
    private func addAppRing() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = String(localized: "单独设置")
        guard panel.runModal() == .OK, let url = panel.url, let bundleID = Bundle(url: url)?.bundleIdentifier else { return }
        store.update { settings in
            if !settings.appRings.contains(where: { $0.bundleID == bundleID }) {
                settings.appRings.append(AppRing(bundleID: bundleID, layout: settings.ring))
            }
        }
        editing = bundleID
    }
}

/// 圆盘设置左边的功能列表：按搜索词（支持拼音、拼音首字母）、分类、放没放上圆盘过滤，按分类分组
enum RingFunctionFilter {
    enum Placement: CaseIterable, Identifiable {
        case all
        case unplaced
        case placed

        var id: Self { self }

        var title: String {
            switch self {
            case .all: return String(localized: "全部")
            case .unplaced: return String(localized: "未放置")
            case .placed: return String(localized: "已放置")
            }
        }
    }

    struct Section {
        let category: BuiltinCategory
        let functions: [PluginInfo]
    }

    static func sections(_ functions: [PluginInfo], layout: RingLayout, query: String, category: BuiltinCategory?,
                         placement: Placement) -> [Section] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let matched = functions.filter { info in
            switch placement {
            case .all: break
            case .unplaced: guard layout.index(of: info.id) == nil else { return false }
            case .placed: guard layout.index(of: info.id) != nil else { return false }
            }
            return trimmed.isEmpty || SearchText.matches(trimmed, keys: SearchText.keys(for: info.name) + [info.summary.lowercased()])
        }
        return BuiltinCategory.allCases.compactMap { current in
            guard category == nil || category == current else { return nil }
            let members = matched.filter { BuiltinCategory.of($0.id) == current }
            return members.isEmpty ? nil : Section(category: current, functions: members)
        }
    }
}

struct PluginRow: View {
    let info: PluginInfo
    let slotIndex: Int?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: info.symbol)
                .frame(width: 22)
            Text(info.name)
            Spacer()
            Text(slotIndex.map { String(localized: "第 \($0 + 1) 格") } ?? String(localized: "未放置"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

struct RingEditorCanvas: View {
    let layout: RingLayout
    let catalog: [PluginInfo]
    let installed: [PluginInfo]
    var selectedSlot: Int = 0
    var onSelect: (Int) -> Void = { _ in }
    let onPlace: (String?, Int) -> Void

    @State var targetedSlot: Int? = nil

    var body: some View {
        let model = makePreview()
        if let placement = model.placement {
            let scale = min(1, 260 / max(placement.frame.width, placement.frame.height))
            ZStack(alignment: .topLeading) {
                RingMenuView(model: model, presentation: OverlayPresentation(phase: .shown), reduceMotionOverride: true)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                ForEach(Array(layout.slots.enumerated()), id: \.offset) { index, pluginID in
                    let frame = placement.labelFrame(index, hoverSafe: false)
                    slot(index: index, pluginID: pluginID, size: frame.size)
                        .position(x: frame.midX - placement.frame.minX, y: placement.frame.maxY - frame.midY)
                }
            }
            .frame(width: placement.frame.width, height: placement.frame.height)
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: placement.frame.width * scale, height: placement.frame.height * scale, alignment: .topLeading)
            .frame(width: 260, height: 260)
            .help("预览会缩放以完整显示圆盘。")
        }
    }

    private func makePreview() -> RingViewModel {
        let model = RingViewModel(layout: layout, catalog: catalog, installed: Set(installed.map(\.id)),
                                  content: ContentClassifier.classify(.text("Hello")), hapticFeedback: {})
        model.freezePlacement(anchor: .zero, safeFrame: CGRect(x: -2000, y: -2000, width: 4000, height: 4000))
        model.setHovered(selectedSlot)
        return model
    }

    private func slot(index: Int, pluginID: String?, size: CGSize) -> some View {
        let info = pluginID.flatMap { id in catalog.first(where: { $0.id == id }) }
        let isTargeted = targetedSlot == index
        let metrics = RingButtonMetrics(slotCount: layout.slotCount, appearance: layout.appearance)
        let shape = RoundedRectangle(cornerRadius: metrics.cornerRadius, style: .circular)
        return Button { onSelect(index) } label: {
            shape.fill(Color.accentColor.opacity(isTargeted ? 0.25 : 0))
                .overlay {
                    shape.strokeBorder(Color.accentColor.opacity(isTargeted || selectedSlot == index ? 0.8 : 0),
                                       lineWidth: isTargeted ? 2 : 1)
                }
                .frame(width: size.width, height: size.height)
                .contentShape(shape)
                .accessibilityLabel(Text(info.flatMap { layout.customDisplayName(for: $0.id) } ?? info?.name ?? String(localized: "空格子")))
                .accessibilityValue(selectedSlot == index ? Text("已选中") : Text(""))
                .accessibilityHint(Text("点击预览中的按钮可修改名称。"))
        }
        .buttonStyle(.plain)
        .dropDestination(for: String.self) { items, _ in
            guard let id = items.first else { return false }
            onPlace(id, index)
            onSelect(index)
            return true
        } isTargeted: { targeted in
            if targeted {
                targetedSlot = index
            } else if targetedSlot == index {
                targetedSlot = nil
            }
        }
        .contextMenu {
            // 按分类分成子菜单，功能多了也好找
            ForEach(BuiltinCategory.allCases) { category in
                let members = installed.filter { BuiltinCategory.of($0.id) == category }
                if !members.isEmpty {
                    Menu(category.title) {
                        ForEach(members) { plugin in
                            Button(plugin.name) { onPlace(plugin.id, index); onSelect(index) }
                        }
                    }
                }
            }
            Divider()
            Button("清空这一格") { onPlace(nil, index); onSelect(index) }
        }
        .help(info?.summary ?? String(localized: "空格子"))
    }
}

// MARK: - 直达规则

struct RulesSettingsView: View {
    @EnvironmentObject var store: SettingsStore
    let catalog: [PluginInfo]

    var body: some View {
        Form {
            Section {
                ForEach(store.settings.rules) { rule in
                    RuleRow(rule: rule, candidates: candidates(for: rule.condition)) { updated in
                        store.update { settings in
                            if let index = settings.rules.firstIndex(where: { $0.condition == updated.condition }) {
                                settings.rules[index] = updated
                            }
                        }
                    }
                }
            } header: {
                Text("选中的内容满足条件时，不弹圆盘，直接执行对应功能")
            } footer: {
                Text("从上到下依次匹配。没有命中任何规则、或者什么都没选中时，弹出圆盘。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func candidates(for condition: RuleCondition) -> [PluginInfo] {
        catalog.filter { info in
            store.settings.isInstalled(info.id) && !info.accepts.isEmpty && !info.accepts.isDisjoint(with: condition.impliedKinds)
        }
    }
}

struct RuleRow: View {
    let rule: DirectRule
    let candidates: [PluginInfo]
    let onChange: (DirectRule) -> Void

    var body: some View {
        HStack {
            Toggle(rule.condition.title, isOn: Binding(
                get: { rule.enabled },
                set: { enabled in
                    var updated = rule
                    updated.enabled = enabled
                    onChange(updated)
                }
            ))
            Spacer()
            Picker("", selection: Binding(
                get: { rule.pluginID ?? "" },
                set: { id in
                    var updated = rule
                    updated.pluginID = id.isEmpty ? nil : id
                    onChange(updated)
                }
            )) {
                Text("（弹出圆盘）").tag("")
                ForEach(candidates) { info in
                    Text(info.name).tag(info.id)
                }
            }
            .labelsHidden()
            .frame(width: 180)
            .disabled(!rule.enabled)
        }
    }
}

extension RuleCondition {
    /// 满足这个条件的内容一定具备的特征（比如「外文」一定也是「文本」）
    var impliedKinds: Set<ContentKind> {
        switch self {
        case .files: return [.files]
        case .image: return [.image]
        case .anyText: return [.text]
        default: return [.text, kind]
        }
    }
}

// MARK: - 翻译

struct TranslationSettingsView: View {
    @EnvironmentObject private var store: SettingsStore

    var body: some View {
        Form {
            Section {
                Picker("默认用", selection: store.binding(\.translation.engine)) {
                    ForEach(TranslationEngine.allCases) { engine in
                        Text(engine.longTitle).tag(engine)
                    }
                }
            } header: {
                Text("翻译引擎")
            } footer: {
                Text("系统翻译用 macOS 自带的离线翻译：不联网、不收费、原文不离开这台 Mac，但长段落译得比较生硬。AI 翻译用「设置 → AI」里的模型；DeepL 要填自己的 API Key。选的引擎现在用不了时（还没填 Key、AI 没设置好）先用系统翻译。翻译卡片上可以临时换引擎，也可以选「对比」把几家的译文放在一起看。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("目标语言") {
                Picker("外文译为", selection: store.binding(\.translation.foreignTarget)) {
                    ForEach(LanguageOption.translationTargets) { option in
                        Text(option.name).tag(option.id)
                    }
                }
                Picker("中文译为", selection: store.binding(\.translation.chineseTarget)) {
                    ForEach(LanguageOption.translationTargets) { option in
                        Text(option.name).tag(option.id)
                    }
                }
            }
            Section {
                DeepLKeyView()
            } header: {
                Text("DeepL")
            } footer: {
                Text("到 DeepL 官网申请 API Key（有免费版），填在这里。只有用 DeepL 翻译时才把原文发给 DeepL；Key 只存在这台 Mac 的钥匙串里，不跟设置一起同步。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                LanguagePackView()
            } header: {
                Text("离线语言包")
            } footer: {
                Text("系统翻译第一次翻译某个语言组合前，需要先下载对应的语言包，也可以在「系统设置 → 通用 → 语言与地区 → 翻译语言」里管理。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// 填 DeepL 的 API Key，保存后翻一句试试
struct DeepLKeyView: View {
    @State private var key = ""
    @State private var loaded = false
    @State private var test: TestState = .idle

    enum TestState: Equatable {
        case idle
        case testing
        case succeeded(String)
        case failed(String)
    }

    var body: some View {
        Group {
            SecureField("API Key", text: $key, prompt: Text("粘贴 DeepL 的 API Key"))
                .onSubmit(save)
                .disabled(!loaded)
            HStack(spacing: 8) {
                Button("保存并测试", action: runTest)
                    .disabled(test == .testing || key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                status
                Spacer()
                Link("申请 API Key", destination: DeepLClient.signUpURL)
            }
        }
        // 钥匙串在后台读：换了签名的新版本读的时候系统会弹框问，用户点之前设置窗口不跟着卡住
        .task {
            guard !loaded else { return }
            key = await runInBackground { DeepLKeyStore.read() ?? "" }
            loaded = true
        }
        .onDisappear(perform: save)
    }

    @ViewBuilder
    private var status: some View {
        switch test {
        case .idle:
            EmptyView()
        case .testing:
            ProgressView()
                .controlSize(.small)
        case .succeeded(let reply):
            Label("可以用了：Hello → \(reply)", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .lineLimit(1)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .lineLimit(3)
        }
    }

    private func save() {
        guard loaded else { return }
        DeepLKeyStore.save(key)
    }

    private func runTest() {
        save()
        test = .testing
        let key = self.key
        Task {
            do {
                let reply = try await DeepLClient.translate("Hello", to: "zh-Hans", key: key)
                test = .succeeded(String(reply.prefix(30)))
            } catch {
                test = .failed((error as? DeepLClient.Failure)?.message ?? error.localizedDescription)
            }
        }
    }
}

struct LanguagePackView: View {
    @EnvironmentObject private var request: TranslationDownloadRequest

    var body: some View {
        let pair = request.pair
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("原文", selection: $request.source) {
                    if pair.source.isEmpty {
                        Text("请选择原文语言").tag("")
                    } else if !LanguageOption.translationTargets.contains(where: { $0.id == pair.source }) {
                        Text(LanguageOption.name(for: pair.source)).tag(pair.source)
                    }
                    ForEach(LanguageOption.translationTargets) { option in
                        Text(option.name).tag(option.id)
                    }
                }
                Image(systemName: "arrow.right")
                    .foregroundStyle(.secondary)
                Picker("译文", selection: $request.target) {
                    ForEach(LanguageOption.translationTargets) { option in
                        Text(option.name).tag(option.id)
                    }
                }
            }
            HStack {
                Text(statusText)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("下载语言包", action: request.startDownload)
                    .disabled(!request.canDownload)
            }
            if let message = request.message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: pair) {
            guard !pair.source.isEmpty, request.activeDownload == nil else { return }
            let result = await status(for: pair)
            guard !Task.isCancelled else { return }
            request.receive(result, for: pair)
        }
        .background {
            if let download = request.activeDownload {
                // 语言对改变或面板关闭时移除任务，停止轮询，不打断系统已接受的后台下载。
                Color.clear
                    .translationTask(source: Locale.Language(identifier: pair.source),
                                     target: Locale.Language(identifier: pair.target)) { session in
                        await prepare(session, pair: pair, download: download)
                    }
                    .id(download)
            }
        }
    }

    private var statusText: String {
        if request.source.isEmpty { return String(localized: "请选择原文语言") }
        if request.activeDownload != nil {
            return String(localized: "正在下载语言包，下完就能翻译（可能要几分钟）")
        }
        switch request.status {
        case nil: return String(localized: "正在检查…")
        case .installed: return String(localized: "已安装")
        case .needsDownload: return String(localized: "未下载")
        case .unsupported: return String(localized: "不支持这个语言组合")
        case .failed(let error): return error
        }
    }

    private func status(for pair: TranslationDownloadRequest.Pair) async -> SystemTranslationStatus {
        guard pair.source != pair.target else { return .unsupported }
        return await SystemTranslation.status(text: "", source: pair.source, target: pair.target)
    }

    private func prepare(_ session: TranslationSession, pair: TranslationDownloadRequest.Pair, download: UUID) async {
        guard !Task.isCancelled, request.activeDownload == download else { return }
        do {
            try await session.prepareTranslation()
            // 系统可能只完成了下载确认。每 3 秒检查一次，最多 15 分钟。
            for attempt in 0...300 {
                if attempt > 0 { try await Task.sleep(for: .seconds(3)) }
                guard !Task.isCancelled, request.activeDownload == download else { return }
                let result = await status(for: pair)
                guard !Task.isCancelled, request.activeDownload == download else { return }
                request.receive(result, for: pair, download: download)
                if result != .needsDownload {
                    request.finish(download, message: result == .installed ? String(localized: "语言包已就绪") : nil)
                    return
                }
            }
            request.finish(download, message: String(localized: "还没下完，系统会在后台接着下，下完就能翻译"))
        } catch {
            guard !Task.isCancelled, request.activeDownload == download else { return }
            let result = await status(for: pair)
            guard !Task.isCancelled else { return }
            request.receive(result, for: pair, download: download)
            request.finish(download, message: result == .installed ? nil : String(localized: "下载没有完成：\(error.localizedDescription)"))
        }
    }
}

// MARK: - 同步

struct SyncSettingsView: View {
    @EnvironmentObject private var sync: CloudSync
    @EnvironmentObject private var store: SettingsStore
    @EnvironmentObject private var plugins: PluginStore
    @State private var backupMessage: String?

    var body: some View {
        Form {
            if sync.isAvailableInBuild {
                Section {
                    Toggle("通过 iCloud 同步设置", isOn: Binding(get: { sync.isEnabled }, set: { sync.setEnabled($0) }))
                    LabeledContent("状态") {
                        Text(sync.settingsWarning ?? sync.statusText)
                            .foregroundStyle(sync.settingsWarning == nil ? Color.secondary : Color.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let date = sync.lastSyncDate {
                        LabeledContent("上次同步") {
                            Text(date.formatted(date: .abbreviated, time: .standard))
                        }
                    }
                    if let device = sync.lastRemoteDevice {
                        LabeledContent("云端配置来自") {
                            Text(device)
                        }
                    }
                    Button("立即同步") {
                        sync.syncNow()
                    }
                    .disabled(!sync.isEnabled)
                } footer: {
                    Text("同步圆盘布局、已安装的功能、自己添加的插件、直达规则、唤起方式、翻译和剪贴板设置（剪贴板历史本身只留在本机）。数据存在你自己的 iCloud 账号里（iCloud 键值存储），Pop 没有任何服务器。多台 Mac 都改过时，以最后一次修改为准。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                HStack {
                    Button("导出设置…", action: exportSettings)
                    Button("导入设置…", action: importSettings)
                    Spacer()
                }
                if let backupMessage {
                    Text(backupMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("导出和导入")
            } footer: {
                Text("把设置和自己写的插件存成一个文件，在另一台 Mac 上导入。AI 的 API Key 只在本机钥匙串里，不会导出。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func exportSettings() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        let backup = SettingsBackup(settings: store.settings, plugins: plugins.manifests, appVersion: version)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = SettingsBackup.suggestedFileName()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try backup.encoded().write(to: url, options: .atomic)
            backupMessage = String(localized: "已导出到「\(url.lastPathComponent)」")
        } catch {
            backupMessage = String(localized: "导出失败：\(error.localizedDescription)")
        }
    }

    private func importSettings() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let backup: SettingsBackup
        do {
            backup = try SettingsBackup.decode(try Data(contentsOf: url))
        } catch let error as SettingsBackup.Failure where error.requiresUpdate {
            let warning = NSAlert()
            warning.alertStyle = .warning
            warning.messageText = String(localized: "请先更新 Pop，再导入备份")
            warning.informativeText = error.message
            warning.runModal()
            backupMessage = error.message
            return
        } catch {
            backupMessage = (error as? SettingsBackup.Failure)?.message ?? String(localized: "读不了这个文件：\(error.localizedDescription)")
            return
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "导入「\(url.lastPathComponent)」？")
        alert.informativeText = String(localized: "会替换现在的\(backup.summary)。同名的插件会被覆盖，其他插件保留。")
        alert.addButton(withTitle: String(localized: "导入"))
        alert.addButton(withTitle: String(localized: "取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        // 用户确认期间可能启动了新版 Pop。先确认本机设置可写，再替换任何插件。
        store.update { settings in
            settings = backup.settings
        }
        guard !store.isReadOnly else { return }
        var failed: [String] = []
        for manifest in backup.plugins {
            do {
                _ = try plugins.save(manifest)
            } catch {
                failed.append(manifest.name)
            }
        }
        backupMessage = failed.isEmpty ? String(localized: "已导入") : String(localized: "已导入，但这些插件没能保存：\(failed.joinedAsList())")
    }
}
