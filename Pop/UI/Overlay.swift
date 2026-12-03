import AppKit
import SwiftUI

/// 圆盘可以覆盖菜单栏的软件区域，仍避开 Dock 和屏幕实际遮挡。
/// 参数和结果均使用 AppKit 全局屏幕坐标；不读取或修改系统偏好。
struct RingScreenBoundary: Equatable {
    let availableFrame: CGRect
    let excludedFrames: [CGRect]
    let displayScale: CGFloat

    init(screenFrame: CGRect, visibleFrame: CGRect, topInset: CGFloat = 0,
         auxiliaryTopLeft: CGRect? = nil, auxiliaryTopRight: CGRect? = nil,
         displayScale: CGFloat = 1) {
        self.displayScale = displayScale.isFinite && displayScale > 0 ? displayScale : 1
        let visible = screenFrame.intersection(visibleFrame)
        guard !visible.isNull, visible.width > 0, visible.height > 0 else {
            availableFrame = .zero
            excludedFrames = []
            return
        }
        // 只放开顶部菜单栏；左右和底部继续采用 visibleFrame 的 Dock 边界。
        let available = CGRect(x: visible.minX, y: visible.minY, width: visible.width,
                               height: screenFrame.maxY - visible.minY)
        availableFrame = available
        let obscuredHeight = topInset.isFinite ? min(max(topInset, 0), screenFrame.height) : 0
        guard obscuredHeight > 0 else {
            excludedFrames = []
            return
        }
        let topBand = CGRect(x: screenFrame.minX, y: screenFrame.maxY - obscuredHeight,
                             width: screenFrame.width, height: obscuredHeight)
        // NSScreen 的两个辅助区域已是全局坐标，表示顶部仍能显示的左右部分。
        // 从顶部条带扣掉它们，留下实际遮挡；元数据为空时保守保留整个遮挡条带。
        let unobscured = [auxiliaryTopLeft, auxiliaryTopRight].compactMap { $0 }
            .filter { !$0.isNull && !$0.isEmpty }
        let obscured = unobscured.reduce([topBand]) { pieces, area in
            pieces.flatMap { Self.subtract(area, from: $0) }
        }
        excludedFrames = obscured.map { $0.intersection(available) }
            .filter { !$0.isNull && !$0.isEmpty }
    }

    private static func subtract(_ area: CGRect, from source: CGRect) -> [CGRect] {
        let cut = source.intersection(area)
        guard !cut.isNull, !cut.isEmpty else { return [source] }
        return [
            CGRect(x: source.minX, y: source.minY, width: cut.minX - source.minX, height: source.height),
            CGRect(x: cut.maxX, y: source.minY, width: source.maxX - cut.maxX, height: source.height),
            CGRect(x: cut.minX, y: source.minY, width: cut.width, height: cut.minY - source.minY),
            CGRect(x: cut.minX, y: cut.maxY, width: cut.width, height: source.maxY - cut.maxY)
        ].filter { !$0.isEmpty }
    }
}

/// 只记住最近一次唤起的切口，不保留模型、窗口或系统偏好。
/// 相同配置在一个按钮宽度内重复唤起时，尽量沿用动作方向；是否仍能容纳由几何求解器决定。
struct RingPlacementCache {
    struct Key: Equatable {
        let configuredSlotIDs: [String?]
        let slotCount: Int
        let safeFrame: CGRect
        let excludedFrames: [CGRect]
        let displayScale: CGFloat
        let appearance: RingAppearance

        init(configuredSlotIDs: [String?], slotCount: Int, safeFrame: CGRect,
             excludedFrames: [CGRect], displayScale: CGFloat, appearance: RingAppearance = .default) {
            self.configuredSlotIDs = configuredSlotIDs
            self.slotCount = slotCount
            self.safeFrame = safeFrame
            self.excludedFrames = excludedFrames
            self.displayScale = displayScale
            self.appearance = appearance.normalized
        }
    }

    private struct Entry {
        let key: Key
        let anchor: CGPoint
        let buttonSize: CGSize
        let displayOrder: [Int]
    }

    private var previous: Entry?

    func preferredDisplayOrder(for key: Key, anchor: CGPoint) -> [Int]? {
        guard let previous, previous.key == key,
              hypot(anchor.x - previous.anchor.x, anchor.y - previous.anchor.y)
                <= max(previous.buttonSize.width, previous.buttonSize.height) else { return nil }
        return previous.displayOrder
    }

    mutating func record(_ placement: RingPlacement, for key: Key) {
        previous = Entry(key: key, anchor: placement.anchor, buttonSize: placement.buttonSize,
                         displayOrder: placement.displayOrder)
    }

    mutating func clear() {
        previous = nil
    }
}

/// 圆盘、结果卡片和提示共用的浮动面板：无边框、透明、不激活 App。
/// 不激活很关键：原来的 App 一直在前台，选区不会丢，模拟的 ⌘C 也不会发到我们自己身上。
final class OverlayPanel: NSPanel {
    /// 返回 true 表示已处理
    var keyHandler: ((NSEvent) -> Bool)?
    var cancelHandler: (() -> Void)?
    /// 正在播放退场动画。退场窗口可能还是键盘焦点，这时一按键就立刻收起，把焦点还回去。
    var isLeaving = false

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: true)
        isFloatingPanel = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if isLeaving {
            orderOut(nil)
            return
        }
        if keyHandler?(event) == true { return }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if isLeaving {
            orderOut(nil)
        } else if let cancelHandler {
            cancelHandler()
        } else {
            super.cancelOperation(sender)
        }
    }
}

/// 一次浮窗展示的进场、退场状态，视图根据它做动画。
@MainActor
final class OverlayPresentation: ObservableObject {
    enum Phase: Equatable {
        /// 刚放进窗口，先按「进场前」的样子画第一帧
        case entering
        case shown
        /// 正在退场（已经挪到退场窗口里）
        case leaving
    }

    @Published fileprivate(set) var phase: Phase = .entering

    init(phase: Phase = .entering) {
        self.phase = phase
    }
}

/// 卡片和提示的进场、退场：从指针所在的那个角弹出来，收起时淡出。
struct OverlayStage<Content: View>: View {
    enum Style {
        /// 卡片从 anchor 这个角（指针所在的一侧）长出来
        case card(UnitPoint)
        case toast
    }

    @ObservedObject var presentation: OverlayPresentation
    let style: Style
    let content: Content
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    private var reduceMotion: Bool {
        systemReduceMotion && !Motion.ignoresReduceMotion
    }

    init(presentation: OverlayPresentation, style: Style, @ViewBuilder content: () -> Content) {
        self.presentation = presentation
        self.style = style
        self.content = content()
    }

    var body: some View {
        let phase = presentation.phase
        content
            .scaleEffect(scale(phase), anchor: anchor)
            .opacity(phase == .shown ? 1 : 0)
            .animation(phase == .shown ? openAnimation : Motion.exit, value: phase)
    }

    private var anchor: UnitPoint {
        switch style {
        case .card(let anchor): return anchor
        case .toast: return .center
        }
    }

    private var openAnimation: Animation {
        switch style {
        case .card: return Motion.cardOpen
        case .toast: return Motion.toastOpen
        }
    }

    private func scale(_ phase: OverlayPresentation.Phase) -> CGFloat {
        guard !reduceMotion else { return 1 }
        switch (phase, style) {
        case (.shown, _): return 1
        case (.entering, .card): return 0.9
        case (.entering, .toast): return 0.8
        case (.leaving, .card): return 0.96
        case (.leaving, .toast): return 0.9
        }
    }
}

@MainActor
final class OverlayController {
    enum Mode: Equatable {
        case hidden
        case ring
        case card
        case toast
    }

    private(set) var mode: Mode = .hidden
    var isVisible: Bool { mode != .hidden }

    /// 用户主动关闭（Esc、点击外面、切到别的 App）
    var onDismiss: (() -> Void)?
    /// 圆盘模式下的按键（数字选择、回车确认等），返回 true 表示已处理
    var onRingKey: ((NSEvent) -> Bool)?
    /// 圆盘模式下点击了面板
    var onRingClick: (() -> Void)?

    /// 圆盘的逻辑圆心始终是原唤起点，与窗口中心无关。
    private(set) var ringCenter: CGPoint?

    private var panel = OverlayPanel()
    /// 播完退场动画收回来的窗口，下次换主窗口时先用它们，少建窗口
    private var sparePanels: [OverlayPanel] = []
    /// 当前内容的进场、退场状态
    private var presentation = OverlayPresentation()
    /// 正在播放退场动画的窗口：旧内容挪到这里淡出，主窗口马上可以显示下一个内容
    private var leavingPanels: [Int: OverlayPanel] = [:]
    private var leavingCounter = 0
    private let diagnostics = OverlayDiagnostics()
    private var cardAnchor: CGPoint = .zero
    /// 卡片模式下的按键处理（列表的上下选择、回车等），返回 true 表示已处理
    private var cardKeyHandler: ((NSEvent) -> Bool)?
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var keyMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var screensObserver: NSObjectProtocol?
    private var toastTimer: Timer?
    private var cancelsOnScreenChange = false
    private var ringPlacementCache = RingPlacementCache()
    private let backdropTone = BackdropTone()

    private static let maxSparePanels = 2

    /// 给圆盘阴影和弹开时的回弹留的边距
    static let ringPadding: CGFloat = 22

    init() {
        attachHandlers(to: panel)
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                                                object: nil, queue: .main) { [weak self] note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let self, window === self.panel, self.mode == .ring || self.mode == .card else { return }
                self.dismissByUser()
            }
        }
        screensObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                 object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.ringPlacementCache.clear()
                self.backdropTone.clearCache()
                if self.cancelsOnScreenChange {
                    // 手势中途换屏、改缩放或改变 Dock 安全区时，取消而不是重排到别的功能。
                    self.dismissByUser()
                } else {
                    self.keepCardOnScreen()
                }
            }
        }
    }

    // MARK: - 显示

    func showRing(_ model: RingViewModel, center: CGPoint) {
        let boundary = Self.ringScreenBoundary(containing: center)
        let key = RingPlacementCache.Key(configuredSlotIDs: model.configuredSlotIDs, slotCount: model.slots.count,
                                         safeFrame: boundary.availableFrame, excludedFrames: boundary.excludedFrames,
                                         displayScale: boundary.displayScale, appearance: model.appearance)
        let preferred = ringPlacementCache.preferredDisplayOrder(for: key, anchor: center)
        model.freezePlacement(anchor: center, safeFrame: boundary.availableFrame,
                              excludedFrames: boundary.excludedFrames, displayScale: boundary.displayScale,
                              preferredDisplayOrder: preferred, appearance: model.appearance)
        guard let placement = model.placement else { return }
        ringPlacementCache.record(placement, for: key)
        let presentation = OverlayPresentation()
        present(RingMenuView(model: model, presentation: presentation), frame: placement.frame,
                mode: .ring, presentation: presentation)
        ringCenter = placement.anchor
        cancelsOnScreenChange = true
    }

    /// keyHandler 在输入框之前拿到按键，列表类的卡片（剪贴板历史、全部功能）用它处理上下选择和回车。
    func showCard<Content: View>(_ content: Content, anchor: CGPoint, cancelsOnScreenChange: Bool = false,
                                 keyHandler: ((NSEvent) -> Bool)? = nil) {
        cardAnchor = anchor
        let initial = CGSize(width: 404, height: 160)
        let frame = ScreenGeometry.cardFrame(anchor: anchor, size: initial, within: Self.visibleFrame(containing: anchor),
                                             gap: Self.cardGap)
        let presentation = OverlayPresentation()
        let hosted = OverlayStage(presentation: presentation, style: .card(Self.growAnchor(frame: frame, from: anchor))) {
            content
        }
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { [weak self, weak presentation] size in
            guard let presentation else { return }
            self?.resizeCard(to: size, for: presentation)
        }
        present(hosted, frame: frame, mode: .card, presentation: presentation)
        cardKeyHandler = keyHandler
        self.cancelsOnScreenChange = cancelsOnScreenChange
    }

    /// 卡片四周留了阴影的边距，窗口离指针近一点，看起来卡片和指针的距离才合适
    private static let cardGap: CGFloat = 6

    /// 卡片从离指针最近的那个角长出来
    static func growAnchor(frame: CGRect, from anchor: CGPoint) -> UnitPoint {
        let fromLeft = frame.midX >= anchor.x
        // AppKit 坐标 y 向上：卡片在指针下面时，从卡片的上边长出来
        let fromTop = frame.midY <= anchor.y
        switch (fromLeft, fromTop) {
        case (true, true): return .topLeading
        case (false, true): return .topTrailing
        case (true, false): return .bottomLeading
        case (false, false): return .bottomTrailing
        }
    }

    /// 屏幕上的点（AppKit 坐标）是否落在浮窗上
    func contains(_ point: CGPoint) -> Bool {
        mode != .hidden && panel.frame.contains(point)
    }

    func showToast(_ message: String, anchor: CGPoint) {
        // 四周留出阴影的位置
        let size = CGSize(width: max(140, CGFloat(message.count) * 14 + 76), height: 72)
        let frame = ScreenGeometry.cardFrame(anchor: anchor, size: size, within: Self.visibleFrame(containing: anchor),
                                             gap: 0)
        let presentation = OverlayPresentation()
        present(OverlayStage(presentation: presentation, style: .toast) { ToastView(message: message) },
                frame: frame, mode: .toast, presentation: presentation)
        toastTimer = Timer.scheduledTimer(withTimeInterval: Motion.toastDuration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.mode == .toast else { return }
                self.hide()
            }
        }
    }

    /// 收起浮窗。animated 为 false 时立刻消失（截图、取色前不能让浮窗留在屏幕上）。
    func hide(animated: Bool = true) {
        toastTimer?.invalidate()
        toastTimer = nil
        cardKeyHandler = nil
        removeMonitors()
        retireContent(animated: animated)
        mode = .hidden
        cancelsOnScreenChange = false
        ringCenter = nil
        panel.orderOut(nil)
        panel.contentView = nil
        diagnostics.record(.hidden, window: 0, frame: panel.frame, ghosts: leavingPanels.count)
    }

    // MARK: - 内部

    private func present<Content: View>(_ content: Content, frame: CGRect, mode: Mode, presentation: OverlayPresentation) {
        diagnostics.record(.presentBegin, window: 0, frame: panel.frame, ghosts: leavingPanels.count)
        toastTimer?.invalidate()
        toastTimer = nil
        ringCenter = nil
        cancelsOnScreenChange = false
        cardKeyHandler = nil
        // 正在显示的内容挪去退场，和新内容的进场同时进行
        retireContent(animated: true)
        // 先记下新的状态再放内容：卡片第一次排版时就会报告大小，这时要认得出它是当前的卡片
        self.mode = mode
        self.presentation = presentation
        // 先给空面板设置目标尺寸，避免新内容首次排版继承上一张卡片的大小。
        panel.setFrame(frame, display: true)
        diagnostics.record(.initialFrameApplied, window: 0, frame: panel.frame, ghosts: leavingPanels.count)
        let hosting = NSHostingView(rootView: content)
        hosting.sizingOptions = []
        panel.contentView = hosting
        diagnostics.record(.hostingInstalled, window: 0, frame: panel.frame, ghosts: leavingPanels.count)
        matchBackdrop(behind: frame, for: presentation)
        // 先按「进场前」的样子画出第一帧，下一轮再切到显示状态，视图才有动画可做
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                if presentation.phase == .entering {
                    presentation.phase = .shown
                    if let self {
                        self.diagnostics.record(.phaseShown, window: 0, frame: self.panel.frame, ghosts: self.leavingPanels.count)
                    }
                }
            }
        }
        if mode == .toast {
            removeMonitors()
            panel.ignoresMouseEvents = true
            // 提示不需要键盘：先收起面板交还键盘焦点，再不抢焦点地显示出来。
            if panel.isKeyWindow {
                panel.orderOut(nil)
            }
            panel.orderFrontRegardless()
        } else {
            panel.ignoresMouseEvents = false
            installMonitors()
            panel.makeKeyAndOrderFront(nil)
        }
    }

    /// 后面偏深就用深色外观，偏浅就用浅色外观。系统玻璃自己判断明暗时常常来不及切换。
    /// 截不到时沿用上一次的外观，演示模式保持系统外观。
    private func matchBackdrop(behind frame: CGRect, for presentation: OverlayPresentation) {
        guard !OverlayDemo.isEnabled else { return }
        Task { [weak self] in
            guard let dark = await self?.backdropTone.isDark(behind: frame),
                  let self, self.presentation === presentation, self.mode != .hidden else { return }
            self.panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        }
    }

    private func attachHandlers(to panel: OverlayPanel) {
        panel.isLeaving = false
        panel.keyHandler = { [weak self] event in
            MainActor.assumeIsolated {
                self?.handleKey(event) ?? false
            }
        }
        panel.cancelHandler = { [weak self] in
            MainActor.assumeIsolated {
                self?.dismissByUser()
            }
        }
    }

    /// 正在显示的内容留在原来的窗口里播放退场动画，换一个窗口当主窗口：新内容的进场和旧内容的退场可以同时进行。
    /// 不能把内容挪到另一个窗口里退场：玻璃换了窗口要重新取样，会闪一下，窗口的深浅外观也跟着丢了。
    private func retireContent(animated: Bool) {
        guard mode != .hidden, panel.contentView != nil else { return }
        let leaving = presentation
        guard animated, OverlayRenderProbe.current != .noGhost else {
            panel.contentView = nil
            return
        }
        let ghost = panel
        ghost.isLeaving = true
        ghost.keyHandler = nil
        ghost.cancelHandler = nil
        ghost.ignoresMouseEvents = true
        let next = sparePanels.popLast() ?? OverlayPanel()
        next.appearance = ghost.appearance
        attachHandlers(to: next)
        panel = next
        leavingCounter += 1
        let token = leavingCounter
        leavingPanels[token] = ghost
        diagnostics.record(.ghostCreated, window: token, frame: ghost.frame, ghosts: leavingPanels.count)
        leaving.phase = .leaving
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.exitDuration + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                self?.finishLeaving(token)
            }
        }
    }

    private func finishLeaving(_ token: Int) {
        guard let ghost = leavingPanels.removeValue(forKey: token) else { return }
        ghost.orderOut(nil)
        ghost.contentView = nil
        diagnostics.record(.ghostFinished, window: token, frame: ghost.frame, ghosts: leavingPanels.count)
        if sparePanels.count < Self.maxSparePanels {
            sparePanels.append(ghost)
        }
    }

    /// 显示器的分辨率、排列变了（在卡片里换了分辨率、拔掉了显示器）：卡片挪回屏幕里，之后长大缩小也从挪过的位置算
    private func keepCardOnScreen() {
        guard mode == .card else { return }
        let frame = panel.frame
        let moved = ScreenGeometry.clamp(frame, within: Self.visibleFrame(containing: CGPoint(x: frame.midX, y: frame.midY)))
        guard moved != frame else { return }
        cardAnchor.x += moved.minX - frame.minX
        cardAnchor.y += moved.minY - frame.minY
        panel.setFrame(moved, display: true)
    }

    /// 卡片内容的大小变了（比如翻译结果出来了）就跟着改窗口大小。已经退场的卡片不管。
    private func resizeCard(to size: CGSize, for owner: OverlayPresentation) {
        guard mode == .card, owner === presentation, size.width > 0, size.height > 0 else { return }
        let frame = ScreenGeometry.pixelAlignedWindowFrame(
            ScreenGeometry.cardFrame(anchor: cardAnchor, size: size, within: Self.visibleFrame(containing: cardAnchor),
                                     gap: Self.cardGap), scale: panel.backingScaleFactor)
        guard frame != panel.frame else { return }
        diagnostics.record(.resizeRequested, window: 0, frame: frame, ghosts: leavingPanels.count)
        // 在 SwiftUI 布局回调里直接改窗口大小会重入布局，放到下一轮 RunLoop。
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.mode == .card, owner === self.presentation, frame != self.panel.frame else { return }
                self.panel.setFrame(frame, display: true)
                self.diagnostics.record(.resizeApplied, window: 0, frame: self.panel.frame, ghosts: self.leavingPanels.count)
            }
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        if event.keyCode == 53 { // Esc
            dismissByUser()
            return true
        }
        if mode == .ring {
            return onRingKey?(event) ?? false
        }
        return false
    }

    private func dismissByUser() {
        guard mode != .hidden else { return }
        hide()
        onDismiss?()
    }

    private func installMonitors() {
        guard globalClickMonitor == nil else { return }
        // 点到其他 App 上：关闭
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.dismissByUser()
            }
        }
        // 点到面板上：圆盘模式由我们自己处理，不依赖 SwiftUI 手势在非激活窗口里的表现
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.mode == .ring, event.window === self.panel else { return false }
                self.onRingClick?()
                return true
            }
            return handled ? nil : event
        }
        // 卡片里的输入框会先拿到按键：Esc 会被当成「补全」，上下键会移动光标，所以在这里先拦下来
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.mode == .card, event.window === self.panel else { return false }
                // 正在用输入法打字（还有没确认的拼音）：方向键、回车、Esc 都留给输入法选字、取消
                if Self.isComposing(in: self.panel) {
                    return false
                }
                if event.keyCode == 53 { // Esc：卡片自己没处理（比如取消多选）就关闭
                    if self.cardKeyHandler?(event) != true {
                        self.dismissByUser()
                    }
                    return true
                }
                return self.cardKeyHandler?(event) ?? false
            }
            return handled ? nil : event
        }
    }

    private func removeMonitors() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
        }
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
        }
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        globalClickMonitor = nil
        localClickMonitor = nil
        keyMonitor = nil
    }

    /// 输入框里有输入法还没确认的文字（打了拼音还没选字）
    static func isComposing(in window: NSWindow) -> Bool {
        (window.firstResponder as? NSTextView)?.hasMarkedText() ?? false
    }

    static func visibleFrame(containing point: CGPoint) -> CGRect {
        screen(containing: point)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    }

    static func ringScreenBoundary(containing point: CGPoint) -> RingScreenBoundary {
        guard let screen = screen(containing: point) else {
            let fallback = CGRect(x: 0, y: 0, width: 1440, height: 900)
            return RingScreenBoundary(screenFrame: fallback, visibleFrame: fallback)
        }
        return RingScreenBoundary(screenFrame: screen.frame, visibleFrame: screen.visibleFrame,
                                  topInset: screen.safeAreaInsets.top,
                                  auxiliaryTopLeft: screen.auxiliaryTopLeftArea,
                                  auxiliaryTopRight: screen.auxiliaryTopRightArea,
                                  displayScale: screen.backingScaleFactor)
    }

    private static func screen(containing point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
    }

    static var primaryScreenHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? 0
    }
}

struct ToastView: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .glassSurface(Capsule())
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
