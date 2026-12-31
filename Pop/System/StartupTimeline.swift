import Foundation

/// 启动验收的逐进程时间线。时间戳在事件发生处取得，编码和写盘在另一条串行队列上。
/// 系统日志可能丢行或延迟，保留独立的原始记录，不能从缺失的阶段推断耗时。
final class StartupTimeline: Sendable {
    static let shared = StartupTimeline(environment: ProcessInfo.processInfo.environment)

    enum Kind: String, Codable, Sendable { case launch, begin, end, event, stall, hang }

    struct Entry: Codable, Sendable {
        let pid: Int32
        let kind: Kind
        let uptimeNS: UInt64
        let wall: TimeInterval
        let phase: String?
        let startNS: UInt64?
        let startWall: TimeInterval?
        let waited: TimeInterval?
    }

    private let path: String
    private let pid = ProcessInfo.processInfo.processIdentifier
    private let writer: DispatchQueue

    init?(environment: [String: String],
          writer: DispatchQueue = DispatchQueue(label: "io.github.whrss9527.pop.startup-trace", qos: .utility)) {
        guard environment["POP_STARTUP_TRACE"] == "1", environment["POP_DEMO"] != "1",
              let hangLog = environment["POP_HANG_LOG"], !hangLog.isEmpty else { return nil }
        path = hangLog + ".jsonl"
        self.writer = writer
        record(.launch)
    }

    func record(_ kind: Kind, phase: String? = nil, at uptimeNS: UInt64 = DispatchTime.now().uptimeNanoseconds,
                startNS: UInt64? = nil, startWall: TimeInterval? = nil, waited: TimeInterval? = nil) {
        let entry = Entry(pid: pid, kind: kind, uptimeNS: uptimeNS, wall: Date().timeIntervalSince1970,
                          phase: phase, startNS: startNS, startWall: startWall, waited: waited)
        writer.async { [path] in
            guard let data = try? JSONEncoder().encode(entry) else { return }
            LineLog.append(String(decoding: data, as: UTF8.self), to: path)
        }
    }
}
