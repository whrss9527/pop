import AppKit
import SwiftUI

/// 系统背景模糊，可采样窗口后方或窗口内的内容。
struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blendingMode
    }
}

/// macOS 26 上是否用系统 Liquid Glass（需要用 Xcode 26 编译）。
enum SystemGlass {
    static var isEnabled: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26, *) { return OverlayRenderProbe.current != .legacyGlass }
        #endif
        return false
    }
}

/// 系统玻璃的轮廓。浅色背景上玻璃本身几乎看不出边，靠外侧暗线和投影；深色背景上靠内侧高光。
/// 两层一直都在，背景是什么颜色都能看出这是一块玻璃。
struct GlassRim<S: InsettableShape>: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var shape: S
    var shadowRadius: CGFloat

    func body(content: Content) -> some View {
        let dark = colorScheme == .dark
        content
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(dark ? 0.32 : 0.9), .white.opacity(dark ? 0.08 : 0.3)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing),
                                   lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .overlay {
                shape.inset(by: -0.5).stroke(Color.black.opacity(dark ? 0.45 : 0.16), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(dark ? 0.32 : 0.16), radius: shadowRadius, y: shadowRadius / 3)
    }
}

/// 浮窗的玻璃质感。
/// macOS 26 上用系统的 Liquid Glass（需要用 Xcode 26 编译）；更早的系统用窗口后面的模糊，
/// 再加顶部一层高光和一圈亮边，看起来像一块玻璃。
struct GlassSurface<S: InsettableShape>: ViewModifier {
    var shape: S
    var tint: Color?

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *), SystemGlass.isEnabled {
            content.glassEffect(tint.map { Glass.regular.tint($0) } ?? .regular, in: shape)
                .modifier(GlassRim(shape: shape, shadowRadius: 12))
        } else {
            blurred(content)
        }
        #else
        blurred(content)
        #endif
    }

    private func blurred(_ content: Content) -> some View {
        content
            .background {
                ZStack {
                    VisualEffectBackground()
                    LinearGradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0.02)],
                                   startPoint: .top, endPoint: .bottom)
                    if let tint {
                        tint.opacity(0.14)
                    }
                }
                .clipShape(shape)
            }
            .overlay {
                // 玻璃的亮边：左上亮、右下暗
                shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.5), Color.white.opacity(0.08)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing),
                                   lineWidth: 1)
            }
            .overlay {
                shape.stroke(Color.black.opacity(0.14), lineWidth: 0.5)
            }
            .shadow(color: Color.black.opacity(0.24), radius: 16, y: 6)
    }
}

extension View {
    /// 给视图加一块玻璃底，形状由 shape 决定。
    func glassSurface<S: InsettableShape>(_ shape: S, tint: Color? = nil) -> some View {
        modifier(GlassSurface(shape: shape, tint: tint))
    }
}

/// 列表里的行：选中的那一行衬一块高亮，换行时高亮滑过去；鼠标悬停时浅浅亮一下。
struct SelectionHighlight: ViewModifier {
    let isSelected: Bool
    let namespace: Namespace.ID
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    if hovering && !isSelected {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    }
                    if isSelected {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.accentColor.opacity(0.22))
                            .matchedGeometryEffect(id: "selection", in: namespace)
                    }
                }
            }
            .onHover { hovering = $0 }
            .animation(Motion.content, value: hovering)
    }
}

extension View {
    func selectionHighlight(_ isSelected: Bool, in namespace: Namespace.ID) -> some View {
        modifier(SelectionHighlight(isSelected: isSelected, namespace: namespace))
    }
}
