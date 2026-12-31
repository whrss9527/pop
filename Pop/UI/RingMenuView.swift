import AppKit
import SwiftUI

@MainActor
final class RingViewModel: ObservableObject {
    struct Slot: Identifiable, Equatable {
        let id: Int
        let info: PluginInfo?
        var enabled: Bool
        var isOverflow = false
        var pendingPackage: String? = nil
        var customName: String? = nil

        /// 更多列表也保留等待更新的功能名称、图标和不可执行状态。
        var displayName: String { customName ?? info?.name ?? pendingPackage ?? String(localized: "空格子") }
        var displaySymbol: String { info?.symbol ?? (pendingPackage == nil ? "circle.dotted" : "arrow.clockwise") }
        var updateHint: String? {
            pendingPackage == nil ? nil : String(localized: "正在更新，联网后会自动重试")
        }
    }

    let configuredSlotIDs: [String?]
    private let keyLabels: [String]
    let appearance: RingAppearance
    private let baseGeometry: RingGeometry
    private let hapticFeedback: () -> Void
    /// 一次唤起只算一次；异步内容、返回圆盘都不改变位置和编号。
    private(set) var placement: RingPlacement?
    var geometry: RingGeometry { placement?.geometry ?? baseGeometry }
    var overflowID: Int { slots.count }
    // 布局冻结后只保存编号。悬停和方向键不用反复复制所有格子，内容更新仍读取最新状态。
    private(set) var visibleIDs: [Int]
    func visibleSlot(for id: Int) -> Slot {
        id == overflowID ? Slot(id: id, info: nil, enabled: true, isOverflow: true) : slots[id]
    }
    var visibleSlots: [Slot] { visibleIDs.map { visibleSlot(for: $0) } }
    func isOverflow(_ index: Int?) -> Bool { placement?.hasOverflow == true && index == overflowID }
    func displayIndex(for id: Int) -> Int? { visibleIDs.firstIndex(of: id) }

    func freezePlacement(anchor: CGPoint, safeFrame: CGRect, excludedFrames: [CGRect] = [], displayScale: CGFloat = 1,
                         preferredDisplayOrder: [Int]? = nil, appearance: RingAppearance? = nil) {
        guard placement == nil else { return }
        let layout = RingPlacement(slotCount: slots.count, anchor: anchor, safeFrame: safeFrame,
                                  excludedFrames: excludedFrames, displayScale: displayScale, preferredDisplayOrder: preferredDisplayOrder,
                                  appearance: (appearance ?? self.appearance).normalized)
        placement = layout
        guard !slots.isEmpty else { return }
        visibleIDs = layout.displayOrder.map {
            layout.hasOverflow && $0 == layout.visibleSlotCount - 1 ? overflowID : $0
        }
    }

    #if POP_UI_FIXTURE
    func setLoadingForFixture(_ loading: Bool) {
        if loading {
            content = nil
            overflowSelection = nil
            centerText = String(localized: "读取中…")
            isLoading = true
            slots = slots.map { slot in
                var slot = slot
                slot.enabled = false
                return slot
            }
        } else {
            update(content: ContentClassifier.classify(.text("Liquid glass")))
        }
    }
    #endif

    /// 「更多」即使在读取中也能打开。方向键、圆心指示和辅助功能共用同一可用状态。
    func canActivateSlot(_ id: Int) -> Bool {
        isOverflow(id) || selectablePlugin(at: id) != nil
    }

    func isSelectedAction(_ id: Int) -> Bool {
        hovered == id && canActivateSlot(id)
    }

    func keyHint(for id: Int) -> String? {
        guard keyLabels.indices.contains(id), selectablePlugin(at: id) != nil else { return nil }
        return keyLabels[id]
    }

    /// 让辅助功能分别读出名称和状态，保留完整别名，不把按键图标再读一遍。
    func slotValue(_ slot: Slot, key: String?) -> String {
        if slot.isOverflow { return "" }
        if let hint = slot.updateHint { return hint }
        guard let info = slot.info else { return "" }
        if isLoading { return String(localized: "读取中…") }
        if !slot.enabled { return Self.unavailableHint(for: info, content: content) }
        if let key { return String(localized: "按键 \(key)") }
        return ""
    }

    func nextVisibleSlot(by delta: Int) -> Int {
        let ids = visibleIDs
        guard !ids.isEmpty else { return 0 }
        let step = delta > 0 ? 1 : -1
        let start = hovered.flatMap { ids.firstIndex(of: $0) } ?? (step > 0 ? -1 : 0)
        let first = (start + step + ids.count) % ids.count
        // 读取中仍能浏览原来的位置。读取后优先停在可执行项或「更多」。
        guard !isLoading else { return ids[first] }
        var index = first
        for _ in ids.indices {
            let id = ids[index]
            if canActivateSlot(id) { return id }
            index = (index + step + ids.count) % ids.count
        }
        // 没有可用功能时仍可逐格查看圆心的原因提示。
        return ids[first]
    }

    @Published var overflowSelection: Int?

    func moveOverflowSelection(by delta: Int) {
        guard !isLoading, delta != 0, let selected = overflowSelection else { return }
        let step = delta > 0 ? 1 : -1
        var index = selected + step
        while slots.indices.contains(index) {
            if slots[index].enabled {
                overflowSelection = index
                return
            }
            index += step
        }
    }

    /// 圆盘和「更多」共用按键分派；只把原始格号交给调用者。
    func handleMenuKey(code: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags, isRepeat: Bool = false,
                       heldTrigger: TriggerModifier? = nil,
                       inOverflow: Bool, onSelect: (Int) -> Void, onBack: () -> Void) -> Bool {
        // 方向键自带 fn 和数字键盘标记。只有按住修饰键 + 右键唤起时允许保留该修饰键。
        var shortcut = modifiers.intersection([.command, .control, .option, .shift])
        if let heldTrigger {
            shortcut.remove(NSEvent.ModifierFlags(rawValue: UInt(heldTrigger.eventFlag.rawValue)))
        }
        guard shortcut.isEmpty, committed == nil else { return false }
        switch (inOverflow, code) {
        case (_, 36), (_, 76): // 回车、小键盘 Enter
            // 长按回车打开「更多」后，不能顺带执行列表第一项。
            guard !isRepeat else { return true }
            if let slot = inOverflow ? overflowSelection : hovered { onSelect(slot) }
        case (true, 123), (true, 51): // 左方向键、退格
            onBack()
        case (true, 126):
            moveOverflowSelection(by: -1)
        case (true, 125):
            moveOverflowSelection(by: 1)
        case (false, 123), (false, 126):
            setHovered(nextVisibleSlot(by: -1))
        case (false, 124), (false, 125):
            setHovered(nextVisibleSlot(by: 1))
        default:
            guard let index = RingKeySlot.index(characters: characters, keyCode: code) else { return false }
            if !isRepeat, slots.indices.contains(index) { onSelect(index) }
        }
        return true
    }

    @Published private(set) var slots: [Slot]
    @Published private(set) var hovered: Int? = nil
    /// 高亮所在的角度（度，SwiftUI 坐标系）。跨过 0° 时继续累加，滑到下一格时总是走近的那一边
    @Published private(set) var highlightAngle: Double = -90
    /// 高亮从无到有时换一个新的：新的高亮直接出现在目标格上，不会从上次离开的位置滑过来
    @Published private(set) var highlightID = 0
    /// 选中执行的那一格：圆盘收起前它会「按」一下
    @Published private(set) var committed: Int? = nil
    @Published private(set) var centerText: String
    @Published private(set) var isLoading: Bool
    /// 读到的内容（读取完之前是 nil），用来说明某一格为什么用不了
    private(set) var content: ClassifiedContent?

    /// 圆心显示的文字
    struct Center: Hashable {
        var title: String
        /// 第二行的小字：这一格为什么用不了
        var detail: String?
        /// 指着的是一个功能（不是读到的内容）
        var isFunction = false
        var enabled = true
    }

    init(layout: RingLayout, catalog: [PluginInfo], installed: Set<String>, content: ClassifiedContent?,
         showsKeyHints: Bool = false,
         hapticFeedback: @escaping () -> Void = {
             NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
         }) {
        let count = max(layout.slotCount, 1)
        configuredSlotIDs = layout.slots
        keyLabels = showsKeyHints ? RingKeySlot.keyLabels(slotCount: layout.slotCount) : []
        visibleIDs = Array(layout.slots.indices)
        appearance = layout.appearance.normalized
        self.hapticFeedback = hapticFeedback
        baseGeometry = RingGeometry(slotCount: count, outerRadius: RingGeometry.outerRadius(forSlotCount: count))
        slots = layout.slots.enumerated().map { index, pluginID in
            let info = pluginID.flatMap { id in installed.contains(id) ? catalog.first(where: { $0.id == id }) : nil }
            let pending = pluginID.flatMap { id in
                installed.contains(id) && info == nil ? PluginCatalog.all.first(where: { $0.functions.contains(id) })?.name : nil
            }
            return Slot(id: index, info: info, enabled: false, pendingPackage: pending,
                        customName: pluginID.flatMap { layout.customDisplayName(for: $0) })
        }
        centerText = String(localized: "读取中…")
        isLoading = true
        if let content {
            apply(content)
        }
    }

    func update(content: ClassifiedContent) {
        withAnimation(Motion.content) {
            apply(content)
        }
    }

    private func apply(_ content: ClassifiedContent) {
        slots = slots.map { slot in
            var slot = slot
            slot.enabled = slot.info?.canHandle(content) ?? false
            return slot
        }
        centerText = content.summary
        isLoading = false
        self.content = content
        if selectablePlugin(at: overflowSelection) == nil {
            overflowSelection = slots.first(where: \.enabled)?.id
        }
    }

    /// 指着一格时显示这一格的功能名（用不了时下面说明原因），指着空格子时说明是空的；没指着任何一格时显示读到的内容
    var center: Center {
        if isOverflow(hovered) { return Center(title: String(localized: "更多功能"), isFunction: true) }
        guard let hovered, slots.indices.contains(hovered) else { return Center(title: centerText) }
        let slot = slots[hovered]
        if slot.pendingPackage != nil {
            return Center(title: slot.displayName, detail: String(localized: "正在更新，联网后会自动重试"), isFunction: true, enabled: false)
        }
        guard let info = slot.info else {
            return Center(title: String(localized: "空格子"), detail: String(localized: "可以在设置里放上功能"), isFunction: true, enabled: false)
        }
        let hint = slot.enabled || isLoading ? nil : Self.unavailableHint(for: info, content: content)
        return Center(title: slot.displayName, detail: hint, isFunction: true, enabled: slot.enabled)
    }

    /// 这一格用不了时的简短说明：缺的是哪种内容，或者这次的内容不合适
    static func unavailableHint(for info: PluginInfo, content: ClassifiedContent?) -> String {
        let kinds = content?.kinds ?? []
        guard !info.accepts.isEmpty, info.accepts.isDisjoint(with: kinds) else { return String(localized: "当前内容用不了") }
        let order: [(ContentKind, String)] = [
            (.text, String(localized: "要先选中文字")), (.chineseText, String(localized: "要先选中文字")),
            (.foreignText, String(localized: "要先选中外文")), (.files, String(localized: "要先选中文件")),
            (.imageFile, String(localized: "要先选中图片文件")), (.image, String(localized: "要先选中图片")),
            (.url, String(localized: "要先选中链接")), (.email, String(localized: "要先选中邮箱")),
            (.json, String(localized: "要先选中JSON")), (.math, String(localized: "要先选中算式")),
            (.number, String(localized: "要先选中数字")), (.color, String(localized: "要先选中颜色值")),
            (.timestamp, String(localized: "要先选中时间戳")), (.dateTime, String(localized: "要先选中日期")),
            (.measurement, String(localized: "要先选中带单位的数")), (.word, String(localized: "要先选中一个词")),
        ]
        return order.first(where: { info.accepts.contains($0.0) })?.1 ?? String(localized: "要先选中内容")
    }

    /// offset 是指针相对圆心（或按下点）的偏移，y 轴向上；nil 表示不指向任何格子。
    func updateHover(offset: CGVector?) {
        let index = offset.flatMap { placement?.slot(at: $0) ?? (placement == nil ? geometry.slot(at: $0) : nil) }
        setHovered(index.flatMap { visibleIDs.indices.contains($0) ? visibleIDs[$0] : nil })
    }

    func setHovered(_ index: Int?) {
        guard index != hovered, committed == nil else { return }
        withAnimation(Motion.ringHover) {
            if let index, let position = displayIndex(for: index) {
                if hovered == nil {
                    highlightID += 1
                }
                highlightAngle = RingGeometry.continuousAngle(geometry.slotCenterDegrees(position), near: highlightAngle)
            }
            hovered = index
        }
        // 触控板上划过每一格轻轻震一下
        if let index, slots.indices.contains(index), slots[index].enabled {
            hapticFeedback()
        }
        if let index {
            announceForVoiceOver(index)
        }
    }

    /// 浮窗不会成为焦点窗口，VoiceOver 不会自己读格子；指向变化时直接读出功能名。
    private func announceForVoiceOver(_ index: Int) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        let text: String
        if isOverflow(index) {
            text = String(localized: "更多功能")
        } else if slots.indices.contains(index) {
            let slot = slots[index]
            let value = slotValue(slot, key: keyHint(for: index))
            if !value.isEmpty, !isLoading {
                text = String(localized: "\(slot.displayName)，\(value)")
            } else {
                text = slot.displayName
            }
        } else {
            return
        }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// 从结果或更多列表返回时复用原来的位置，只重置本次高亮和按下动画。
    func resetSelection() {
        committed = nil
        setHovered(nil)
    }

    /// 选中了这一格，马上就要执行
    func commit(_ index: Int) {
        guard slots.indices.contains(index) else { return }
        if hovered != index {
            setHovered(index)
        }
        withAnimation(Motion.ringCommit) {
            committed = index
        }
    }

    /// 异步插件执行期间浮窗可能仍在；在首次分派前锁定，返回圆盘后由 resetSelection 解锁。
    func commitPlugin(at index: Int) -> PluginInfo? {
        guard committed == nil, let info = selectablePlugin(at: index) else { return nil }
        commit(index)
        return info
    }

    /// 可以执行的格子（有插件、能处理当前内容、内容已读取完）
    func selectablePlugin(at index: Int?) -> PluginInfo? {
        guard !isLoading, let index, slots.indices.contains(index), slots[index].enabled else { return nil }
        return slots[index].info
    }

    /// 放了插件的格子（不管能不能处理当前内容）；空格子返回 nil
    func pluginSlot(_ index: Int?) -> Int? {
        guard let index, slots.indices.contains(index), slots[index].info != nil else { return nil }
        return index
    }
}

/// 功能以独立气泡展示，靠边时朝屏幕内排列。
struct RingMenuView: View {
    @ObservedObject var model: RingViewModel
    @ObservedObject var presentation: OverlayPresentation
    var reduceMotionOverride: Bool? = nil
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var reduceMotion: Bool {
        reduceMotionOverride ?? (systemReduceMotion && !Motion.ignoresReduceMotion)
    }

    private var isEdge: Bool { !model.geometry.isFullCircle }

    var body: some View {
        let geometry = model.geometry
        let size = geometry.diameter
        let phase = presentation.phase
        let placement = model.placement
        let canvas = placement?.frame.size ?? CGSize(width: size + OverlayController.ringPadding * 2,
                                                     height: size + OverlayController.ringPadding * 2)
        let origin = placement.map { CGPoint(x: $0.anchor.x - $0.frame.minX, y: $0.frame.maxY - $0.anchor.y) }
            ?? CGPoint(x: canvas.width / 2, y: canvas.height / 2)
        ZStack(alignment: .topLeading) {
            Color.clear
            ZStack {
                ForEach(model.visibleIDs, id: \.self) { id in
                    slotView(model.visibleSlot(for: id), phase: phase)
                }
                if hubHasRoom {
                    hub(phase: phase)
                }
            }
            .frame(width: size, height: size)
            .modifier(RingGlassContainer())
            .position(origin)

            if let placement, let cancel = compactCancelFrame {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(RingPalette(isDark: colorScheme == .dark).primary)
                    .frame(width: cancel.width, height: cancel.height)
                    .modifier(RingSurfaceModifier(shape: Circle()))
                    .position(x: cancel.midX - placement.frame.minX, y: placement.frame.maxY - cancel.midY)
                    .opacity(phase == .shown ? 1 : 0)
                    .animation(Motion.content, value: phase)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }

            if let placement, let status = placement.statusFrame {
                edgeStatus(phase: phase)
                    .frame(width: status.width, height: status.height)
                    .position(x: status.midX - placement.frame.minX, y: placement.frame.maxY - status.midY)
            }
        }
        .frame(width: canvas.width, height: canvas.height)
        .clipped()
    }

    private func slotView(_ slot: RingViewModel.Slot, phase: OverlayPresentation.Phase) -> some View {
        let position = model.displayIndex(for: slot.id) ?? 0
        let offset = model.geometry.slotCenterOffset(position)
        let reach = slotReach(phase)
        let appearance = model.placement?.appearance ?? model.appearance
        let metrics = RingButtonMetrics(slotCount: model.slots.count, appearance: appearance)
        let name = slot.isOverflow ? String(localized: "更多功能") : slot.displayName
        let key = model.keyHint(for: slot.id)
        let value = model.slotValue(slot, key: key)
        return RingSlotLabel(slot: slot, isHovered: model.hovered == slot.id, committed: model.committed,
                             isLoading: model.isLoading, reduceMotion: reduceMotion,
                             metrics: metrics, appearance: appearance,
                             content: RingLabelContentLayout(metrics: metrics, appearance: appearance, slotCount: model.slots.count),
                             keyHint: key)
            .help(value.isEmpty ? name : name + "\n" + value)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(name))
            .accessibilityValue(Text(value))
            .accessibilityAddTraits(.isButton)
            .accessibilityAddTraits(model.isSelectedAction(slot.id) ? .isSelected : [])
            .disabled(!model.canActivateSlot(slot.id))
            .scaleEffect(reduceMotion || phase != .entering ? 1 : 0.72)
            .opacity(phase == .shown ? 1 : 0)
            .offset(x: offset.dx * reach, y: -offset.dy * reach)
            .animation(phase == .shown ? Motion.ringOpen.delay(reduceMotion ? 0 : min(Double(position) * Motion.slotStagger, Motion.seconds(0.045)))
                                       : Motion.exit,
                       value: phase)
    }

    private var hubHasRoom: Bool {
        guard let placement = model.placement else { return true }
        return placement.hubFrame != nil
    }

    /// 边缘圆心放不下时，在原取消死区内保留可见的关闭标记，不挪动手势原点。
    private var compactCancelFrame: CGRect? {
        guard let placement = model.placement, placement.hubFrame == nil else { return nil }
        let radius: CGFloat = 12
        let margin = RingButtonMetrics.shadowMargin
        let bounds = placement.safeFrame.insetBy(dx: radius + margin, dy: radius + margin)
        guard bounds.width >= 0, bounds.height >= 0 else { return nil }
        func clamped(_ point: CGPoint) -> CGPoint {
            CGPoint(x: min(max(point.x, bounds.minX), bounds.maxX),
                    y: min(max(point.y, bounds.minY), bounds.maxY))
        }
        var candidates = [clamped(placement.anchor)]
        for excluded in placement.excludedFrames {
            candidates += [clamped(CGPoint(x: excluded.minX - radius - margin, y: placement.anchor.y)),
                           clamped(CGPoint(x: excluded.maxX + radius + margin, y: placement.anchor.y)),
                           clamped(CGPoint(x: placement.anchor.x, y: excluded.minY - radius - margin))]
        }
        return candidates.sorted {
            hypot($0.x - placement.anchor.x, $0.y - placement.anchor.y) <
                hypot($1.x - placement.anchor.x, $1.y - placement.anchor.y)
        }.compactMap { center -> CGRect? in
            guard hypot(center.x - placement.anchor.x, center.y - placement.anchor.y) + radius < model.geometry.innerRadius else { return nil }
            let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            let envelope = rect.insetBy(dx: -margin, dy: -margin)
            guard placement.safeFrame.contains(envelope), placement.frame.contains(envelope),
                  !placement.excludedFrames.contains(where: { $0.intersects(envelope) }) else { return nil }
            return rect
        }.first
    }

    private func hub(phase: OverlayPresentation.Phase) -> some View {
        let diameter = model.geometry.innerRadius * 2 - 4
        return ZStack {
            if let hovered = model.hovered {
                // 圆心边上的小点指着当前的格子，跟着高亮一起转
                let enabled = model.canActivateSlot(hovered)
                PolarDot(angle: model.highlightAngle, distance: diameter / 2 - 6, radius: 2.5)
                    .fill(enabled ? Color.accentColor : Color.primary.opacity(0.4))
                    .id(model.highlightID)
                    .animation(reduceMotion ? nil : Motion.ringHover, value: model.highlightAngle)
                    .transition(.opacity)
            }
            // 实际空间容纳圆心时保留同一套内容提示。
            if hubHasRoom {
                ZStack {
                    if model.isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .tint(SystemGlass.isEnabled ? Color.primary : RingPalette(isDark: colorScheme == .dark).foreground)
                            .transition(.opacity)
                    } else {
                        centerLabel(model.center)
                            .frame(width: diameter - 10)
                            .transition(.opacity)
                    }
                }
                .animation(Motion.content, value: model.isLoading)
                .animation(Motion.content, value: model.center)
            }
        }
        .frame(width: diameter, height: diameter)
        .modifier(RingSurfaceModifier(shape: Circle()))
        .scaleEffect(reduceMotion || phase != .entering ? 1 : 0.88)
        .opacity(phase == .shown ? 1 : 0)
        .animation(phase == .shown ? Motion.ringOpen : Motion.exit, value: phase)
    }

    /// 靠边时把说明从被裁切的圆心移到弧带内侧，读取和不可用原因仍能看见。
    private func edgeStatus(phase: OverlayPresentation.Phase) -> some View {
        let palette = RingPalette(isDark: colorScheme == .dark)
        return VStack(spacing: 2) {
            if model.isLoading {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("读取中…").font(.system(size: 10, weight: .medium))
                        .foregroundStyle(palette.muted)
                }
            } else {
                centerLabel(model.center)
                if model.center.detail == nil {
                    Text("关闭（Esc）")
                        .font(.system(size: 9))
                        .foregroundStyle(palette.muted)
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(RingSurfaceModifier(shape: RoundedRectangle(cornerRadius: 10, style: .continuous)))
        .opacity(phase == .shown ? 1 : 0)
        .animation(Motion.content, value: model.isLoading)
        .animation(Motion.content, value: model.center)
        .animation(phase == .shown ? Motion.ringOpen : Motion.exit, value: phase)
        .accessibilityElement(children: .combine)
        .allowsHitTesting(false)
    }

    /// 圆心保留功能名称与不可用原因。
    private func centerLabel(_ center: RingViewModel.Center) -> some View {
        let palette = RingPalette(isDark: colorScheme == .dark)
        let tint = center.enabled ? palette.primary : palette.muted
        let size: CGFloat = center.isFunction ? (isEdge ? 12 : 11) : (isEdge ? 11 : 10)
        let weight: Font.Weight = center.isFunction ? .semibold : .medium
        return VStack(spacing: 2) {
            Text(center.title)
                .font(.system(size: size, weight: weight))
                .foregroundStyle(tint)
                .lineLimit(isEdge ? 1 : 2)
            if let detail = center.detail {
                Text(detail)
                    .font(.system(size: 9))
                    .foregroundStyle(palette.muted)
                    .lineLimit(isEdge ? 1 : 2)
            }
        }
        .multilineTextAlignment(.center)
    }

    /// 靠边时只做短距离展开，保持气泡处于可见区域。
    private func slotReach(_ phase: OverlayPresentation.Phase) -> CGFloat {
        guard !reduceMotion else { return 1 }
        switch phase {
        case .entering: return isEdge ? 0.94 : 0.6
        case .shown: return 1
        case .leaving: return isEdge ? 1.015 : 1.04
        }
    }
}

/// 离中心 distance、角度 angle（度，SwiftUI 坐标系）处的一个圆。角度可以动画，圆会沿着圆周移动。
struct PolarDot: Shape {
    var angle: Double
    var distance: CGFloat
    var radius: CGFloat

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let radians = CGFloat(angle) * .pi / 180
        let center = CGPoint(x: rect.midX + cos(radians) * distance, y: rect.midY + sin(radians) * distance)
        return Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }
}

struct RingPalette {
    let isDark: Bool
    static let surfaceOpacity = 0.86
    static let mutedOpacity = 0.8
    static let hoverOpacity = 0.1
    static let commitOpacity = 0.14
    static let unavailableHoverOpacity = 0.06
    var surfaceLevel: Double { isDark ? 0.13 : 0.97 }
    var foregroundLevel: Double { isDark ? 0.96 : 0.08 }
    var surface: Color { Color(white: surfaceLevel) }
    var foreground: Color { Color(white: foregroundLevel) }

    /// 系统玻璃上用分层颜色，由玻璃决定明暗；其他情况按外观固定深浅。
    var primary: AnyShapeStyle { SystemGlass.isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(foreground) }
    var muted: AnyShapeStyle {
        SystemGlass.isEnabled ? AnyShapeStyle(.secondary) : AnyShapeStyle(foreground.opacity(Self.mutedOpacity))
    }
    var unavailable: AnyShapeStyle {
        SystemGlass.isEnabled ? AnyShapeStyle(.tertiary) : AnyShapeStyle(foreground.opacity(Self.mutedOpacity))
    }
}

/// 让圆盘里的玻璃一起取样、一起变形。
private struct RingGlassContainer: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *), SystemGlass.isEnabled {
            GlassEffectContainer(spacing: 0) { content }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

private struct RingBackdropBlendingKey: EnvironmentKey {
    static let defaultValue: NSVisualEffectView.BlendingMode = .behindWindow
}

extension EnvironmentValues {
    var ringBackdropBlending: NSVisualEffectView.BlendingMode {
        get { self[RingBackdropBlendingKey.self] }
        set { self[RingBackdropBlendingKey.self] = newValue }
    }
}

/// macOS 26 上用系统玻璃包住内容；其他情况在内容后面铺模糊底。
/// 文字和图标必须在 glassEffect 的内容里，放在玻璃旁边的同级视图不会跟着玻璃调整明暗。
private struct RingSurfaceModifier<Surface: InsettableShape>: ViewModifier {
    let shape: Surface
    var glassTint: Color? = nil

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *), SystemGlass.isEnabled {
            content.glassEffect(glassTint.map { Glass.regular.tint($0) } ?? .regular, in: shape)
                .modifier(GlassRim(shape: shape, shadowRadius: 4))
        } else {
            content.background { RingSurface(shape: shape) }
        }
        #else
        content.background { RingSurface(shape: shape) }
        #endif
    }
}

/// 更早的系统上圆盘的模糊底。
private struct RingSurface<Surface: InsettableShape>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.ringBackdropBlending) private var blendingMode
    let shape: Surface
    var tintOpacity: Double = RingPalette.surfaceOpacity

    var body: some View {
        let palette = RingPalette(isDark: colorScheme == .dark)
        return ZStack {
            VisualEffectBackground(material: .hudWindow, blendingMode: blendingMode)
            palette.surface.opacity(tintOpacity)
        }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(colorScheme == .dark ? 0.16 : 0.55), palette.foreground.opacity(0.08)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.75)
            }
            .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
    }
}

/// 与标签实际排版共用的内容范围；圆形把文字和图标留在内接正方形内。
struct RingLabelContentLayout: Equatable {
    let contentSize: CGSize
    let glyphSize: CGFloat
    let glyphHeight: CGFloat
    let captionSize: CGFloat
    let captionHeight: CGFloat
    let spacing: CGFloat

    /// 键帽与图标共用同一行，悬停放大时也不越过圆形按钮的内接正方形。
    var keySide: CGFloat { min(glyphHeight, max(11, glyphSize * 0.9)) }
    var keyedGlyphWidth: CGFloat { min(glyphSize * 1.2, (contentSize.width - keySide - 2) / 1.06) }

    init(metrics: RingButtonMetrics, appearance: RingAppearance, slotCount: Int) {
        let scale = CGFloat(appearance.normalized.scale)
        let dense = RingButtonMetrics(slotCount: slotCount).bodySize.width < 48
        let circle = appearance.shape == .circle
        let inset = circle ? CGFloat.zero : 4 * scale
        let side = min(metrics.bodySize.width, metrics.bodySize.height) / sqrt(2)
        contentSize = circle ? CGSize(width: side, height: side)
            : CGSize(width: max(1, metrics.bodySize.width - inset * 2),
                     height: max(1, metrics.bodySize.height - inset * 2))
        captionSize = max(9, (dense ? 9 : 10) * scale)
        captionHeight = ceil(captionSize * 1.3)
        spacing = max(1.5, 3 * scale)
        glyphHeight = min((dense ? 20 : 24) * scale, max(9, contentSize.height - captionHeight - spacing))
        glyphSize = min((dense ? 16 : 18) * scale, max(9, glyphHeight * 0.8))
    }
}

private struct RingSlotLabel: View {
    @Environment(\.colorScheme) private var colorScheme
    let slot: RingViewModel.Slot
    let isHovered: Bool
    let committed: Int?
    let isLoading: Bool
    let reduceMotion: Bool
    let metrics: RingButtonMetrics
    let appearance: RingAppearance
    let content: RingLabelContentLayout
    var keyHint: String? = nil

    var body: some View {
        let isCommitted = committed == slot.id
        let active = (isHovered && slot.enabled) || isCommitted
        let dimmed = committed != nil && !isCommitted
        let palette = RingPalette(isDark: colorScheme == .dark)
        let foregroundOpacity = (isLoading && !slot.isOverflow) || !slot.enabled || dimmed ? RingPalette.mutedOpacity : 1
        let unavailable = !slot.enabled && !isLoading && !slot.isOverflow && slot.pendingPackage == nil
        let foreground = unavailable ? palette.unavailable : (foregroundOpacity < 1 ? palette.muted : palette.primary)
        let tint = slot.enabled ? Color.accentColor : palette.foreground
        let label = VStack(spacing: content.spacing) {
            if slot.isOverflow {
                glyph("ellipsis", active: active, isCommitted: isCommitted)
                caption(String(localized: "更多"))
            } else if let info = slot.info {
                glyph(info.symbol, active: active, isCommitted: isCommitted)
                caption(slot.displayName)
            } else if slot.pendingPackage != nil {
                glyph("arrow.clockwise", active: false, isCommitted: false)
                caption(slot.customName ?? String(localized: "正在更新"))
            } else {
                Circle().fill(foreground)
                    .frame(width: 4, height: 4)
            }
        }
        .frame(width: content.contentSize.width, height: content.contentSize.height)
        .frame(width: metrics.bodySize.width, height: metrics.bodySize.height)
        .foregroundStyle(foreground)
        return surfaced(label, tint: tint, active: active, isCommitted: isCommitted)
        .scaleEffect(reduceMotion ? 1 : (isCommitted ? 0.92 : 1))
        .animation(Motion.ringHover, value: active)
        .animation(Motion.ringCommit, value: isCommitted)
        .animation(Motion.content, value: slot.enabled)
        .animation(Motion.content, value: isLoading)
    }

    @ViewBuilder
    private func surfaced<Label: View>(_ label: Label, tint: Color, active: Bool, isCommitted: Bool) -> some View {
        switch appearance.shape {
        case .roundedRectangle:
            decorated(label, RoundedRectangle(cornerRadius: metrics.cornerRadius, style: .circular), tint: tint,
                      active: active, isCommitted: isCommitted)
        case .circle:
            decorated(label, Circle(), tint: tint, active: active, isCommitted: isCommitted)
        case .square:
            decorated(label, Rectangle(), tint: tint, active: active, isCommitted: isCommitted)
        }
    }

    @ViewBuilder
    private func decorated<Label: View, Surface: InsettableShape>(_ label: Label, _ shape: Surface, tint: Color,
                                                                 active: Bool, isCommitted: Bool) -> some View {
        if SystemGlass.isEnabled {
            label.modifier(RingSurfaceModifier(shape: shape,
                                               glassTint: active ? Color.accentColor.opacity(isCommitted ? 0.55 : 0.3) : nil))
        } else {
            label.background { legacyDecorated(shape, tint: tint, active: active, isCommitted: isCommitted) }
        }
    }

    private func legacyDecorated<Surface: InsettableShape>(_ shape: Surface, tint: Color, active: Bool,
                                                          isCommitted: Bool) -> some View {
        RingSurface(shape: shape)
            .overlay {
                shape.fill(tint.opacity(active ? (isCommitted ? RingPalette.commitOpacity : RingPalette.hoverOpacity)
                                               : (isHovered ? RingPalette.unavailableHoverOpacity : 0)))
            }
            .overlay {
                shape.strokeBorder(tint.opacity(active ? 0.55 : (isHovered ? 0.22 : 0)), lineWidth: 1)
            }
    }

    private func caption(_ name: String) -> some View {
        Text(name)
            .font(.system(size: content.captionSize, weight: .medium))
            .lineLimit(1)
            .minimumScaleFactor(9 / content.captionSize)
            .truncationMode(.tail)
            .allowsTightening(true)
            .frame(maxWidth: .infinity)
            .frame(height: content.captionHeight)
    }

    @ViewBuilder
    private func glyph(_ symbol: String, active: Bool, isCommitted: Bool) -> some View {
        let icon = Image(systemName: symbol)
        let scale: CGFloat = reduceMotion ? 1 : (active && !isCommitted ? 1.06 : 1)
        if let keyHint {
            let side = content.keySide
            HStack(spacing: 2) {
                icon.resizable().symbolRenderingMode(.monochrome).scaledToFit()
                    .frame(width: content.keyedGlyphWidth, height: content.glyphSize)
                    .scaleEffect(scale)
                Text(verbatim: keyHint)
                    .font(.system(size: max(9, side * 0.76), weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: side, height: side)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 3))
            }
            .frame(height: content.glyphHeight)
        } else {
            icon.symbolRenderingMode(.monochrome)
                .font(.system(size: content.glyphSize, weight: .regular))
                .frame(height: content.glyphHeight)
                .scaleEffect(scale)
        }
    }
}

/// 设置中按真实点尺寸展示单个入口；只复用生产标签，不创建模型或触发反馈。
struct RingButtonAppearancePreview: View {
    let appearance: RingAppearance
    let slotCount: Int
    let name: String
    let symbol: String

    var body: some View {
        let appearance = appearance.normalized
        let metrics = RingButtonMetrics(slotCount: slotCount, appearance: appearance)
        let info = PluginInfo(id: "ring-appearance-preview", name: name, symbol: symbol, summary: "", accepts: [])
        let slot = RingViewModel.Slot(id: 0, info: info, enabled: true)
        RingSlotLabel(slot: slot, isHovered: false, committed: nil, isLoading: false, reduceMotion: true,
                      metrics: metrics, appearance: appearance,
                      content: RingLabelContentLayout(metrics: metrics, appearance: appearance, slotCount: slotCount))
            .padding(RingButtonMetrics.shadowMargin)
            .environment(\.ringBackdropBlending, .withinWindow)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text(name))
    }
}

/// 空间不够时保留所有原格子及编号，读取内容只更新可用状态，不重排。
struct RingOverflowView: View {
    @ObservedObject var model: RingViewModel
    let onSelect: (Int) -> Void
    let onBack: () -> Void
    let onCancel: () -> Void
    let maxHeight: CGFloat

    @State private var keyLabels: [Int: String] = [:]

    private func row(_ slot: RingViewModel.Slot) -> some View {
        let selected = model.overflowSelection == slot.id
        let available = !model.isLoading && slot.enabled
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return Button { onSelect(slot.id) } label: {
            HStack(spacing: 9) {
                Text("\(slot.id + 1)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 18, alignment: .trailing)
                Image(systemName: slot.displaySymbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(selected ? Color.accentColor : Color.primary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(slot.displayName)
                        .fontWeight(selected ? .medium : .regular)
                        .lineLimit(2)
                    if let hint = slot.updateHint {
                        Text(hint).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    } else if model.isLoading {
                        Text("读取中…").font(.caption).foregroundStyle(.secondary)
                    } else if let info = slot.info, !slot.enabled {
                        Text(RingViewModel.unavailableHint(for: info, content: model.content))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if available {
                    if selected {
                        Image(systemName: "return").foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                    if let key = keyLabels[slot.id] {
                        Text(verbatim: key)
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .frame(minWidth: 20, minHeight: 19)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .background(selected ? Color.accentColor.opacity(0.14) : .clear, in: shape)
            .overlay { if selected { shape.strokeBorder(Color.accentColor.opacity(0.52), lineWidth: 1) } }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(slot.displayName))
        .accessibilityValue(Text(model.slotValue(slot, key: keyLabels[slot.id] ?? String(slot.id + 1))))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(!available)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: onBack) { Label("返回圆盘", systemImage: "chevron.left") }
                Spacer()
                Button(action: onCancel) { Image(systemName: "xmark") }
                    .accessibilityLabel(Text("关闭"))
            }
            .buttonStyle(.plain)
            .padding(14)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(model.slots) { slot in
                            row(slot).id(slot.id)
                        }
                    }
                    .padding(6)
                }
                .frame(height: min(CGFloat(model.slots.count) * 46 + 12, max(44, maxHeight - 70)))
                .onChange(of: model.overflowSelection, initial: true) { _, selected in
                    if let selected { proxy.scrollTo(selected, anchor: .center) }
                }
            }
        }
        .frame(width: 292)
        .onAppear { keyLabels = RingKeySlot.alternateKeyLabels() }
        .glassSurface(RoundedRectangle(cornerRadius: 16))
        .padding(10)
    }
}
