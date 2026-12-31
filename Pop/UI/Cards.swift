import SwiftUI
import UniformTypeIdentifiers
import Translation

/// 卡片的通用外框：标题栏 + 关闭按钮 + 内容。
struct CardContainer<BodyContent: View>: View {
    let title: String
    var subtitle: String? = nil
    var header: AnyView? = nil
    var width: CGFloat = 380
    var readingSurface = false
    let onClose: () -> Void
    @ViewBuilder let content: BodyContent

    /// 给玻璃的阴影和弹出时的缩放留的边距
    static var shadowPadding: CGFloat { 18 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if let header { header } else { Text(title).font(.headline) }
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("关闭"))
                .help("关闭（Esc）")
            }
            content
        }
        .padding(16)
        .frame(width: width, alignment: .leading)
        .modifier(CardSurface(reading: readingSurface))
        .padding(Self.shadowPadding)
    }

    /// 词典与翻译正文需要稳定的对比度，避免桌面颜色改变小字号文字与按钮的明暗。
    private struct CardSurface: ViewModifier {
        let reading: Bool

        func body(content: Content) -> some View {
            let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
            if reading {
                content.background {
                    shape.fill(Color(nsColor: .windowBackgroundColor))
                        .overlay(shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75))
                        .shadow(color: .black.opacity(0.19), radius: 10, y: 4)
                }
            } else {
                content.glassSurface(shape)
            }
        }
    }
}

/// 长文本放进固定高度的滚动区域，短文本按内容自适应高度。
struct AdaptiveText: View {
    let text: String
    var monospaced = false
    /// 几段排在一起时（翻译对比），长文本的滚动区域矮一些
    var compact = false
    /// 用浅一些的颜色（还没出完的译文）
    var secondary = false

    /// 最多显示这么多字：几 MB 的文字（格式化好的大 JSON、XML）放进一个 Text 里，排版要好几秒，Pop 跟着卡住。
    /// 卡片上的复制、替换原文用的还是全部
    static let displayLimit = 20_000

    /// 显示的文字：太长时只留前面的，后面说一句
    static func displayed(_ text: String) -> String {
        // UTF-8 的字节数是现成的，先用它粗看一下，短的不用数字数；长的只往后数到上限，不把几 MB 的字从头数到尾
        guard text.utf8.count > displayLimit,
              let end = text.index(text.startIndex, offsetBy: displayLimit, limitedBy: text.endIndex),
              end < text.endIndex else { return text }
        return String(text[..<end]) + "\n…\n" + String(localized: "（太长了，这里只显示前面一部分；复制、替换原文用的是全部）")
    }

    var body: some View {
        if Self.isLong(text, compact: compact) {
            // 长的交给 NSTextView，只排看得见的那一段：SwiftUI 的 Text 会把几万字一次排完，卡片要好几秒才出来
            LongTextView(text: Self.displayed(text), monospaced: monospaced, secondary: secondary)
                .frame(height: compact ? 120 : 280)
        } else {
            Text(text)
                .font(monospaced ? .system(size: 12, design: .monospaced) : .body)
                .foregroundStyle(secondary ? .secondary : .primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    static func isLong(_ text: String, compact: Bool = false) -> Bool {
        let (characters, lines) = compact ? (240, 6) : (600, 14)
        // 字节数是现成的：一个字最多 4 个字节，字节多到这个份上一定算长，几 MB 的文字不用一个个数
        if text.utf8.count > characters * 4 { return true }
        return text.count > characters || text.utf8.lazy.filter { $0 == 10 }.count > lines
    }
}

/// 长文字的滚动区域：NSTextView 只排看得见的那一段，能选中、复制，文字颜色跟着深浅色变
struct LongTextView: NSViewRepresentable {
    let text: String
    var monospaced = false
    var secondary = false

    /// 上次放进去的文字和样式：没变就不重放（每次重画卡片都会调 updateNSView）
    final class Coordinator {
        var text = ""
        var style: [Bool] = []
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        if let textView = scrollView.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.isRichText = false
            textView.drawsBackground = false
            textView.textContainerInset = .zero
            textView.textContainer?.lineFragmentPadding = 0
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView, let storage = textView.textStorage else { return }
        let coordinator = context.coordinator
        let style = [monospaced, secondary]
        guard coordinator.text != text || coordinator.style != style else { return }
        let font = monospaced ? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular) : NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: secondary ? NSColor.secondaryLabelColor : NSColor.labelColor]
        if coordinator.style == style, !coordinator.text.isEmpty, text.utf8.starts(with: coordinator.text.utf8) {
            // 一段段出来的（翻译、AI 的回答）：只接上新的部分，看到哪儿还停在哪儿
            let added = String(decoding: text.utf8.dropFirst(coordinator.text.utf8.count), as: UTF8.self)
            storage.append(NSAttributedString(string: added, attributes: attributes))
        } else {
            storage.setAttributedString(NSAttributedString(string: text, attributes: attributes))
            textView.scroll(.zero)
        }
        coordinator.text = text
        coordinator.style = style
    }
}

struct ResultCardView: View {
    let card: ResultCard
    var onAction: (CardAction) -> Void
    var onMore: (() -> Void)?
    var onClose: () -> Void
    /// 上次选的分段（比如 JSON 转代码时选的语言），下次默认还是它
    @AppStorage("pop.lastCardTab") private var lastTab = ""

    private var currentTab: ResultCard.Tab? {
        card.tabs.first { $0.title == lastTab } ?? card.tabs.first
    }

    var body: some View {
        // 文本对比、代码每一行比较长，卡片放宽一些
        CardContainer(title: card.title, width: card.diff == nil && card.tabs.isEmpty ? 380 : 520, onClose: onClose) {
            if let hex = card.swatchHex, let color = ColorValue.parse(hex) {
                ColorSwatch(color: color)
            }
            if !card.palette.isEmpty {
                PaletteStrip(hexes: card.palette) { onAction(.copy($0)) }
            }
            if let data = card.image, let preview = card.imagePreview.flatMap({ NSImage(data: $0) }) {
                // 长图：缩到卡片宽度，在卡片里上下滚动着看；拖出去的是完整的图
                ScrollView {
                    Image(nsImage: preview)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                }
                .frame(height: 260)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .onDrag {
                    NSItemProvider(item: data as NSData, typeIdentifier: UTType.png.identifier)
                }
            } else if let data = card.image, let image = NSImage(data: data) {
                // 按住拖动可以把图片拖到聊天、邮件、文稿里
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 220)
                    .onDrag {
                        NSItemProvider(item: data as NSData, typeIdentifier: UTType.png.identifier)
                    }
            }
            if !card.body.isEmpty {
                AdaptiveText(text: card.body, monospaced: card.monospaced)
            }
            if let diff = card.diff {
                TextDiffView(result: diff)
            }
            if let markdown = card.markdown, let rich = MarkdownRichText.renderForDisplay(markdown) {
                RichTextPreview(text: rich, width: 348)
            }
            if let tab = currentTab {
                Picker("结果格式", selection: Binding(get: { tab.title }, set: { lastTab = $0 })) {
                    ForEach(card.tabs) { Text($0.title).tag($0.title) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                AdaptiveText(text: tab.text, monospaced: true)
            }
            if !card.rows.isEmpty {
                ResultRowsView(rows: card.rows, replaceable: card.rowsReplaceable, lineLimit: card.rowLineLimit,
                               onAction: onAction)
            }
            if let detail = card.detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            FlowLayout(spacing: 8) {
                if let copyText = card.copyText {
                    Button("复制") { onAction(.copy(copyText)) }
                        .keyboardShortcut("c", modifiers: .command)
                } else if let tab = currentTab {
                    Button("复制 \(tab.title)") { onAction(.copy(tab.text)) }
                        .keyboardShortcut("c", modifiers: .command)
                }
                if let replaceText = card.replaceText {
                    // ⌘↩ 的按钮在 macOS 26 上不会自己变成蓝色的默认按钮，写明
                    Button("替换原文") { onAction(.replace(replaceText)) }
                        .keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(.borderedProminent)
                        .help("把结果粘贴回原来的 App，替换选中的文字（⌘↩）")
                }
                ForEach(card.buttons) { button in
                    Button(button.title) { onAction(button.action) }
                }
                if let onMore {
                    Button("更多功能", action: onMore)
                }
            }
            .controlSize(.small)
        }
    }
}

/// 多行结果（编码转换、进制转换、哈希……），每行可以单独复制或替换原文。
struct ResultRowsView: View {
    let rows: [ResultCard.Row]
    let replaceable: Bool
    var lineLimit = 4
    let onAction: (CardAction) -> Void

    /// 标签那一列按最长的标签算（英文的「Chinese characters」比中文的「汉字」长得多），76～150 点
    private var labelWidth: CGFloat {
        let font = NSFont.preferredFont(forTextStyle: .caption1)
        let widest = rows.map { ($0.label as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return min(max(76, ceil(widest) + 2), 150)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(row.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: labelWidth, alignment: .leading)
                    Text(row.value)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(lineLimit)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        onAction(.copy(row.value))
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(Text("复制 \(row.label)"))
                    .help("复制")
                    if replaceable {
                        Button {
                            onAction(.replace(row.value))
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(Text("用\(row.label)替换原文"))
                        .help("粘贴回原来的 App（替换选中的文字）")
                    }
                }
            }
        }
    }
}

/// 排好版的富文本（只读，可以选中复制），太长时在固定高度里滚动
struct RichTextPreview: View {
    let text: NSAttributedString
    let width: CGFloat

    private var height: CGFloat {
        let bounds = text.boundingRect(with: CGSize(width: width - 10, height: .greatestFiniteMagnitude),
                                       options: [.usesLineFragmentOrigin, .usesFontLeading])
        return min(max(ceil(bounds.height) + 12, 40), 320)
    }

    var body: some View {
        RichTextView(text: text)
            .frame(width: width, height: height)
    }
}

private struct RichTextView: NSViewRepresentable {
    let text: NSAttributedString

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        if let textView = scroll.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.drawsBackground = false
            textView.textContainerInset = NSSize(width: 0, height: 4)
            textView.textStorage?.setAttributedString(text)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? NSTextView, textView.attributedString() != text else { return }
        textView.textStorage?.setAttributedString(text)
    }
}

/// 一排色块，下面写着色值，点一下复制
struct PaletteStrip: View {
    let hexes: [String]
    let onCopy: (String) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(hexes.enumerated()), id: \.offset) { _, hex in
                if let color = ColorValue.parse(hex) {
                    Button {
                        onCopy(hex)
                    } label: {
                        VStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(color.swiftUIColor)
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                                .frame(height: 44)
                            Text(hex)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("复制 \(hex)"))
                    .help("复制 \(hex)")
                }
            }
        }
    }
}

struct ColorSwatch: View {
    let color: ColorValue

    var body: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(color.swiftUIColor)
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
            .frame(height: 40)
    }
}

extension ColorValue {
    var swiftUIColor: Color {
        Color(.sRGB, red: red / 255, green: green / 255, blue: blue / 255, opacity: alpha)
    }
}

// MARK: - 翻译

@MainActor
final class TranslationModel: ObservableObject {
    enum Phase: Equatable {
        case checking
        case needsDownload
        case translating
        /// 联网的引擎一边收一边显示
        case partial(String)
        case done(String)
        /// 引擎还没设置好（没填 DeepL 的 Key、AI 用不了），说明怎么设置
        case unavailable(String)
        case failed(String)
    }

    /// 卡片上看一个引擎的译文，或者几个引擎的放在一起对比
    enum Mode: Hashable {
        case single(TranslationEngine)
        case compare
    }

    let text: String
    let selection: LookupSelection?
    let allowsTranslation: Bool
    let canLookup: Bool
    @Published private(set) var showsDictionary: Bool
    @Published private(set) var lookup: DictionaryLookup?
    @Published private(set) var partIndex = 0
    @Published var showExamples = true
    @Published private(set) var usesExpansion: Bool
    @Published private(set) var sourceCode: String?
    @Published private(set) var suggestedSource: String?
    private var sourceWasChosen = false
    /// 只保留当前语言对另一种拼写已经完成的短译文。切换语言或关闭后失效。
    private var alternateResults: [TranslationEngine: Phase] = [:]
    private let initialEngine: TranslationEngine
    private var needsEngineCheck: Bool
    private let resolve: (LookupSelection) async -> DictionaryLookup
    private var lookupTask: Task<Void, Never>?

    private var expandedInput: String?
    let rejoinsLineBreak: Bool
    var canChangeInput: Bool { expandedInput != nil }
    var input: String { usesExpansion ? expandedInput ?? text : text }
    var savedWord: String { selection?.term ?? text }

    func loadDictionary() {
        guard canLookup, let selection, lookup == nil, lookupTask == nil else { return }
        let resolve = self.resolve
        lookupTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let result = await resolve(selection)
            guard !Task.isCancelled, let self else { return }
            self.lookup = result
            self.lookupTask = nil
        }
    }

    func showDictionary(_ show: Bool) {
        guard showsDictionary != show, show ? canLookup : allowsTranslation else { return }
        showsDictionary = show
        if show {
            loadDictionary()
        } else {
            start()
        }
    }

    func selectPart(_ index: Int) {
        guard showsDictionary, lookup?.parts.indices.contains(index) == true, index != partIndex else { return }
        partIndex = index
    }

    func useExpansion(_ value: Bool) {
        guard canChangeInput, usesExpansion != value else { return }
        let previous = results.filter { _, phase in
            guard case .done(let text) = phase else { return false }
            return text.utf8.count <= 8192
        }
        // 仅在用户点击时选用已命中的连字符拼写。迟到的词典结果不能改写正在翻译的输入。
        if value, rejoinsLineBreak, let joined = selection?.rejoinedInput(in: text, matching: lookup?.whole?.query),
           expandedInput != joined {
            expandedInput = joined
            alternateResults.removeAll()
        }
        usesExpansion = value
        let restored = alternateResults
        alternateResults = previous
        restartTranslation(restoring: restored)
    }

    func switchSource(to code: String?) {
        guard code != sourceCode else { return }
        sourceWasChosen = true
        suggestedSource = nil
        sourceCode = code
        alternateResults[.system] = nil
        // 只有系统翻译接收源语言。对比模式里不要重发 AI 和 DeepL 请求。
        systemRevision += 1
        tasks[.system]?.cancel()
        tasks[.system] = nil
        results[.system] = nil
        configuration = nil
        runMissing()
    }

    /// 原文、译文、释义在同一窗口内切换。只接收面板送来的按键，保留系统编辑快捷键。
    func handleLookupKey(code: UInt16, modifiers: NSEvent.ModifierFlags, isRepeat: Bool) -> Bool {
        guard selection != nil, modifiers.intersection([.command, .option, .control, .shift]) == .command else { return false }
        switch code {
        case 2 where allowsTranslation && canLookup: // ⌘D
            if !isRepeat { showDictionary(!showsDictionary) }
        case 14 where showsDictionary: // ⌘E
            guard let entries = lookup?.entries, entries.indices.contains(partIndex),
                  entries[partIndex].layout.canHideExamples else { return false }
            if !isRepeat { showExamples.toggle() }
        case 34 where !showsDictionary && canChangeInput: // ⌘I
            if !isRepeat { useExpansion(!usesExpansion) }
        default:
            // ⌘1 … ⌘6，键盘数字行的物理键码并非顺序排列。
            guard showsDictionary, let index = [18, 19, 20, 21, 23, 22].firstIndex(of: code),
                  let parts = lookup?.parts, parts.count > 1, parts.indices.contains(index) else { return false }
            if !isRepeat { selectPart(index) }
        }
        return true
    }

    /// 译成哪种语言；卡片上可以临时换
    @Published private(set) var targetCode: String
    @Published private(set) var mode: Mode
    /// 各个引擎的结果：换了引擎再换回来直接显示，换目标语言时清空
    @Published private(set) var results: [TranslationEngine: Phase] = [:]
    /// 系统翻译的会话配置，交给卡片上的 .translationTask 执行
    @Published private(set) var configuration: TranslationSession.Configuration?

    private let services: TranslationServices
    private var tasks: [TranslationEngine: Task<Void, Never>] = [:]
    /// 换目标语言后，之前的请求回来了也不用
    private var generation = 0
    // 系统会话独立失效，切换源语言不应中断对比中的其他引擎。
    private(set) var systemRevision = 0

    /// engine 是默认用的引擎；它现在用不了（没填 Key 之类）时先用系统翻译
    init(text: String, sourceLanguage: String?, targetLanguage: String, engine: TranslationEngine = .system,
         services: TranslationServices = .systemOnly, dictionaryFirst: Bool = false,
         allowsDictionary: Bool = true, allowsTranslation: Bool = true,
         resolve: @escaping (LookupSelection) async -> DictionaryLookup = LocalDictionary.resolve) {
        self.text = text
        sourceCode = sourceLanguage
        targetCode = targetLanguage
        self.services = services
        let selection = LookupSelection(text)
        canLookup = selection != nil && (allowsDictionary || dictionaryFirst)
        self.selection = selection
        self.allowsTranslation = allowsTranslation
        self.resolve = resolve
        // 只拆开标识符本身。外围标点仍属于翻译输入，查词与收藏使用清理后的词头。
        let joined = selection?.rejoinedInput(in: text)
        rejoinsLineBreak = joined != nil
        expandedInput = joined ?? selection?.expandedInput(in: text)
        usesExpansion = expandedInput != nil && (selection?.isIdentifier == true ||
            (joined != nil && selection?.hasHardBreak == false))
        let localOnly = dictionaryFirst && selection != nil
        showsDictionary = localOnly
        initialEngine = engine
        needsEngineCheck = localOnly
        // 单纯查词不访问 AI、DeepL 或翻译语言包。
        mode = .single(localOnly || services.unavailableReason(engine) == nil ? engine : .system)
    }

    deinit {
        lookupTask?.cancel()
        for task in tasks.values { task.cancel() }
    }

    /// 正在看的引擎；对比时是 nil
    var engine: TranslationEngine? {
        if case .single(let engine) = mode {
            return engine
        }
        return nil
    }

    var pairDescription: String {
        "\(LanguageOption.name(for: sourceCode)) → \(LanguageOption.name(for: targetCode))"
    }

    func phase(of engine: TranslationEngine) -> Phase {
        results[engine] ?? .checking
    }

    /// 正在看的引擎的状态
    var phase: Phase {
        phase(of: engine ?? .system)
    }

    /// 正在看的引擎翻译好的译文；对比时是 nil（每一家的译文单独复制）
    var translatedText: String? {
        guard let engine, case .done(let translated) = phase(of: engine) else { return nil }
        return translated
    }

    /// 卡片出现时开始翻译
    func start() {
        if showsDictionary || selection?.isWord == true { loadDictionary() }
        guard !showsDictionary, allowsTranslation else { return }
        if needsEngineCheck {
            needsEngineCheck = false
            mode = .single(services.unavailableReason(initialEngine) == nil ? initialEngine : .system)
        }
        runMissing()
    }

    /// 卡片消失时结束工作；保留完成的结果，再次显示时只重启被打断的引擎。
    func stop() {
        lookupTask?.cancel()
        lookupTask = nil
        alternateResults.removeAll()
        generation += 1
        systemRevision += 1
        for task in tasks.values { task.cancel() }
        tasks = [:]
        if configuration != nil { configuration = nil }
        let retained = results.filter { _, phase in
            switch phase {
            case .checking, .translating, .partial: return false
            default: return true
            }
        }
        if retained != results { results = retained }
    }

    /// 换一种目标语言重新翻译
    func switchTarget(to code: String) {
        guard code != targetCode else { return }
        suggestedSource = nil
        targetCode = code
        alternateResults.removeAll()
        restartTranslation()
    }

    private func restartTranslation(restoring restored: [TranslationEngine: Phase] = [:]) {
        generation += 1
        systemRevision += 1
        for task in tasks.values {
            task.cancel()
        }
        tasks = [:]
        results = restored
        configuration = nil
        runMissing()
    }

    /// 换引擎，或者切到对比：翻译过的直接显示，没翻译过的开始翻译
    func switchMode(to newMode: Mode) {
        guard newMode != mode else { return }
        mode = newMode
        runMissing()
    }

    /// 等正在跑的翻译都结束（测试用）
    func waitUntilFinished() async {
        await lookupTask?.value
        for task in tasks.values {
            await task.value
        }
    }

    /// 失败只重跑该引擎。点击两次或隐藏后迟到的操作不能重发。
    func retry(_ engine: TranslationEngine) {
        guard allowsTranslation, !showsDictionary, mode == .compare || self.engine == engine,
              case .failed = results[engine] else { return }
        if engine == .system {
            systemRevision += 1
            configuration = nil
        }
        tasks[engine]?.cancel()
        run(engine)
    }

    private func runMissing() {
        guard allowsTranslation, !showsDictionary else { return }
        let engines: [TranslationEngine]
        switch mode {
        case .single(let engine):
            engines = [engine]
        case .compare:
            engines = TranslationEngine.allCases
        }
        for engine in engines where results[engine] == nil {
            run(engine)
        }
    }

    private func run(_ engine: TranslationEngine) {
        if let reason = services.unavailableReason(engine) {
            results[engine] = .unavailable(reason)
            return
        }
        let generation = self.generation
        let services = self.services
        let text = input
        let source = self.sourceCode
        let target = targetCode
        if engine == .system {
            suggestedSource = nil
            guard source != target else {
                results[engine] = .failed(String(localized: "原文和译文语言相同，请更换一种语言。"))
                return
            }
            let canSuggest = !sourceWasChosen
            let languageSample = rejoinsLineBreak ? selection?.term ?? text : text
            results[engine] = .checking
            tasks[engine] = Task { [weak self] in
                guard !Task.isCancelled else { return }
                // 检查期间不持有整个模型；即使服务忽略取消，迟到结果也不能重新配置卡片。
                let status = await services.checkSystem(text, source, target)
                guard !Task.isCancelled, self?.generation == generation else { return }
                self?.applySystem(status)
                // 缺包提示立即可见。只检查一个候选，已安装且用户主动点击后才切换。
                guard canSuggest, status == .needsDownload || status == .unsupported,
                      let other = ContentClassifier.alternateSource(for: languageSample, source: source, target: target),
                      await services.checkSystem(text, other, target) == .installed,
                      let self, self.generation == generation, !Task.isCancelled else { return }
                self.suggestedSource = other
            }
            return
        }
        results[engine] = .translating
        tasks[engine] = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let buffer = TranslationStreamBuffer { [weak self] preview in
                guard let self, self.generation == generation, !Task.isCancelled else { return }
                self.results[engine] = .partial(preview)
            }
            defer { buffer.cancel() }
            do {
                let stream = try await services.translate(engine, text, target)
                for try await piece in stream {
                    guard let self, self.generation == generation, !Task.isCancelled else { return }
                    buffer.append(piece)
                }
                guard let self, self.generation == generation, !Task.isCancelled else { return }
                let translated = buffer.text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.results[engine] = translated.isEmpty ? .failed(String(localized: "\(engine.title) 没有返回译文")) : .done(translated)
            } catch {
                guard let self, self.generation == generation, !Task.isCancelled else { return }
                self.results[engine] = .failed(TranslationModel.describe(error))
            }
        }
    }

    /// 系统翻译先确认语言包已经装好。没装好时不在浮窗里弹系统下载框（非激活面板里显示不正常），而是引导去设置页下载。
    private func applySystem(_ status: SystemTranslationStatus) {
        switch status {
        case .installed:
            results[.system] = .translating
            configuration = TranslationSession.Configuration(source: sourceCode.map { Locale.Language(identifier: $0) },
                                                             target: Locale.Language(identifier: targetCode))
        case .needsDownload:
            results[.system] = .needsDownload
        case .unsupported:
            results[.system] = .failed(String(localized: "系统翻译暂不支持「\(pairDescription)」"))
        case .failed(let message):
            results[.system] = .failed(message)
        }
    }

    func translate(revision: Int, using translate: (String) async throws -> String) async {
        guard revision == systemRevision, configuration != nil, !Task.isCancelled else { return }
        do {
            let response = try await translate(input)
            guard revision == systemRevision, !Task.isCancelled else { return }
            results[.system] = response.allSatisfy(\.isWhitespace)
                ? .failed(String(localized: "\(TranslationEngine.system.title) 没有返回译文")) : .done(response)
        } catch {
            guard revision == systemRevision, !Task.isCancelled else { return }
            results[.system] = .failed(String(localized: "翻译失败：\(error.localizedDescription)"))
        }
        configuration = nil
    }

    private static func describe(_ error: Error) -> String {
        if let failure = error as? DeepLClient.Failure {
            return failure.message
        }
        return AIClient.describe(error)
    }
}

struct TranslationCardView: View {
    @ObservedObject var model: TranslationModel
    /// 原文是在可以编辑的地方选中的文字时，才能「替换原文」
    var canReplace: Bool
    var onAction: (CardAction) -> Void
    var onMore: (() -> Void)?
    var onDownload: () -> Void
    /// 去设置里把引擎设置好（DeepL 的 Key 在「翻译」，AI 在「AI」）
    var onOpenSettings: ((SettingsTab) -> Void)? = nil
    var onClose: () -> Void

    /// 可注入仅使用本机已安装语言包的执行器。默认仍由 SwiftUI 提供会话。
    var systemTranslation: (@MainActor (TranslationModel, Int) async -> Void)? = nil

    @State private var showsOriginal = false

    private var lookupHeader: AnyView? {
        guard model.canLookup && model.allowsTranslation else { return nil }
        return AnyView(
            Picker("查询方式", selection: Binding(get: { model.showsDictionary }, set: model.showDictionary)) {
                Text("翻译").tag(false)
                Text("词典").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize().help("切换翻译与词典（⌘D）")
        )
    }

    var body: some View {
        CardContainer(title: model.showsDictionary ? String(localized: "词典") : String(localized: "翻译"),
                      subtitle: model.showsDictionary || usesSystem ? nil : model.pairDescription,
                      header: lookupHeader, readingSurface: true, onClose: onClose) {
            if model.showsDictionary {
                DictionaryPage(model: model, onAction: onAction, onMore: onMore)
            } else {
                translationContent
            }
        }
        .background {
            if let configuration = model.configuration {
                let revision = model.systemRevision
                if let systemTranslation {
                    Color.clear.task(id: revision) { await systemTranslation(model, revision) }
                } else {
                    Color.clear.translationTask(configuration) { session in
                        await model.translate(revision: revision) { text in
                            try await session.translate(text).targetText
                        }
                    }
                    .id(revision)
                }
            }
        }
        .task {
            model.start()
        }
        .onDisappear {
            model.stop()
        }
    }

    @ViewBuilder private var translationContent: some View {
        // 英文界面里语言菜单和引擎分段放一行放不下，就分成两行，不让「对比」被截掉
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                targetMenu
                Spacer()
                enginePicker
            }
            VStack(alignment: .leading, spacing: 6) {
                targetMenu
                enginePicker
            }
        }
        .font(.callout)
        if model.canChangeInput {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.text).font(.callout.monospaced()).lineLimit(2).textSelection(.enabled)
                    if model.usesExpansion {
                        Text(model.input).font(.body.weight(.medium)).lineLimit(2).textSelection(.enabled)
                    }
                }
                Spacer(minLength: 4)
                Toggle(isOn: Binding(get: { model.usesExpansion }, set: model.useExpansion)) {
                    if model.rejoinsLineBreak { Text("合并断词") } else { Text("拆词") }
                }
                .toggleStyle(.button).controlSize(.small).fixedSize()
                .help(model.rejoinsLineBreak ? Text("切换原文与合并断词翻译（⌘I）") : Text("切换原文与拆词翻译（⌘I）"))
            }
        } else {
            let preview = String(model.text.prefix(160))
            HStack(alignment: .top, spacing: 6) {
                if showsOriginal {
                    LongTextView(text: AdaptiveText.displayed(model.text), secondary: true)
                        .frame(height: 98)
                } else {
                    Text(preview).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(3).textSelection(.enabled)
                }
                if preview.count > 42 || preview.contains(where: \.isNewline) {
                    Spacer(minLength: 0)
                    Button { showsOriginal.toggle() } label: {
                        Image(systemName: showsOriginal ? "chevron.up" : "chevron.down")
                            .accessibilityLabel(showsOriginal ? Text("收起原文") : Text("展开原文"))
                    }
                    .buttonStyle(LookupIconStyle())
                    .help(showsOriginal ? Text("收起原文") : Text("展开原文"))
                }
            }
        }
        Divider()
        if model.mode == .compare {
            ViewThatFits(in: .vertical) {
                comparison.fixedSize(horizontal: false, vertical: true)
                ScrollView { comparison.padding(.trailing, 6) }.frame(height: 360)
            }
            .frame(maxHeight: 360, alignment: .top)
            .fixedSize(horizontal: false, vertical: true)
        } else {
            result(model.phase, engine: model.engine ?? .system, compact: false)
                .animation(Motion.content, value: model.phase)
        }
        if model.mode != .compare, let lookup = model.lookup, !lookup.entries.isEmpty {
            DictionaryPreview(lookup: lookup) { model.showDictionary(true) }
        }
        FlowLayout(spacing: 8) {
            if let translated = model.translatedText {
                Button("复制译文") { onAction(.copy(translated)) }
                    .keyboardShortcut("c", modifiers: .command)
                if canReplace {
                    Button("替换原文") { onAction(.replace(translated)) }
                        .keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(.bordered)
                        .help("用译文替换选中的文字（⌘↩）")
                }
                Button { onAction(.pinText(translated)) } label: {
                    Image(systemName: "pin").accessibilityLabel(Text("贴到屏幕"))
                }
                .buttonStyle(LookupIconStyle())
                .help("把译文贴在屏幕最前面，边看原文边对照")
                Button { Speaker.shared.speak(translated, language: model.targetCode) } label: {
                    Image(systemName: "speaker.wave.2").accessibilityLabel(Text("朗读"))
                }
                .buttonStyle(LookupIconStyle())
                .help("朗读")
                if VocabularyStore.isWordLike(model.savedWord) {
                    Button {
                        onAction(.addToVocabulary(word: model.savedWord, translation: translated, source: model.sourceCode,
                                                  target: model.targetCode))
                    } label: {
                        Image(systemName: "bookmark").accessibilityLabel(Text("加入生词本"))
                    }
                    .buttonStyle(LookupIconStyle())
                    .help("把这个词和译文存到生词本，之后可以复习")
                }
            }
            if let onMore {
                Button(action: onMore) {
                    Image(systemName: "ellipsis").accessibilityLabel(Text("更多功能"))
                }
                .buttonStyle(LookupIconStyle())
                .help("更多功能")
            }
        }
        .controlSize(.small)
    }

    private var usesSystem: Bool { model.engine == .system || model.mode == .compare }

    private var targetMenu: some View {
        HStack(spacing: 5) {
            if usesSystem {
                Menu {
                    Button("自动识别") { model.switchSource(to: nil) }
                    ForEach(LanguageOption.translationTargets) { option in
                        Button(option.name) { model.switchSource(to: option.id) }
                            .disabled(option.id == model.sourceCode)
                    }
                } label: {
                    Text(LanguageOption.name(for: model.sourceCode))
                }
                .accessibilityLabel(Text("原文语言"))
                .accessibilityValue(Text(LanguageOption.name(for: model.sourceCode)))
                .help("原文语言")
                Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
            }
            Menu {
                ForEach(LanguageOption.translationTargets) { option in
                    Button(option.name) { model.switchTarget(to: option.id) }
                        .disabled(option.id == model.targetCode)
                }
            } label: {
                if usesSystem {
                    Text(LanguageOption.name(for: model.targetCode))
                } else {
                    Text("译成\(LanguageOption.name(for: model.targetCode))")
                }
            }
            .accessibilityLabel(Text("目标语言"))
            .accessibilityValue(Text(LanguageOption.name(for: model.targetCode)))
            .help("换一种语言重新翻译")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private var enginePicker: some View {
        Picker("翻译引擎", selection: modeBinding) {
            ForEach(TranslationEngine.allCases) { engine in
                Text(engine.title).tag(TranslationModel.Mode.single(engine))
            }
            Text("对比").tag(TranslationModel.Mode.compare)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        .help("换一个翻译引擎，或者把几家的译文放在一起对比")
    }

    private var modeBinding: Binding<TranslationModel.Mode> {
        Binding(get: { model.mode }, set: { model.switchMode(to: $0) })
    }

    /// 几家的译文一段接一段排下来，每一段可以单独复制、替换原文
    private var comparison: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(TranslationEngine.allCases) { engine in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(engine.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if case .done(let translated) = model.phase(of: engine) {
                            Button("复制") { onAction(.copy(translated)) }
                            if canReplace {
                                Button("替换原文") { onAction(.replace(translated)) }
                            }
                        }
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    result(model.phase(of: engine), engine: engine, compact: true)
                }
            }
        }
        .animation(Motion.content, value: model.results)
    }

    @ViewBuilder
    private var sourceSuggestion: some View {
        if let code = model.suggestedSource {
            Button("按「\(LanguageOption.name(for: code))」翻译") { model.switchSource(to: code) }
                .controlSize(.small)
                .help("使用本机已安装的语言包")
        }
    }

    @ViewBuilder
    private func result(_ phase: TranslationModel.Phase, engine: TranslationEngine, compact: Bool) -> some View {
        switch phase {
        case .checking, .translating:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("翻译中…")
                    .foregroundStyle(.secondary)
            }
            .transition(.opacity)
        case .needsDownload:
            VStack(alignment: .leading, spacing: 6) {
                if model.sourceCode == nil {
                    Text("请先在上方选择原文语言，再下载对应的语言包。").font(.callout)
                } else {
                    Text("需要先下载「\(model.pairDescription)」的离线语言包。")
                        .font(.callout)
                    Button("去下载语言包…", action: onDownload)
                        .controlSize(.small)
                    sourceSuggestion
                }
            }
            .transition(.opacity)
        case .partial(let translated):
            AdaptiveText(text: translated, compact: compact, secondary: true)
        case .done(let translated):
            AdaptiveText(text: translated, compact: compact)
                .transition(.opacity)
        case .unavailable(let message):
            VStack(alignment: .leading, spacing: 6) {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let onOpenSettings {
                    Button("去设置…") { onOpenSettings(engine == .ai ? .ai : .translation) }
                        .controlSize(.small)
                }
            }
            .transition(.opacity)
        case .failed(let message):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .lineLimit(4)
                    .help(message)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                if engine != .system || model.sourceCode != model.targetCode {
                    Button("重试") { model.retry(engine) }
                        .controlSize(.small).fixedSize()
                }
            }
            .transition(.opacity)
            if engine == .system { sourceSuggestion }
        }
    }
}

/// 从翻译卡片跳到设置页下载语言包时，告诉设置页要下载哪一对语言。
@MainActor
final class TranslationDownloadRequest: ObservableObject {
    /// 同一语言对也可能被连续选中（A → B → A），用独立标识拒绝之前的检查结果。
    struct Pair: Equatable {
        let source: String
        let target: String
        private let id = UUID()
    }

    @Published private(set) var pair = Pair(source: "en", target: "zh-Hans")
    @Published private(set) var status: SystemTranslationStatus?
    @Published private(set) var activeDownload: UUID?
    @Published private(set) var message: String?
    private(set) var pendingAutoStart = false

    var source: String {
        get { pair.source }
        set { if newValue != source { select(source: newValue, target: target) } }
    }

    var target: String {
        get { pair.target }
        set { if newValue != target { select(source: source, target: newValue) } }
    }

    var canDownload: Bool {
        activeDownload == nil && status == .needsDownload && !source.isEmpty && source != target
    }

    func request(source: String?, target: String) {
        let explicit = source?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if explicit == self.source, target == self.target, activeDownload != nil || pendingAutoStart { return }
        select(source: explicit, target: target, automatic: !explicit.isEmpty && explicit != target)
    }

    private func select(source: String, target: String, automatic: Bool = false) {
        pendingAutoStart = automatic
        activeDownload = nil
        message = nil
        status = nil
        pair = Pair(source: source, target: target)
    }

    /// 退出时保留语言选择，换掉检查标识。旧结果不能触发下载或覆盖重入后的状态。
    /// 只停止本页的等待和轮询，不撤销系统已经接受的下载。
    func leavePage() {
        select(source: source, target: target)
    }

    /// 只有确认当前语言对支持且尚未安装，才允许启动系统下载。
    func receive(_ result: SystemTranslationStatus, for checked: Pair, download: UUID? = nil) {
        guard checked == pair, download == activeDownload else { return }
        status = result
        if pendingAutoStart {
            pendingAutoStart = false
            startDownload()
        }
    }

    func startDownload() {
        guard canDownload else { return }
        message = nil
        activeDownload = UUID()
    }

    func finish(_ download: UUID, message: String?) {
        guard activeDownload == download else { return }
        self.message = message
        activeDownload = nil
    }
}
