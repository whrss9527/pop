import Foundation
import OSLog
import os.signpost

/// 仅启动测试要求时记录阶段，正常运行不做计时或日志写入。
@MainActor
enum StartupTrace {
    private static let enabled = ProcessInfo.processInfo.environment["POP_STARTUP_TRACE"] == "1"
    private static let log = Logger(subsystem: "io.github.whrss9527.pop", category: "startup")
    private static let points = OSLog(subsystem: "io.github.whrss9527.pop", category: .pointsOfInterest)
    private static var statusItemSpan: Span?

    struct Span {
        let phase: String
        let start: UInt64
    }

    static func begin(_ phase: String) -> Span? {
        guard enabled else { return nil }
        let span = Span(phase: phase, start: DispatchTime.now().uptimeNanoseconds)
        log.notice("begin \(phase, privacy: .public) uptime_ns=\(span.start, privacy: .public)")
        return span
    }

    static func end(_ span: Span?) {
        guard let span else { return }
        logEnd(span, at: DispatchTime.now().uptimeNanoseconds)
    }

    private static func logEnd(_ span: Span, at now: UInt64) {
        let milliseconds = Double(now &- span.start) / 1_000_000
        log.notice("end \(span.phase, privacy: .public) uptime_ns=\(now, privacy: .public) elapsed_ms=\(milliseconds, privacy: .public)")
    }

    static var awaitingStatusItem: Bool { statusItemSpan != nil }

    /// 从 main 入口开始，含 NSApplication 初始化、插件装载和图标首次刷新。
    static func beginStatusItemInterval() {
        guard enabled, !awaitingStatusItem else { return }
        os_signpost(.begin, log: points, name: "MainToStatusItem", signpostID: .exclusive)
        statusItemSpan = begin("mainToStatusItem")
    }

    static func endStatusItemInterval() {
        guard let span = statusItemSpan else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        os_signpost(.end, log: points, name: "MainToStatusItem", signpostID: .exclusive)
        statusItemSpan = nil
        logEnd(span, at: now)

        // 系统日志可能延迟或丢行。仅首轮启动测试另存原始读数，不在主线程写盘。
        guard let path = ProcessInfo.processInfo.environment["POP_STATUS_ITEM_LOG"], !path.isEmpty else { return }
        let line = "mainToStatusItem \(ProcessInfo.processInfo.processIdentifier) \(span.start) \(now)"
        DispatchQueue.global(qos: .utility).async {
            LineLog.append(line, to: path)
        }
    }

    static func measure<T>(_ phase: String, _ operation: () -> T) -> T {
        let span = begin(phase)
        defer { end(span) }
        return operation()
    }
}
