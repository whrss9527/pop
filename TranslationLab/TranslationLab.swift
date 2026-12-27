import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 手动验收包不创建 AppController，不启动全局监听、更新、剪贴板历史或设置。
@main
@MainActor
enum LabMain {
    static func main() {
        let id = Bundle.main.bundleIdentifier
        precondition(id == "io.github.whrss9527.pop.translation-lab" ||
                     id == "io.github.whrss9527.pop.translation-lab.review" ||
                     id == "io.github.whrss9527.pop.translation-lab.selection")
        let app = NSApplication.shared
        let delegate = LabDelegate()
        let checking = CommandLine.arguments.contains("--offline-check") || CommandLine.arguments.contains("--installed-check")
        app.setActivationPolicy(checking ? .prohibited : .regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class LabDelegate: NSObject, NSApplicationDelegate {
    private var window: LabWindow?
    private let state = LabState()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 Pop Translation Lab", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let menu = NSMenu()
        let item = NSMenuItem()
        item.submenu = appMenu
        menu.addItem(item)
        NSApp.mainMenu = menu
        guard let screen = NSScreen.screens.first else { NSApp.terminate(nil); return }
        let area = screen.visibleFrame
        let rect = NSRect(x: 0, y: 0, width: min(area.width - 30, 904), height: min(area.height - 64, 660))
        let window = LabWindow(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                               backing: .buffered, defer: false, screen: screen)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.title = "Pop Translation Lab  ·  0.75.0  ·  选区同步复验"
        window.contentView = NSHostingView(rootView: LabView(state: state))
        window.setFrameOrigin(NSPoint(x: area.midX - window.frame.width / 2, y: area.midY - window.frame.height / 2))
        window.handleKey = { [weak state] event in
            if event.keyCode == 53 { state?.close(); return true }
            return state?.model?.handleLookupKey(code: event.keyCode, modifiers: event.modifierFlags,
                                                 isRepeat: event.isARepeat) ?? false
        }
        self.window = window
        // 只渲染自己的测试视图。自检不显示窗口、不读屏、不输入事件。
        if CommandLine.arguments.contains("--offline-check") {
            Task { await verify(window) }
            return
        }
        if CommandLine.arguments.contains("--installed-check") {
            Task { await verifyInstalled(window) }
            return
        }
        if Bundle.main.infoDictionary?["NSServices"] != nil { NSApp.servicesProvider = self }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // 只读用户显式传给服务的临时文本，不读通用剪贴板或其他窗口的当前焦点。
    @objc func receiveSelection(_ board: NSPasteboard, userData: String?,
                                error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard board.name != .general, let text = board.string(forType: .string) else {
            error.pointee = "请传入纯文本。"
            return
        }
        state.choose(text, lookup: LookupSelection(text) != nil)
        guard !CommandLine.arguments.contains("--offline-check") else { return }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 离屏运行真实卡片的任务，只允许测试已有语言包。缺包、未知语种和超时都单列。
    private func verifyInstalled(_ window: NSWindow) async {
        defer { NSApp.terminate(nil) }
        guard #available(macOS 26, *), let host = window.contentView else {
            print("INSTALLED_SKIP unavailable")
            return
        }
        state.live = true
        var passed = 0
        let cases = [("Hello, world!", "Hello, world!"), ("今天天气很好。", "今天天气很好。")]
            + LabState.wrapperSamples.map { ($0.source, $0.expected) }
        for (index, sample) in cases.enumerated() {
            state.choose(sample.0)
            state.open(dictionary: false)
            await state.waitForCard()
            guard let model = state.model, model.input == sample.1 else {
                print("INSTALLED_FAIL input", index)
                continue
            }
            let source = index == 1 ? "zh-Hans" : "en"
            let target = index == 1 ? "en" : "zh-Hans"
            guard model.targetCode == target else {
                print("INSTALLED_SKIP target", index)
                continue
            }
            if model.sourceCode != source {
                print("INSTALLED_SOURCE_OVERRIDE", index, model.sourceCode ?? "auto")
                model.switchSource(to: source)
            }
            // 由 TranslationCardView 自身启动 model 和翻译任务，避免绕过手动验收的路径。
            let deadline = ContinuousClock.now + .seconds(10)
            while ContinuousClock.now < deadline {
                host.layoutSubtreeIfNeeded()
                if model.phase != .checking && model.phase != .translating { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let result = model.translatedText, !result.isEmpty, result != sample.1 else {
                print("INSTALLED_NOT_VERIFIED", index, model.phase)
                continue
            }
            print("INSTALLED_OK", index, model.input, result)
            passed += 1
            if index == 3 { render(host, index: 20, step: 0) }
        }
        print("INSTALLED_TOTAL", passed, cases.count)
        if await LabSelectionChecks.verifyInstalled(host: host, state: state) {
            render(host, index: 21, step: 0)
        }
    }

    private func verify(_ window: NSWindow) async {
        guard let host = window.contentView else { fatalError("missing view") }
        precondition(responds(to: NSSelectorFromString("receiveSelection:userData:error:")))
        let board = NSPasteboard.withUniqueName()
        var error: NSString?
        board.setString("“getUserName,”", forType: .string)
        receiveSelection(board, userData: nil, error: &error)
        board.releaseGlobally()
        await state.waitForCard()
        precondition(error == nil && state.model?.input == "“get User Name,”" && state.model?.showsDictionary == true)
        precondition(state.toolbarItems().map(\.id) == [BuiltinPluginID.translate, BuiltinPluginID.dictionary])
        state.choose(String(repeating: "Example. ", count: 12))
        precondition(state.toolbarItems().map(\.id) == [BuiltinPluginID.translate])
        await LabSelectionChecks.verify(host: host, state: state)
        await LabDropChecks.verify(host: host, state: state)
        if CommandLine.arguments.contains("--drop-preview") {
            try? await Task.sleep(for: .milliseconds(180))
            render(host, index: 11, step: 0)
        }
        for sample in LabState.wrapperSamples {
            state.choose(sample.source)
            state.open(dictionary: false)
            await state.waitForCard()
            guard let model = state.model, !state.live else { fatalError("missing wrapper sample") }
            model.start()
            await model.waitUntilFinished()
            precondition(model.text == sample.source && model.input == sample.expected)
            model.useExpansion(false)
            precondition(model.input == sample.source)
            model.useExpansion(true)
            precondition(model.input == sample.expected)
            if sample.label == "ﬁ 连字" {
                await model.waitUntilFinished()
                try? await Task.sleep(for: .milliseconds(150))
                render(host, index: 12, step: 0)
            }
            print("WRAPPER_OK", sample.label)
        }
        let downloads = TranslationDownloadRequest()
        downloads.request(source: "en", target: "zh-Hans")
        precondition(downloads.pendingAutoStart)
        downloads.leavePage()
        downloads.receive(.needsDownload, for: downloads.pair)
        precondition(!downloads.pendingAutoStart && downloads.activeDownload == nil && downloads.canDownload)
        downloads.request(source: "en", target: "zh-Hans")
        downloads.receive(.needsDownload, for: downloads.pair)
        precondition(downloads.activeDownload != nil)
        downloads.leavePage()
        print("PACK_SIMULATION_OK")
        let samples = ["camelCase", "snake_case", "getUserName", "U.S.", "use", "case", "well-\nknown",
                       "setGitHubURL", "“Apple,”", "Bonjour le monde !", LabState.samples.last!]
        for (i, text) in samples.enumerated() {
            let dictionary = i < 9
            state.choose(text)
            state.open(dictionary: dictionary)
            await state.waitForCard()
            guard let model = state.model, !state.live else { fatalError("missing card") }
            model.start()
            await model.waitUntilFinished()
            if dictionary { precondition(model.lookup != nil) }
            if i == 1 { model.selectPart(1) }
            if i == 10 {
                guard case .failed = model.phase else { fatalError("missing simulated failure") }
                model.retry(.ai)
                await model.waitUntilFinished()
                precondition(model.translatedText == "请重试这次翻译。")
            }
            if i == 0 || i == 1 {
                precondition(model.input == (i == 0 ? "camel Case" : "snake case"))
            }
            for step in 0..<(i < 2 ? 2 : 1) {
                if step == 1 {
                    model.showDictionary(false)
                    await model.waitUntilFinished()
                    precondition(model.translatedText == (i == 0 ? "驼峰命名" : "下划线命名"))
                }
                try? await Task.sleep(for: .milliseconds(145))
                render(host, index: i, step: step)
            }
        }
        state.choose("ABC1234567890123456789")
        precondition(state.selected.isEmpty && state.model == nil)
        print("OFFLINE_CHECK_OK")
        NSApp.terminate(nil)
    }

    private func render(_ host: NSView, index: Int, step: Int) {
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { fatalError("missing bitmap") }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { fatalError("missing PNG") }
        print("render", index, step, data.base64EncodedString())
    }

    func applicationDidResignActive(_ notification: Notification) {
        state.hideToolbar()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

private final class LabWindow: NSWindow {
    var handleKey: ((NSEvent) -> Bool)?
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, (firstResponder as? NSTextView)?.hasMarkedText() != true,
           handleKey?(event) == true { return }
        super.sendEvent(event)
    }
}

@MainActor
final class LabState: ObservableObject {
    static let paragraph = "A longer example helps check the original and the translation side by side. Select this paragraph, then expand the source text to read the entire passage without closing the translation card."
    static let wrapperSamples: [(label: String, source: String, expected: String)] = [
        ("普通引号", "“getUserName,”", "“get User Name,”"),
        ("ﬁ 连字", "“ﬁleName,”", "“file Name,”"),
        ("软连字符", "“get\u{00AD}UserName,”", "“get User Name,”"),
        ("跨行断词", "（ﬁle-\nnameParser）", "（filename Parser）")
    ]
    static let samples = [
        "camelCase", "snake_case", "getUserName", "parse_HTTPResponse", "HTTP2Server", "setGitHubURL",
        "“Apple,”", "U.S.", "US", "us", "Teacher’s", "well-\nknown", "use", "case", "take off", "Hello, world!",
        "今天天气很好。", "Bonjour le monde !", "Guten Tag!", "こんにちは。",
    ] + wrapperSamples.map(\.source) + [
        paragraph,
        "Please retry this translation."
    ]
    @Published var live = false { didSet { close() } }
    @Published private(set) var selected = samples[0]
    @Published private(set) var model: TranslationModel?
    @Published var note = "在左侧划选或点选样例。"
    private var request: Task<Void, Never>?
    private var dropProgress: Progress?
    private var dropTimeout: Task<Void, Never>?
    @Published private(set) var dropID: UUID?
    @Published private(set) var receivedDrop = false
    weak var reader: SampleReader?
    private let toolbar = SelectionToolbarController()

    func selectParagraphForDrag() {
        guard let reader else { return }
        let range = (reader.string as NSString).range(of: Self.paragraph)
        guard range.location != NSNotFound else { return }
        hideToolbar()
        cancelDrop()
        reader.prepareDrag(range)
        note = "长段落已选中。按住高亮文字稍等，再拖到右栏。"
    }

    func hideToolbar() { toolbar.hide() }

    // 先确认输入，再决定能否显示工具条。窗口不可见或选区坐标不可用也不能沿用旧词。
    func selectSample(_ text: String, anchor: CGRect?) {
        if text.allSatisfy(\.isWhitespace) {
            close()
            selected = ""
            note = "只选中了空白或换行，请重新选中文字。"
            return
        }
        choose(text, lookup: LookupSelection(text) != nil)
        guard !selected.isEmpty, let anchor else { return }
        let items = toolbarItems()
        guard !items.isEmpty else { return }
        toolbar.onRun = { [weak self] id in self?.open(dictionary: id == BuiltinPluginID.dictionary) }
        toolbar.onMore = { [weak self] in self?.note = "验收包只提供翻译和词典，未启用其他功能。" }
        toolbar.show(items: items, selection: anchor, pointer: CGPoint(x: anchor.midX, y: anchor.midY))
    }

    func toolbarItems() -> [PluginInfo] {
        let catalog = [TranslatePlugin().info, DictionaryPlugin().info]
        let ids = catalog.map(\.id)
        return SelectionToolbarLogic.items(layout: RingLayout(slots: ids), catalog: catalog,
                                           installed: Set(ids), content: ContentClassifier.classify(.text(selected)))
    }

    static var demo: TranslationServices {
        var failedOnce = false
        return TranslationServices(unavailableReason: { _ in nil }, translate: { engine, text, _ in
            if text == samples.last, engine == .ai, !failedOnce {
                failedOnce = true
                throw DeepLClient.Failure("模拟连接中断，请点击重试。")
            }
            let replies = ["camel Case": "驼峰命名", "snake case": "下划线命名", "get User Name": "获取用户名",
                           "parse HTTP Response": "解析 HTTP 响应", "HTTP2 Server": "HTTP2 服务器",
                           "set GitHub URL": "设置 GitHub 地址", "“get User Name,”": "“获取用户名，”", "Hello, world!": "你好，世界！",
                           "“file Name,”": "“文件名，”", "（filename Parser）": "（文件名解析器）",
                           "今天天气很好。": "The weather is lovely today.", "Please retry this translation.": "请重试这次翻译。"]
            let output = replies[text] ?? "示例输入 · " + text
            return AsyncThrowingStream { continuation in
                continuation.yield(output)
                continuation.finish()
            }
        }, checkSystem: { _,_,_ in .needsDownload })
    }

    func close() {
        cancelDrop()
        receivedDrop = false
        hideToolbar()
        request?.cancel()
        request = nil
        model?.stop()
        model = nil
        note = live ? "仅用 macOS 系统翻译。不会下载语言包。" : "本机词典，翻译为合成回包。"
    }

    private static func validated(_ text: String) -> String? {
        guard text.utf8.count <= 8192 else { return nil }
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, !term.hasPrefix("/"), !term.hasPrefix("~/"),
              !ContentClassifier.looksLikeToken(term) else { return nil }
        return term
    }

    func choose(_ text: String, lookup: Bool = false) {
        close()
        guard let term = Self.validated(text) else {
            selected = ""
            note = "请只用简短的合成文字，不要输入令牌或文件路径。"
            return
        }
        reader?.clearHighlight(unlessMatching: term)
        selected = term
        if lookup { open(dictionary: true) }
    }

    // 在松手时给请求编号。旧版 dropDestination 在解码完成后才回调，可能覆盖更新的选区。
    func receiveDrop(_ providers: [NSItemProvider]) -> Bool {
        cancelDrop()
        hideToolbar()
        guard providers.count == 1, let provider = providers.first,
              !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
              provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) else {
            note = "未接收。请一次拖入一段纯文本。"
            return false
        }
        let id = UUID()
        dropID = id
        note = "正在接收文字…"
        dropProgress = provider.loadTransferable(type: String.self) { [weak self] result in
            Task { @MainActor in self?.finishDrop(try? result.get(), id: id) }
        }
        dropTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            self?.expireDrop(id)
        }
        return true
    }

    private func cancelDrop() {
        guard dropID != nil else { return }
        dropID = nil
        dropTimeout?.cancel()
        dropTimeout = nil
        dropProgress?.cancel()
        dropProgress = nil
    }

    private func expireDrop(_ id: UUID) {
        guard id == dropID else { return }
        cancelDrop()
        note = "接收超时，已保留原内容。请重新拖入纯文本。"
    }

    private func finishDrop(_ text: String?, id: UUID) {
        guard id == dropID else { return }
        dropProgress = nil
        cancelDrop()
        guard let text else {
            note = "无法读取纯文本，已保留原内容。请重新拖入。"
            return
        }
        guard let term = Self.validated(text) else {
            note = text.utf8.count > 8192 ? "超过 8 KB，已保留原内容。请分段拖入。" : "未接收，已保留原内容。请使用非空的合成文字。"
            return
        }
        close()
        reader?.clearHighlight(unlessMatching: term)
        selected = term
        receivedDrop = true
        note = "已接收 \(term.count) 个字符。点击「翻译」继续。"
    }

    func waitForCard() async { await request?.value }

    func open(dictionary: Bool) {
        guard !selected.isEmpty else { return }
        close()
        let text = selected
        let live = self.live
        request = Task { [weak self] in
            let content = ContentClassifier.classify(.text(text))
            let plugin: any PopPlugin = dictionary ? DictionaryPlugin() : TranslatePlugin()
            let context = PluginContext(settings: AppSettings(), openSettings: {})
            let outcome = await plugin.run(content, context: context)
            guard !Task.isCancelled, let self else { return }
            switch outcome {
            case .translate(let raw, let language), .lookup(let raw, let language):
                let target = language?.hasPrefix("zh") == true ? "en" : "zh-Hans"
                var services = live ? TranslationServices.systemOnly : Self.demo
                if live {
                    services.unavailableReason = { $0 == .system ? nil : "验收包不连接第三方服务。" }
                }
                self.model = TranslationModel(text: raw, sourceLanguage: language, targetLanguage: target,
                                              engine: live ? .system : .ai, services: services,
                                              dictionaryFirst: dictionary)
                if self.dropID == nil {
                    self.note = live ? "真实系统翻译 · AI 和 DeepL 不可用" : "本机词典 · AI 和 DeepL 均为合成回包"
                }
            default:
                self.note = "这段选区不适合查词，请点「翻译」。"
            }
        }
    }

    func action(_ action: CardAction) {
        switch action {
        case .copy: note = "已收到复制操作，未写入系统剪贴板。"
        case .open: note = "已收到打开操作，未唤起外部应用。"
        case .addToVocabulary: note = "已收到收藏操作，未写入生词本。"
        case .pinText: note = "已收到贴图操作，未创建额外窗口。"
        default: note = "验收包已拦截此操作。"
        }
    }
}

private struct LabView: View {
    @ObservedObject var state: LabState
    @State private var targeted = false
    @State private var showingPackCheck = false
    @StateObject private var downloads = TranslationDownloadRequest()

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("划词翻译").font(.title.bold())
                    Spacer()
                    Button("语言包模拟") {
                        state.hideToolbar()
                        showingPackCheck = true
                    }
                    .sheet(isPresented: $showingPackCheck) {
                        LabPackCheck(request: downloads)
                    }
                }
                Picker("翻译服务", selection: $state.live) {
                    Text("离线模拟").tag(false)
                    if #available(macOS 26, *) {
                        Text("真实系统翻译").tag(true)
                    }
                }
                .labelsHidden().pickerStyle(.segmented)
                Text("只用合成文字。划选后查词，或从其他应用拖入纯文本。")
                    .font(.callout).foregroundStyle(.secondary)
                SampleText(state: state, onSelect: state.selectSample, onDismiss: state.hideToolbar,
                           onTranslate: { state.choose($0); state.open(dictionary: false) })
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                FlowLayout(spacing: 6) {
                    ForEach(LabState.wrapperSamples, id: \.label) { sample in
                        Button(sample.label) {
                            state.choose(sample.source)
                            state.open(dictionary: false)
                        }
                        .help("拆词后应显示 " + sample.expected)
                    }
                }
                FlowLayout {
                    ForEach(LabState.samples.prefix(5), id: \.self) { sample in
                        Button(sample) { state.choose(sample, lookup: true) }
                    }
                    Button("选中长段落") { state.selectParagraphForDrag() }
                        .help("仅在左栏选中文字，保留当前结果，方便拖放对照。")
                }
                HStack {
                    Text(state.selected).lineLimit(2).font(.body.monospaced())
                    Spacer()
                    Button("词典") { state.open(dictionary: true) }
                        .disabled(LookupSelection(state.selected) == nil)
                    Button("翻译") { state.open(dictionary: false) }.buttonStyle(.borderedProminent)
                }
                .disabled(state.selected.isEmpty || state.dropID != nil)
                .padding(12).frame(minHeight: 62)
                .background(.background, in: RoundedRectangle(cornerRadius: 10))
                Text(state.note).foregroundStyle(.secondary).font(.callout).lineLimit(2).frame(minHeight: 34)
            }
            .padding(20).frame(minWidth: 320, idealWidth: 400, maxWidth: 430)
            Divider()
            ScrollView {
                if let model = state.model {
                    TranslationCardView(model: model, canReplace: false, onAction: state.action, onDownload: {
                        state.note = "此验收包不安装语言包，请使用已安装的语言组合。"
                    }, onClose: state.close, systemTranslation: LabSystemTranslation.run)
                    .id(ObjectIdentifier(model))
                    .padding(.top, 16)
                } else if state.receivedDrop {
                    VStack(alignment: .leading, spacing: 14) {
                        Label("已接收 · \(state.selected.count) 个字符", systemImage: "checkmark.circle.fill")
                            .font(.headline).foregroundStyle(.tint)
                        Text(String(state.selected.prefix(320))).lineLimit(6)
                            .font(.body).lineSpacing(3).textSelection(.enabled)
                        Button(state.live ? "用系统翻译" : "翻译") { state.open(dictionary: false) }
                            .buttonStyle(.borderedProminent)
                            .disabled(state.dropID != nil)
                    }
                    .padding(20).frame(width: 380, alignment: .leading)
                    .background(.background, in: RoundedRectangle(cornerRadius: 16))
                    .padding(.top, 34)
                } else {
                    VStack(spacing: 15) {
                        Image(systemName: "character.book.closed").font(.system(size: 34)).foregroundStyle(.tint)
                        Text("把合成文字拖到这里").font(.title3.weight(.medium))
                        Text("或在左侧选中一段文字，再点翻译。")
                        Text("⌘D  词典与翻译     ⌘I  拆词     ⌘E  例句").font(.callout)
                    }
                    .foregroundStyle(.secondary).padding(.top, 150)
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            .background(targeted ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.06))
            .overlay(alignment: .top) {
                if targeted || state.dropID != nil {
                    Text(targeted ? "松开以接收文字" : "正在接收文字…")
                        .font(.callout.weight(.medium)).padding(.vertical, 6).padding(.horizontal, 12)
                        .background(.regularMaterial, in: Capsule()).padding(.top, 6)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.plainText], isTargeted: $targeted, perform: state.receiveDrop)
        }
        .frame(minHeight: 460)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// 请求对象跨弹窗复用。仅驱动正式状态机，不创建下载任务，也不进入设置页。
private struct LabPackCheck: View {
    @ObservedObject var request: TranslationDownloadRequest
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("语言包模拟").font(.title2.bold())
            Text("英语 → 简体中文 · 仅模拟状态，不下载语言包。")
                .foregroundStyle(.secondary)
            Group {
                if request.activeDownload != nil {
                    Label("已产生下载意图（模拟）", systemImage: "arrow.down.circle")
                } else if request.pendingAutoStart {
                    Label("检查中 · 等待模拟结果", systemImage: "hourglass")
                } else if request.canDownload {
                    Label("缺少语言包 · 未自动启动", systemImage: "checkmark.circle")
                } else {
                    Label("无待执行请求", systemImage: "pause.circle")
                }
            }
            .font(.headline).foregroundStyle(.tint)
            Text("点击「发起请求」，在检查中离开。重新打开后直接点「模拟缺包」，应显示未自动启动。再发起请求并模拟缺包，检查新请求是否生效。")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("发起请求") { request.request(source: "en", target: "zh-Hans") }
                    .disabled(request.pendingAutoStart || request.activeDownload != nil)
                Button("模拟缺包") { request.receive(.needsDownload, for: request.pair) }
                    .disabled(request.activeDownload != nil)
                Spacer()
                Button("离开页面") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24).frame(width: 416)
        .onDisappear { request.leavePage() }
    }
}

private struct SampleText: NSViewRepresentable {
    let state: LabState
    let onSelect: (String, CGRect?) -> Void
    let onDismiss: () -> Void
    let onTranslate: (String) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        let view = SampleReader(frame: NSRect(x: 0, y: 0, width: 340, height: 600))
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.containerSize = view.maxSize
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width: 12, height: 12)
        view.font = .systemFont(ofSize: 15)
        view.string = LabState.samples.joined(separator: "\n\n")
        view.onSelect = onSelect
        view.onDismiss = onDismiss
        view.onTranslate = onTranslate
        view.delegate = context.coordinator
        state.reader = view
        scroll.documentView = view
        view.sizeToFit()
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        func textViewDidChangeSelection(_ notification: Notification) {
            (notification.object as? SampleReader)?.selectionDidSettle()
        }
    }
}

final class SampleReader: NSTextView {
    var onSelect: (String, CGRect?) -> Void = { _, _ in }
    var onDismiss: () -> Void = {}
    var onTranslate: (String) -> Void = { _ in }

    private var sample: String? {
        guard let range = Range(selectedRange(), in: string), !range.isEmpty else { return nil }
        return String(string[range])
    }

    // 程序高亮长段落只是准备拖放，不应关掉原来的卡或把它当作新输入。
    private var adjustingHighlight = false
    private var trackingSelection = false
    private var startedDrag = false
    private var lastSelection: NSRange?

    func prepareDrag(_ range: NSRange) {
        adjustingHighlight = true
        defer { adjustingHighlight = false }
        lastSelection = range
        window?.makeFirstResponder(self)
        setSelectedRange(range)
        scrollRangeToVisible(range)
    }

    func clearHighlight(unlessMatching text: String) {
        guard let sample, sample.trimmingCharacters(in: .whitespacesAndNewlines) != text else { return }
        adjustingHighlight = true
        defer { adjustingHighlight = false }
        lastSelection = nil
        setSelectedRange(NSRange(location: selectedRange().location, length: 0))
    }

    // AppKit 的最终选区通知也可能在 mouseDown 返回后送达。同步只读取当前范围，
    // 不读取瞬时指针位置，也不在跟踪过程中创建卡片、改变文本布局。
    func selectionDidSettle() {
        guard !adjustingHighlight, !trackingSelection else { return }
        guard let sample else {
            lastSelection = nil
            onDismiss()
            return
        }
        // 重复的最终通知不能把刚打开的翻译切回词典。
        let range = selectedRange()
        guard lastSelection != range else { return }
        lastSelection = range
        onSelect(sample, selectionAnchor())
    }

    func finishSelection(startedDrag: Bool) {
        // 拖动已有高亮时不改变输入，后到的同范围通知也不应当作重新划选。
        lastSelection = startedDrag ? selectedRange() : nil
        if !startedDrag { selectionDidSettle() }
    }

    private func selectionAnchor() -> CGRect? {
        guard let window, window.isVisible, window.isKeyWindow,
              let screen = NSScreen.screens.first else { return nil }
        let visible = window.convertToScreen(convert(visibleRect, to: nil))
        let rect = firstRect(forCharacterRange: selectedRange(), actualRange: nil)
            .intersection(visible).intersection(screen.visibleFrame)
        return rect.isEmpty ? nil : rect
    }

    override func dragSelection(with event: NSEvent, offset: NSSize, slideBack: Bool) -> Bool {
        let started = super.dragSelection(with: event, offset: offset, slideBack: slideBack)
        startedDrag = startedDrag || started
        return started
    }

    override func mouseDown(with event: NSEvent) {
        onDismiss()
        startedDrag = false
        trackingSelection = true
        super.mouseDown(with: event)
        trackingSelection = false
        // 同一范围再次双击未必发通知，仍需支持关卡后重新选中。
        finishSelection(startedDrag: startedDrag)
    }

    override func scrollWheel(with event: NSEvent) {
        onDismiss()
        super.scrollWheel(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        if let sample { onTranslate(sample) }
    }
}
