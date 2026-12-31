import AppKit
import SwiftUI

/// 可拖选、双击选词和用键盘选择的只读示例。更新完成标记时不重建选区。
struct PracticeText: NSViewRepresentable {
    let sample: PracticeSample
    let mode: TriggerMode

    func makeNSView(context: Context) -> PracticeTextView {
        let view = PracticeTextView(frame: .zero)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.drawsBackground = false
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width: 4, height: 7)
        view.string = sample.rawValue
        view.font = .systemFont(ofSize: 14)
        view.textColor = .labelColor
        view.alignment = .center
        return view
    }

    func updateNSView(_ view: PracticeTextView, context: Context) {
        view.mode = mode
    }
}

final class PracticeTextView: NSTextView {
    var mode: TriggerMode = .longPressRight

    /// 只处理本进程前台窗口里正在选的示例。鼠标还必须落在这个控件内；快捷键不要求移动指针。
    static func selectedText(at pointer: CGPoint?) -> String? {
        guard NSApp.isActive, let window = NSApp.keyWindow, window.isVisible,
              let view = window.firstResponder as? PracticeTextView, view.window === window,
              !view.isHiddenOrHasHiddenAncestor, !view.visibleRect.isEmpty,
              let sample = PracticeSample(rawValue: view.string) else { return nil }
        if let pointer {
            let point = view.convert(window.convertPoint(fromScreen: pointer), from: nil)
            guard view.visibleRect.contains(point) else { return nil }
        }
        return sample.selection(view.selectedRange())
    }

    // 成功唤起时鼠标拦截已经吞掉按下事件。未授权或提前松手时保留系统的右键菜单。
    override func rightMouseDown(with event: NSEvent) {
        if mode == .longPressRight || mode == .modifierRightClick {
            PopCoordinator.recordTrigger(activated: false)
        }
        super.rightMouseDown(with: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        if mode == .middleClick, event.buttonNumber == 2 {
            PopCoordinator.recordTrigger(activated: false)
        }
        super.otherMouseDown(with: event)
    }
}
