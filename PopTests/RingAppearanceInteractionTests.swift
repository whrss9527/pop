import AppKit
import XCTest
@testable import Pop

@MainActor
final class RingAppearanceInteractionTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private var catalog: [PluginInfo] {
        (0..<8).map { PluginInfo(id: "appearance-\($0)", name: "原名称\($0)", symbol: "star", summary: "", accepts: []) }
    }

    private func model(_ layout: RingLayout, content: ClassifiedContent? = .empty) -> RingViewModel {
        RingViewModel(layout: layout, catalog: catalog, installed: Set(catalog.map(\.id)), content: content,
                      hapticFeedback: {})
    }

    private func layout(_ appearance: RingAppearance = .default, alias: String = "我的功能") -> RingLayout {
        RingLayout(slots: catalog.map { Optional($0.id) }, appearance: appearance, customNames: ["appearance-0": alias])
    }

    func testMenuKeysIgnoreShortcutsButAllowNumpadAndArrowFlags() {
        for overflow in [false, true] {
            let ring = model(layout())
            ring.setHovered(0)
            var actions = [Int]()
            var backs = 0
            func key(_ code: UInt16, _ characters: String?, _ flags: NSEvent.ModifierFlags) -> Bool {
                ring.handleMenuKey(code: code, characters: characters, modifiers: flags, inOverflow: overflow,
                                   onSelect: { actions.append($0) }, onBack: { backs += 1 })
            }
            for flag in [NSEvent.ModifierFlags.command, .option, .control, .shift, [.control, .command]] {
                XCTAssertFalse(key(18, "1", flag))
                XCTAssertFalse(key(36, nil, flag))
                XCTAssertFalse(key(123, nil, flag))
            }
            XCTAssertTrue(actions.isEmpty)
            XCTAssertEqual(backs, 0)
            XCTAssertEqual(ring.hovered, 0)
            XCTAssertTrue(key(125, nil, [.function, .numericPad]))
            XCTAssertTrue(key(76, nil, .numericPad))
            XCTAssertTrue(key(83, "1", [.capsLock, .numericPad]))
            XCTAssertEqual(actions, [1, 0])
            XCTAssertTrue(key(123, nil, .function))
            XCTAssertEqual(key(51, nil, []), overflow)
            XCTAssertEqual(backs, overflow ? 2 : 0)
            XCTAssertEqual(ring.hovered, 0)
        }
    }

    func testOverflowKeyLabelsMatchActualShortcutPositions() {
        let fallback = RingKeySlot.alternateKeyLabels { _ in nil }
        XCTAssertEqual(fallback, [9: "0", 10: "-", 11: "="])
        XCTAssertEqual(RingKeySlot.index(characters: fallback[9], keyCode: 29), 9)
        let localized = RingKeySlot.alternateKeyLabels { [27: ")", 24: "+"][$0] }
        XCTAssertEqual(localized, [9: "0", 10: ")", 11: "+"])
        for (slot, key) in [(10, UInt16(27)), (11, UInt16(24))] {
            XCTAssertEqual(RingKeySlot.index(characters: localized[slot], keyCode: key), slot)
        }
    }

    func testRingKeyHintsMatchDispatchAndUseTheCurrentKeyboardLayout() {
        let labels = RingKeySlot.keyLabels(slotCount: 12) { [27: ")", 24: "+"][$0] }
        XCTAssertEqual(labels, ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0", ")", "+"])
        for (id, label) in labels.enumerated() {
            let code: UInt16 = id == 10 ? 27 : (id == 11 ? 24 : 0)
            XCTAssertEqual(RingKeySlot.index(characters: label, keyCode: code), id)
        }
        let ten = RingKeySlot.keyLabels(slotCount: 10) { _ in
            XCTFail("10 格不需要读取 0 右侧两键的键位")
            return nil
        }
        XCTAssertEqual(ten, Array(labels.prefix(10)))
    }

    func testKeyHintsUseOriginalSlotIDsAndOnlyAdvertiseAvailableActions() {
        let text = PluginInfo(id: "text", name: "文本", symbol: "textformat", summary: "", accepts: [.text])
        let layout = RingLayout(slots: [nil, catalog[1].id, text.id, nil], customNames: [text.id: "我的文字工具"])
        XCTAssertNil(model(layout).keyHint(for: 1), "鼠标唤起和设置预览不显示键帽")
        let ring = RingViewModel(layout: layout, catalog: catalog + [text], installed: [catalog[1].id, text.id],
                                 content: nil, showsKeyHints: true, hapticFeedback: {})
        XCTAssertNil(ring.keyHint(for: 1))
        ring.update(content: .empty)
        XCTAssertNil(ring.keyHint(for: 0))
        XCTAssertEqual(ring.keyHint(for: 1), "2")
        XCTAssertNil(ring.keyHint(for: 2))
        XCTAssertEqual(ring.slotValue(ring.slots[2], key: nil), "要先选中文字")
        ring.freezePlacement(anchor: .zero, safeFrame: CGRect(x: 0, y: 0, width: 130, height: 120))
        XCTAssertTrue(ring.isOverflow(ring.overflowID))
        XCTAssertNil(ring.keyHint(for: ring.overflowID))
        ring.update(content: ContentClassifier.classify(.text("hello")))
        ring.resetSelection()
        XCTAssertEqual(ring.slots[2].displayName, "我的文字工具")
        XCTAssertEqual(ring.slotValue(ring.slots[2], key: ring.keyHint(for: 2)), "按键 3")
    }

    func testLastTwoHardwareKeysStayAvailableInRingAndMore() {
        let ring = model(RingLayout(slots: Array(repeating: catalog[0].id, count: 12)))
        for overflow in [false, true] {
            var selected = [Int]()
            func press(_ code: UInt16, _ characters: String?, _ modifiers: NSEvent.ModifierFlags = []) -> Bool {
                ring.handleMenuKey(code: code, characters: characters, modifiers: modifiers,
                                   inOverflow: overflow, onSelect: { selected.append($0) },
                                   onBack: { XCTFail() })
            }
            XCTAssertTrue(press(27, ")"), "换键盘布局后仍按键位选第十一格")
            XCTAssertTrue(press(24, "="))
            XCTAssertFalse(press(27, "-", .command))
            XCTAssertFalse(press(24, "=", .command))
            XCTAssertEqual(selected, [10, 11])
        }
    }

    func testMenuKeyRepeatsCannotRunTheFirstOverflowActionOrSwitchSlots() throws {
        let ring = model(RingLayout(slots: Array(repeating: catalog[0].id, count: 12)))
        ring.freezePlacement(anchor: .zero, safeFrame: CGRect(x: 0, y: 0, width: 180, height: 160))
        XCTAssertTrue(try XCTUnwrap(ring.placement).hasOverflow)
        ring.setHovered(ring.overflowID)
        var actions = [Int]()
        func key(_ code: UInt16, _ characters: String? = nil, repeatKey: Bool = false, overflow: Bool = false,
                 modifiers: NSEvent.ModifierFlags = [], held: TriggerModifier? = nil) -> Bool {
            ring.handleMenuKey(code: code, characters: characters, modifiers: modifiers, isRepeat: repeatKey,
                               heldTrigger: held, inOverflow: overflow,
                               onSelect: { actions.append($0) }, onBack: { XCTFail() })
        }
        XCTAssertTrue(key(36))
        XCTAssertTrue(key(36, repeatKey: true, overflow: true))
        XCTAssertTrue(key(29, "0", repeatKey: true, overflow: true))
        XCTAssertTrue(key(125, repeatKey: true, overflow: true))
        XCTAssertEqual(ring.overflowSelection, 1, "仍允许按住方向键连续移动")
        XCTAssertEqual(actions, [ring.overflowID])
        XCTAssertTrue(key(29, "0", overflow: true))
        XCTAssertTrue(key(29, "0"))
        XCTAssertTrue(key(18, "1", modifiers: .option, held: .option))
        XCTAssertFalse(key(18, "1", modifiers: [.option, .command], held: .option))
        XCTAssertEqual(actions, [ring.overflowID, 9, 9, 0])
    }

    func testCommittedMenuCannotDispatchAnotherPluginUntilReset() {
        for overflow in [false, true] {
            let ring = model(layout())
            ring.setHovered(0)
            var actions = [String]()
            func key(_ code: UInt16, _ characters: String? = nil) {
                _ = ring.handleMenuKey(code: code, characters: characters, modifiers: [], inOverflow: overflow,
                                       onSelect: { if let plugin = ring.commitPlugin(at: $0) { actions.append(plugin.id) } },
                                       onBack: { XCTFail("执行期间不能再返回圆盘") })
            }
            key(36)
            key(36)
            key(19, "2")
            key(123)
            XCTAssertEqual(actions, ["appearance-0"])
            XCTAssertNil(ring.commitPlugin(at: 1))
            XCTAssertEqual(ring.committed, 0)
            ring.resetSelection()
            key(19, "2")
            XCTAssertEqual(actions, ["appearance-0", "appearance-1"])
        }
    }

    func testRingActionStateTracksLoadingSelectionAndMore() throws {
        let ring = model(RingLayout(slots: [nil, "appearance-1", "appearance-2", nil]), content: nil)
        ring.setHovered(1)
        XCTAssertFalse(ring.canActivateSlot(1))
        XCTAssertFalse(ring.isSelectedAction(1))
        ring.update(content: .empty)
        XCTAssertFalse(ring.canActivateSlot(0))
        XCTAssertTrue(ring.isSelectedAction(1))
        ring.setHovered(ring.nextVisibleSlot(by: 1))
        XCTAssertFalse(ring.isSelectedAction(1))
        XCTAssertTrue(ring.isSelectedAction(2))
        ring.resetSelection()
        XCTAssertFalse(ring.isSelectedAction(2))

        let compact = model(layout(), content: nil)
        compact.freezePlacement(anchor: .zero, safeFrame: CGRect(x: 0, y: 0, width: 180, height: 160))
        XCTAssertTrue(try XCTUnwrap(compact.placement).hasOverflow)
        compact.setHovered(compact.overflowID)
        XCTAssertTrue(compact.canActivateSlot(compact.overflowID))
        XCTAssertTrue(compact.isSelectedAction(compact.overflowID))
    }

    func testRingArrowsSkipUnavailableSlotsInBothDirectionsAfterLoading() {
        let text = PluginInfo(id: "text", name: "文本", symbol: "textformat", summary: "", accepts: [.text])
        let ring = RingViewModel(layout: RingLayout(slots: [nil, catalog[1].id, text.id, catalog[3].id, nil]),
                                 catalog: catalog + [text], installed: [catalog[1].id, text.id, catalog[3].id],
                                 content: nil, hapticFeedback: {})
        XCTAssertEqual(ring.nextVisibleSlot(by: 1), 0, "读取时仍可浏览所有格子")
        ring.update(content: .empty)
        XCTAssertEqual(ring.nextVisibleSlot(by: 1), 1)
        XCTAssertEqual(ring.nextVisibleSlot(by: -1), 3)
        ring.setHovered(1)
        XCTAssertEqual(ring.nextVisibleSlot(by: 1), 3)
        XCTAssertEqual(ring.nextVisibleSlot(by: -1), 3)
        ring.update(content: ContentClassifier.classify(.text("hello")))
        XCTAssertEqual(ring.nextVisibleSlot(by: 1), 2)
        ring.setHovered(3)
        XCTAssertEqual(ring.nextVisibleSlot(by: -1), 2)
        XCTAssertEqual(ring.nextVisibleSlot(by: 1), 1)
    }

    func testRingArrowsKeepMoreReachableAndStillExplainFullyDisabledMenus() throws {
        let ring = model(RingLayout(slots: Array(repeating: nil, count: 8)))
        XCTAssertEqual(ring.nextVisibleSlot(by: 1), 0)
        XCTAssertEqual(ring.nextVisibleSlot(by: -1), 7)
        ring.freezePlacement(anchor: .zero, safeFrame: CGRect(x: 0, y: 0, width: 320, height: 240))
        XCTAssertTrue(try XCTUnwrap(ring.placement).hasOverflow)
        XCTAssertGreaterThan(ring.visibleSlots.count, 1)
        for delta in [1, -1] {
            XCTAssertEqual(ring.nextVisibleSlot(by: delta), ring.overflowID)
            ring.setHovered(ring.overflowID)
            XCTAssertEqual(ring.nextVisibleSlot(by: delta), ring.overflowID)
        }
    }

    func testOverflowStartsOnAnExecutableActionWhenContentArrives() throws {
        let text = PluginInfo(id: "text", name: "文本", symbol: "textformat", summary: "", accepts: [.text])
        let action = catalog[1]
        let ring = RingViewModel(layout: RingLayout(slots: [text.id, nil, action.id, nil]),
                                 catalog: [text, action], installed: [text.id, action.id], content: nil,
                                 hapticFeedback: {})
        ring.freezePlacement(anchor: .zero, safeFrame: CGRect(x: 0, y: 0, width: 130, height: 120))
        XCTAssertTrue(try XCTUnwrap(ring.placement).hasOverflow)
        XCTAssertNil(ring.selectablePlugin(at: ring.overflowSelection))
        ring.update(content: .empty)
        XCTAssertEqual(ring.selectablePlugin(at: ring.overflowSelection)?.id, action.id)
        ring.update(content: ContentClassifier.classify(.text("hello")))
        XCTAssertEqual(ring.overflowSelection, 2, "内容更新后仍保留原来可用的选择")
    }

    func testOverflowArrowsSkipUnavailableRowsAndStopAtBothEnds() {
        let ring = model(RingLayout(slots: [nil, "appearance-1", nil, "missing", "appearance-4", nil]))
        XCTAssertEqual(ring.overflowSelection, 1)
        ring.moveOverflowSelection(by: -1)
        XCTAssertEqual(ring.overflowSelection, 1)
        ring.moveOverflowSelection(by: 1)
        XCTAssertEqual(ring.overflowSelection, 4)
        ring.moveOverflowSelection(by: 1)
        XCTAssertEqual(ring.overflowSelection, 4)
        ring.moveOverflowSelection(by: -1)
        XCTAssertEqual(ring.overflowSelection, 1)
        let empty = model(RingLayout(slots: [nil, nil, nil, nil]))
        empty.moveOverflowSelection(by: 1)
        XCTAssertNil(empty.overflowSelection)
    }

    func testOverflowHoverMapsEveryButtonToItsCurrentActionAfterLoading() throws {
        let ring = model(layout(), content: nil)
        ring.freezePlacement(anchor: .zero, safeFrame: CGRect(x: 0, y: 0, width: 180, height: 160))
        let placement = try XCTUnwrap(ring.placement)
        XCTAssertTrue(placement.hasOverflow)
        let ids = ring.visibleSlots.map(\.id)
        XCTAssertEqual(ring.visibleIDs, ids)
        XCTAssertTrue(ids.contains(ring.overflowID))
        XCTAssertTrue(ring.visibleSlots.allSatisfy { $0.isOverflow || !$0.enabled })
        ring.update(content: .empty)
        for (position, id) in ids.enumerated() {
            ring.updateHover(offset: ring.geometry.slotCenterOffset(position))
            XCTAssertEqual(ring.hovered, id)
            XCTAssertEqual(ring.displayIndex(for: id), position)
            XCTAssertEqual(ring.visibleSlot(for: id).id, id)
            XCTAssertTrue(ring.visibleSlot(for: id).enabled)
            if id == ring.overflowID {
                XCTAssertNil(ring.selectablePlugin(at: id))
            } else {
                XCTAssertEqual(ring.selectablePlugin(at: id)?.id, "appearance-\(id)")
            }
        }
    }

    func testAliasChangesRingAndCenterWithoutRenamingTheExecutablePlugin() {
        let ring = model(layout(alias: "  我的功能  "), content: nil)
        XCTAssertEqual(ring.slots[0].displayName, "我的功能")
        XCTAssertEqual(ring.slots[1].displayName, "原名称1")
        ring.setHovered(0)
        XCTAssertEqual(ring.center.title, "我的功能")
        XCTAssertNil(ring.selectablePlugin(at: 0))
        ring.update(content: .empty)
        XCTAssertEqual(ring.center.title, "我的功能")
        XCTAssertEqual(ring.selectablePlugin(at: 0)?.id, "appearance-0")
        XCTAssertEqual(ring.selectablePlugin(at: 0)?.name, "原名称0")
        XCTAssertEqual(ring.configuredSlotIDs, catalog.map { Optional($0.id) })
    }

    func testAppearanceAndAliasStayFrozenThroughContentCommitAndReturn() throws {
        var configuration = layout(RingAppearance(shape: .circle, scale: 1.2))
        let ring = model(configuration, content: nil)
        ring.freezePlacement(anchor: CGPoint(x: 60, y: 450), safeFrame: screen, displayScale: 2)
        let frozen = try XCTUnwrap(ring.placement)
        let ids = ring.visibleSlots.map(\.id)
        XCTAssertEqual(frozen.appearance, configuration.appearance.normalized)
        XCTAssertEqual(frozen.buttonSize, RingButtonMetrics(slotCount: 8, appearance: ring.appearance).bodySize)
        configuration.appearance = RingAppearance(shape: .square, scale: 0.8)
        configuration.setCustomName("后来改名", for: "appearance-0")
        ring.update(content: .empty)
        XCTAssertEqual(ring.appearance, RingAppearance(shape: .circle, scale: 1.2))
        XCTAssertEqual(ring.slots[0].displayName, "我的功能")
        for (physical, originalID) in ids.enumerated() {
            ring.updateHover(offset: ring.geometry.slotCenterOffset(physical))
            XCTAssertEqual(ring.hovered, originalID)
            XCTAssertEqual(ring.selectablePlugin(at: originalID)?.id, "appearance-\(originalID)")
        }
        ring.commit(0)
        ring.resetSelection()
        ring.freezePlacement(anchor: CGPoint(x: 720, y: 450), safeFrame: screen,
                             displayScale: 1, appearance: configuration.appearance)
        XCTAssertEqual(ring.placement, frozen)
        XCTAssertEqual(ring.visibleSlots.map(\.id), ids)
    }

    func testNewInvocationAndResetApplyOnlyTheNewPresentation() throws {
        var configuration = layout(RingAppearance(shape: .circle, scale: 1.6))
        let first = model(configuration)
        first.freezePlacement(anchor: CGPoint(x: 720, y: 450), safeFrame: screen)
        configuration.appearance = RingAppearance(shape: .square, scale: 0.8)
        configuration.setCustomName("方形功能", for: "appearance-0")
        let second = model(configuration)
        second.freezePlacement(anchor: CGPoint(x: 720, y: 450), safeFrame: screen)
        XCTAssertEqual(second.placement?.appearance.shape, .square)
        XCTAssertNotEqual(first.placement?.buttonSize, second.placement?.buttonSize)
        XCTAssertEqual(first.configuredSlotIDs, second.configuredSlotIDs)
        XCTAssertEqual(second.slots[0].displayName, "方形功能")
        configuration.resetAppearance()
        configuration.setCustomName(nil, for: "appearance-0")
        let reset = model(configuration)
        XCTAssertEqual(reset.appearance, .default)
        XCTAssertEqual(reset.slots[0].displayName, "原名称0")
        XCTAssertEqual(reset.selectablePlugin(at: 0)?.name, "原名称0")
        XCTAssertEqual(reset.configuredSlotIDs, second.configuredSlotIDs)
    }

    func testPendingImplementationKeepsAliasAndCannotBecomeExecutable() {
        let id = PluginCatalog.packages[0].functions[0]
        let configuration = RingLayout(slots: [id, nil, nil, nil], customNames: [id: "我的待更新功能"])
        let ring = RingViewModel(layout: configuration, catalog: [], installed: [id], content: nil, hapticFeedback: {})
        XCTAssertNotNil(ring.slots[0].pendingPackage)
        XCTAssertEqual(ring.slots[0].displayName, "我的待更新功能")
        ring.setHovered(0)
        XCTAssertEqual(ring.center.title, "我的待更新功能")
        XCTAssertFalse(ring.center.enabled)
        ring.update(content: .empty)
        XCTAssertNil(ring.selectablePlugin(at: 0))
        XCTAssertEqual(ring.slots[0].displayName, "我的待更新功能")
    }

    func testActualContentLayoutFitsAllShapesAndKeepsReadableCaptionMetrics() {
        for shape in RingButtonShape.allCases {
            for count in [4, 8, 12] {
                for scale in [0.8, 1, 1.6] {
                    let appearance = RingAppearance(shape: shape, scale: scale)
                    let metrics = RingButtonMetrics(slotCount: count, appearance: appearance)
                    let content = RingLabelContentLayout(metrics: metrics, appearance: appearance, slotCount: count)
                    XCTAssertGreaterThanOrEqual(content.captionSize, 9)
                    XCTAssertGreaterThanOrEqual(content.glyphSize, 9)
                    XCTAssertGreaterThanOrEqual(content.keySide, 10)
                    XCTAssertLessThanOrEqual(content.keySide, content.glyphHeight)
                    XCTAssertGreaterThanOrEqual(content.keyedGlyphWidth, 9)
                    XCTAssertLessThanOrEqual(content.keyedGlyphWidth * 1.06 + 2 + content.keySide,
                                             content.contentSize.width + 0.000_001)
                    XCTAssertLessThanOrEqual(content.glyphHeight + content.captionHeight + content.spacing,
                                             content.contentSize.height + 0.000_001)
                    XCTAssertLessThanOrEqual(content.contentSize.width, metrics.bodySize.width)
                    XCTAssertLessThanOrEqual(content.contentSize.height, metrics.bodySize.height)
                    XCTAssertLessThanOrEqual(content.glyphSize * 1.06, content.glyphHeight + 0.000_001)
                    let font = NSFont.systemFont(ofSize: content.captionSize, weight: .medium)
                    XCTAssertLessThanOrEqual(font.ascender - font.descender + font.leading, content.captionHeight)
                    if shape == .circle {
                        XCTAssertLessThanOrEqual(hypot(content.contentSize.width / 2, content.contentSize.height / 2),
                                                 metrics.bodySize.width / 2 + 0.000_001,
                                                 "图标与文字的整个矩形都需留在真实圆形内")
                    }
                }
            }
        }
    }

    func testInjectedFeedbackTracksOnlyNewEnabledSelections() {
        let enabled = PluginInfo(id: "enabled", name: "可用", symbol: "star", summary: "", accepts: [])
        let disabled = PluginInfo(id: "disabled", name: "需文件", symbol: "doc", summary: "", accepts: [.files])
        var feedback = 0
        let ring = RingViewModel(layout: RingLayout(slots: [enabled.id, disabled.id, nil, nil]),
                                 catalog: [enabled, disabled], installed: [enabled.id, disabled.id], content: nil,
                                 hapticFeedback: { feedback += 1 })
        ring.setHovered(0)
        XCTAssertEqual(feedback, 0, "读取中不能自动反馈")
        ring.update(content: .empty)
        ring.setHovered(0)
        XCTAssertEqual(feedback, 0, "内容到达和同编号重绘不触发反馈")
        ring.setHovered(nil)
        ring.setHovered(0)
        XCTAssertEqual(feedback, 1)
        ring.setHovered(0)
        ring.setHovered(1)
        XCTAssertEqual(feedback, 1, "重复高亮和不可用目标不触发反馈")
        ring.setHovered(0)
        XCTAssertEqual(feedback, 2)
        ring.commit(0)
        ring.setHovered(1)
        XCTAssertEqual(feedback, 2, "确认冻结后不因指针变化再反馈")
        ring.resetSelection()
        ring.setHovered(0)
        XCTAssertEqual(feedback, 3)
    }
}
