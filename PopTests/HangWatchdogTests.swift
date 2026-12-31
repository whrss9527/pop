import XCTest
@testable import Pop

@MainActor
final class HangWatchdogTests: XCTestCase {
    /// 主线程卡了 0.5 秒：记下一行「hang 开始的时间戳 卡了几秒」，秒数差不多是 0.5
    func testRecordsAStalledMainThread() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "pop-hangs-\(UUID().uuidString).log").path(percentEncoded: false)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        let watchdog = HangWatchdog(path: path)
        watchdog.start()
        defer { watchdog.stop() }
        try await Task.sleep(for: .milliseconds(200))

        let stalledAt = Date().timeIntervalSince1970
        blockMainThread(for: 0.5)
        // 主线程空下来以后，检测的线程才知道刚才等了多久
        try await Task.sleep(for: .milliseconds(300))

        let lines = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").map { $0.split(separator: " ") }
        let hangs = lines.filter { $0.first == "hang" }
        // 卡到半秒时可能先写了一行 stall，别的都是 hang 行
        XCTAssertEqual(hangs.count + lines.filter { $0.first == "stall" }.count, lines.count)
        let longest = try XCTUnwrap(hangs.max { (Double($0[2]) ?? 0) < (Double($1[2]) ?? 0) })
        XCTAssertGreaterThanOrEqual(Double(longest[2]) ?? 0, 0.4)
        XCTAssertLessThan(Double(longest[2]) ?? 0, 1.5)
        // 开始的时间是卡住之前不久发出去的那个空任务的时间
        XCTAssertEqual(Double(longest[1]) ?? 0, stalledAt, accuracy: 0.2)
    }

    /// 卡了半秒还没缓过来时先写一行「stall 开始的时间戳」（卡多久都只写一次），缓过来以后照样写 hang 行
    func testNoticesALongStallWhileItLasts() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "pop-stall-\(UUID().uuidString).log").path(percentEncoded: false)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        let writer = DispatchQueue(label: "pop.tests.startup-timeline")
        let trace = try XCTUnwrap(StartupTimeline(environment: ["POP_STARTUP_TRACE": "1", "POP_HANG_LOG": path],
                                                  writer: writer))
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path + ".jsonl") }
        let watchdog = HangWatchdog(path: path, timeline: trace)
        watchdog.start()
        defer { watchdog.stop() }
        try await Task.sleep(for: .milliseconds(200))

        // 留些余量：机器忙的时候，检测的线程发空任务、看等了多久都会晚一点
        blockMainThread(for: 1.5)
        try await Task.sleep(for: .milliseconds(300))

        let lines = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").map { $0.split(separator: " ") }
        let stalls = lines.filter { $0.first == "stall" }
        let hangs = lines.filter { $0.first == "hang" }
        XCTAssertEqual(stalls.count, 1)
        let longest = try XCTUnwrap(hangs.max { (Double($0[2]) ?? 0) < (Double($1[2]) ?? 0) })
        XCTAssertGreaterThanOrEqual(Double(longest[2]) ?? 0, 1.2)
        // stall 行记的是同一次卡住开始的时间
        XCTAssertEqual(Double(stalls[0][1]) ?? 0, Double(longest[1]) ?? -1, accuracy: 0.001)

        writer.sync {}
        let entries = try String(contentsOfFile: path + ".jsonl", encoding: .utf8).split(separator: "\n").map {
            try JSONDecoder().decode(StartupTimeline.Entry.self, from: Data($0.utf8))
        }
        XCTAssertEqual(entries.first?.kind, .launch)
        XCTAssertTrue(entries.allSatisfy { $0.pid == ProcessInfo.processInfo.processIdentifier })
        let stall = try XCTUnwrap(entries.first { $0.kind == .stall })
        let hang = try XCTUnwrap(entries.first { $0.kind == .hang && $0.startNS == stall.startNS })
        XCTAssertLessThan(try XCTUnwrap(stall.startNS), stall.uptimeNS)
        XCTAssertLessThan(stall.uptimeNS, hang.uptimeNS)
        XCTAssertEqual(try XCTUnwrap(hang.startWall), Double(longest[1]) ?? 0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(hang.waited), Double(longest[2]) ?? 0, accuracy: 0.001)
    }

    /// 检测的线程自己也被耽误的那段（整个 Pop 被停住，比如 CI 上采样的工具接上时）不算主线程卡的，写在 hang 行后面
    func testLeavesOutTimeWhenTheWholeAppWasHeldUp() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "pop-paused-\(UUID().uuidString).log").path(percentEncoded: false)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        let watchdog = HangWatchdog(path: path)
        watchdog.start()
        defer { watchdog.stop() }
        try await Task.sleep(for: .milliseconds(200))

        // 主线程卡 1.5 秒，其中有 1 秒检测的线程也停着：主线程自己卡的大约半秒
        watchdog.holdUpForTesting(1.0, after: 0.2)
        blockMainThread(for: 1.5)
        try await Task.sleep(for: .milliseconds(300))

        let lines = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").map { $0.split(separator: " ") }
        let longest = try XCTUnwrap(lines.filter { $0.first == "hang" }.max { (Double($0[2]) ?? 0) < (Double($1[2]) ?? 0) })
        XCTAssertEqual(longest.count, 5)
        XCTAssertEqual(longest.dropFirst(3).first, "paused")
        XCTAssertEqual(Double(longest[2]) ?? 0, 0.5, accuracy: 0.3)
        XCTAssertEqual(Double(longest.last ?? "") ?? 0, 0.95, accuracy: 0.25)
    }

    /// 隔了多久才算 Pop 被停住：平常排队晚一点不算；停住的话扣掉多出该隔的 50 毫秒的那段
    func testPausedTime() {
        XCTAssertEqual(HangWatchdog.pausedTime(gap: 0.05), 0)
        XCTAssertEqual(HangWatchdog.pausedTime(gap: 0.14), 0)
        XCTAssertEqual(HangWatchdog.pausedTime(gap: 1.05), 1.0, accuracy: 0.0001)
    }

    /// 同步地卡住主线程（在 async 的测试里不能直接调用 Thread.sleep）
    private func blockMainThread(for seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    func testLinesAreAppended() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "pop-lines-\(UUID().uuidString).log").path(percentEncoded: false)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        LineLog.append("ring 1.0 6", to: path)
        LineLog.append("hang 1.2 0.300", to: path)
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "ring 1.0 6\nhang 1.2 0.300\n")
    }

    func testStartupTimelineRequiresTraceAndDedicatedHangLog() {
        XCTAssertNil(StartupTimeline(environment: [:]))
        XCTAssertNil(StartupTimeline(environment: ["POP_STARTUP_TRACE": "1"]))
        XCTAssertNil(StartupTimeline(environment: ["POP_HANG_LOG": "/tmp/unused"]))
        XCTAssertNil(StartupTimeline(environment: ["POP_STARTUP_TRACE": "1", "POP_HANG_LOG": ""]))
        XCTAssertNil(StartupTimeline(environment: ["POP_STARTUP_TRACE": "1", "POP_HANG_LOG": "/tmp/unused", "POP_DEMO": "1"]))
    }

    func testOnlyRunsWhenAsked() {
        // 平时（没有演示日志、没有 POP_HANG_LOG）不开
        XCTAssertNil(HangWatchdog.requestedPath(environment: [:]))
        XCTAssertNil(HangWatchdog.requestedPath(environment: ["POP_DEMO_LOG": "/tmp/demo.log"]))
        XCTAssertEqual(HangWatchdog.requestedPath(environment: ["POP_DEMO": "1", "POP_DEMO_LOG": "/tmp/demo.log"]), "/tmp/demo.log")
        XCTAssertEqual(HangWatchdog.requestedPath(environment: ["POP_HANG_LOG": "/tmp/hangs.log"]), "/tmp/hangs.log")
        XCTAssertNil(HangWatchdog.requestedPath(environment: ["POP_HANG_LOG": ""]))
    }
}
