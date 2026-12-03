import AppKit
import ScreenCaptureKit

/// 浮窗后面那块屏幕偏深还是偏浅，浮窗按它选深色或浅色外观。
@MainActor
final class BackdropTone {
    private var content: SCShareableContent?

    /// 显示器变了之后要重新取一次屏幕列表
    func clearCache() {
        content = nil
    }

    /// 没有屏幕录制权限或截不到时返回 nil；不会弹授权提示。
    func isDark(behind frame: CGRect) async -> Bool? {
        guard CGPreflightScreenCaptureAccess() else { return nil }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }),
              let displayID = screen.screenNumber else { return nil }
        let source = ScreenRecording.sourceRect(frame, in: screen.frame)
        guard source.width >= 1, source.height >= 1 else { return nil }
        do {
            let content = try await shareableContent()
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else { return nil }
            // 排除自己的窗口：取样时浮窗可能已经在屏幕上了
            let pid = ProcessInfo.processInfo.processIdentifier
            let filter = SCContentFilter(display: display,
                                         excludingApplications: content.applications.filter { $0.processID == pid },
                                         exceptingWindows: [])
            let configuration = SCStreamConfiguration()
            configuration.sourceRect = source
            configuration.width = Self.sampleSide
            configuration.height = Self.sampleSide
            configuration.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            return Self.luminance(of: image).map { $0 < Self.darkThreshold }
        } catch {
            return nil
        }
    }

    private func shareableContent() async throws -> SCShareableContent {
        if let content { return content }
        let fetched = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        content = fetched
        return fetched
    }

    private static let sampleSide = 16
    static let darkThreshold = 0.5

    /// 图片的平均亮度，0 是全黑、1 是全白
    nonisolated static func luminance(of image: CGImage) -> Double? {
        let side = sampleSide
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        var total = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            total += 0.2126 * Double(pixels[index]) + 0.7152 * Double(pixels[index + 1]) + 0.0722 * Double(pixels[index + 2])
        }
        return total / Double(side * side) / 255
    }
}
