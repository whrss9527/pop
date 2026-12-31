import Foundation
import SQLite3

struct ClipboardItem: Identifiable, Equatable {
    enum Kind: String, Sendable {
        case text
        case image
        case files
    }

    let id: Int64
    var kind: Kind
    /// 文字内容；文件是每行一个路径；图片为空
    var text: String
    /// 图片文件名（在 Images 文件夹里）
    var imageName: String?
    /// 复制时前台 App 的 Bundle ID
    var sourceApp: String?
    var createdAt: Date
    /// 最后一次复制或粘贴的时间，列表按它排序
    var usedAt: Date
    var pinned: Bool
    var byteSize: Int
    /// 图片里识别出的文字（搜索时一起找）；还没识别过是 nil，识别过但没有文字是空字符串
    var recognizedText: String? = nil

    var fileURLs: [URL] {
        guard kind == .files else { return [] }
        return text.split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
    }
}

/// 一次复制的内容，还没写进数据库。
struct ClipboardCapture: Equatable, Sendable {
    var kind: ClipboardItem.Kind
    var text: String
    var imagePNG: Data?
    var sourceApp: String?

    /// 去重用：内容相同的复制只保留一条
    var hash: String {
        switch kind {
        case .text: return "text:" + Digests.sha256(Data(text.utf8))
        case .files: return "files:" + Digests.sha256(Data(text.utf8))
        case .image: return "image:" + Digests.sha256(imagePNG ?? Data())
        }
    }

    var byteSize: Int {
        kind == .image ? (imagePNG?.count ?? 0) : text.utf8.count
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// 取消可以发生在任意线程；排队查询开始前读取，不中断同一连接上的其他操作。
private final class ClipboardSearchCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
    }

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }
}

/// 剪贴板历史数据库：~/Library/Application Support/Pop/Clipboard/history.sqlite（WAL 模式），
/// 图片单独存成 PNG 放在旁边的 Images 文件夹里。只存在本机，不会同步。
/// 所有操作都在一个串行队列里执行，可以从任意线程调用。
final class ClipboardStore: @unchecked Sendable {
    let directory: URL
    let imagesDirectory: URL
    private(set) var openError: String?
    /// 认不出来的数据库另存成的文件名（如「history-损坏-20261130-203000.sqlite」），有几份时取最近的；
    /// 文件还在就一直提示，用户删掉后不再提示
    private(set) var damagedCopyName: String?

    private var db: OpaquePointer?
    private let queue: DispatchQueue
    private var hasSearchIndex = false

    static var defaultDirectory: URL {
        let fileManager = FileManager.default
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        return base.appending(path: "Pop/Clipboard", directoryHint: .isDirectory)
    }

    init(directory: URL = ClipboardStore.defaultDirectory, workQueue: DispatchQueue? = nil) {
        self.directory = directory
        imagesDirectory = directory.appending(path: "Images", directoryHint: .isDirectory)
        queue = workQueue ?? DispatchQueue(label: "io.github.whrss9527.pop.clipboard")
        queue.sync {
            openDatabase()
        }
    }

    deinit {
        if let db {
            sqlite3_close_v2(db)
        }
    }

    var isAvailable: Bool {
        queue.sync { db != nil }
    }

    // MARK: - 读写

    /// 记录一次复制。和已有记录内容相同时只更新时间（挪到最前面）。返回记录 ID。
    @discardableResult
    func add(_ capture: ClipboardCapture, at date: Date = Date(), shouldRecord: () -> Bool = { true }) -> Int64? {
        queue.sync { () -> Int64? in
            // 在存储队列真正接纳写入前核验，排队期间撤销的采集不能落盘。
            guard shouldRecord() else { return nil }
            let hash = capture.hash
            var existing: Int64?
            _ = run("SELECT id FROM items WHERE hash = ?", [.text(hash)]) { statement in
                existing = sqlite3_column_int64(statement, 0)
            }
            if let existing {
                _ = run("UPDATE items SET used_at = ?, source_app = COALESCE(?, source_app) WHERE id = ?",
                        [.double(date.timeIntervalSince1970), .optionalText(capture.sourceApp), .int(existing)])
                return existing
            }
            var imageName: String?
            if capture.kind == .image {
                guard let png = capture.imagePNG else { return nil }
                let name = UUID().uuidString + ".png"
                do {
                    try png.write(to: imagesDirectory.appending(path: name), options: .atomic)
                } catch {
                    return nil
                }
                imageName = name
            }
            let inserted = run("""
                INSERT INTO items (kind, text, image_name, hash, source_app, created_at, used_at, pinned, byte_size)
                VALUES (?, ?, ?, ?, ?, ?, ?, 0, ?)
                """, [
                    .text(capture.kind.rawValue), .text(capture.text), .optionalText(imageName), .text(hash),
                    .optionalText(capture.sourceApp), .double(date.timeIntervalSince1970), .double(date.timeIntervalSince1970),
                    .int(Int64(capture.byteSize)),
                ])
            guard inserted, let db else {
                if let imageName {
                    try? FileManager.default.removeItem(at: imagesDirectory.appending(path: imageName))
                }
                return nil
            }
            return sqlite3_last_insert_rowid(db)
        }
    }

    /// 固定的排在最前，其余按最近使用排序。search 不为空时按文字搜索，图片按里面识别出的文字搜索。
    func items(matching search: String = "", limit: Int = 200) -> [ClipboardItem] {
        queue.sync {
            query(search, limit: limit)
        }
    }

    /// 和 items(matching:limit:) 一样，只是调用的线程不用等着：历史多、内容长的时候一个字一个字搜要好一会儿，
    /// 历史面板打字搜索时用它，主线程不卡
    func searchItems(matching search: String, limit: Int = 200) async -> [ClipboardItem] {
        let cancellation = ClipboardSearchCancellation()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    guard !cancellation.isCancelled else {
                        continuation.resume(returning: [])
                        return
                    }
                    continuation.resume(returning: self.query(search, limit: limit))
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    /// 在 queue 上调用
    private func query(_ search: String, limit: Int, useIndex: Bool = true) -> [ClipboardItem] {
        var items: [ClipboardItem] = []
        let keyword = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let match = useIndex && hasSearchIndex ? searchTerms(keyword) : nil
        var values: [SQLValue] = []
        var sql = "SELECT \(Self.columns) FROM items"
        if !keyword.isEmpty {
            sql += " WHERE"
            // 三元组先缩小范围，最后仍用原来的 LIKE 核对字面子串、大小写和所在列。
            // 旧记录分批补索引，尚未处理的也要查，不能让历史在迁移期间暂时消失。
            if let match {
                sql += " id IN (\(Self.indexCandidates)) AND"
                values.append(.text(match))
            }
            sql += " (text LIKE ? ESCAPE '\\' OR recognized_text LIKE ? ESCAPE '\\')"
            let pattern = "%" + Self.escapeLike(keyword) + "%"
            values += [.text(pattern), .text(pattern)]
        }
        sql += " ORDER BY pinned DESC, used_at DESC LIMIT ?"
        values.append(.int(Int64(max(limit, 0))))
        let success = run(sql, values) { statement in
            if let item = Self.item(from: statement) {
                items.append(item)
            }
        }
        if !success, match != nil {
            return query(search, limit: limit, useIndex: false)
        }
        return items
    }

    private static let indexCandidates = "SELECT rowid FROM items_fts WHERE items_fts MATCH ? UNION ALL SELECT id FROM items_fts_pending"

    /// detail=none 不存位置，只能查单个三元组。取首尾及中间几处，避免搜网址时仅按 htt 筛选。
    /// MATCH 用双引号包住字面量，内部的双引号写两次；短词和含零字符的词仍直接用 LIKE。
    private func searchTerms(_ keyword: String) -> String? {
        let scalars = keyword.unicodeScalars
        let first = scalars.prefix(3)
        guard first.count == 3, !keyword.utf8.contains(0) else { return nil }
        func quote(_ value: String) -> String {
            "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        var terms = [quote(String(first))]
        if scalars.count >= 9 {
            terms.append(quote(String(scalars.dropFirst((scalars.count - 3) / 2).prefix(3))))
        }
        if scalars.count > 3 {
            terms.append(quote(String(scalars.suffix(3))))
        }
        let match = terms.joined(separator: " AND ")
        // 面板最多显示 300 条。常见词或迁移初期的候选太多，按原有顺序找到足够的结果
        // 就可以停，避免把几万条记录全部取出再排序。
        var tooMany = false
        let success = run("\(Self.indexCandidates) LIMIT 1 OFFSET 512", [.text(match)]) { _ in tooMany = true }
        return success && !tooMany ? match : nil
    }

    func item(id: Int64) -> ClipboardItem? {
        queue.sync { () -> ClipboardItem? in
            var result: ClipboardItem?
            _ = run("SELECT \(Self.columns) FROM items WHERE id = ?", [.int(id)]) { statement in
                result = Self.item(from: statement)
            }
            return result
        }
    }

    /// 记下图片里识别出的文字；没有文字时存空字符串，下次不再识别
    func setRecognizedText(_ text: String, id: Int64) {
        queue.sync {
            _ = run("UPDATE items SET recognized_text = ? WHERE id = ?", [.text(text), .int(id)])
        }
    }

    /// 还没识别过文字的图片，最近用过的在前
    func imagesWithoutRecognizedText(limit: Int) -> [ClipboardItem] {
        queue.sync { () -> [ClipboardItem] in
            var items: [ClipboardItem] = []
            _ = run("SELECT \(Self.columns) FROM items WHERE kind = 'image' AND recognized_text IS NULL ORDER BY used_at DESC LIMIT ?",
                    [.int(Int64(max(limit, 0)))]) { statement in
                if let item = Self.item(from: statement) {
                    items.append(item)
                }
            }
            return items
        }
    }

    func setPinned(_ pinned: Bool, id: Int64) {
        queue.sync {
            _ = run("UPDATE items SET pinned = ? WHERE id = ?", [.int(pinned ? 1 : 0), .int(id)])
        }
    }

    func markUsed(id: Int64, at date: Date = Date()) {
        queue.sync {
            _ = run("UPDATE items SET used_at = ? WHERE id = ?", [.double(date.timeIntervalSince1970), .int(id)])
        }
    }

    func delete(id: Int64) {
        queue.sync {
            guard removeRows(selecting: "SELECT id, image_name FROM items WHERE id = ?", [.int(id)]) > 0 else { return }
            // 删掉的内容还留在 WAL 里，马上写回数据库并清空 WAL
            execute("PRAGMA wal_checkpoint(TRUNCATE)")
        }
    }

    /// 清空历史；keepPinned 为 true 时保留固定的记录。
    func clear(keepPinned: Bool) {
        queue.sync {
            removeRows(selecting: keepPinned ? "SELECT id, image_name FROM items WHERE pinned = 0" : "SELECT id, image_name FROM items", [])
            execute("PRAGMA wal_checkpoint(TRUNCATE)")
            removeOrphanImages()
        }
    }

    /// 删除超过保存天数、或者超出条数上限的记录（固定的记录不受影响）。retentionDays 为 0 表示不按时间清理。
    @discardableResult
    func cleanup(retentionDays: Int, maxItems: Int, now: Date = Date()) -> Int {
        queue.sync { () -> Int in
            let cutoff = retentionDays > 0 ? now.timeIntervalSince1970 - Double(retentionDays) * 86_400 : -Double.greatestFiniteMagnitude
            let removed = removeRows(selecting: """
                SELECT id, image_name FROM items WHERE pinned = 0 AND (used_at < ? OR id NOT IN (
                    SELECT id FROM items WHERE pinned = 0 ORDER BY used_at DESC LIMIT ?
                ))
                """, [.double(cutoff), .int(Int64(max(maxItems, 0)))])
            if removed > 0 {
                execute("PRAGMA wal_checkpoint(TRUNCATE)")
            }
            removeOrphanImages()
            return removed
        }
    }

    func statistics() -> (count: Int, bytes: Int) {
        queue.sync { () -> (count: Int, bytes: Int) in
            var result = (count: 0, bytes: 0)
            _ = run("SELECT COUNT(*), COALESCE(SUM(byte_size), 0) FROM items", []) { statement in
                result = (count: Int(sqlite3_column_int64(statement, 0)), bytes: Int(sqlite3_column_int64(statement, 1)))
            }
            return result
        }
    }

    func imageURL(for item: ClipboardItem) -> URL? {
        item.imageName.map { imagesDirectory.appending(path: $0) }
    }

    // MARK: - SQLite

    private enum SQLValue {
        case text(String)
        case int(Int64)
        case double(Double)
        case null

        static func optionalText(_ value: String?) -> SQLValue {
            value.map(SQLValue.text) ?? .null
        }
    }

    private static let columns = "id, kind, text, image_name, source_app, created_at, used_at, pinned, byte_size, recognized_text"

    private func openDatabase() {
        do {
            try FileManager.default.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)
        } catch {
            openError = String(localized: "无法创建文件夹：\(error.localizedDescription)")
            return
        }
        let url = directory.appending(path: "history.sqlite")
        switch connect(url) {
        case .success(let handle):
            db = handle
        case .failure(.damaged):
            // 认不出来的数据库另存一份再新建；不然历史一直用不了，也没有人知道
            do {
                damagedCopyName = try moveDamagedFilesAside(database: url)
                try FileManager.default.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)
            } catch {
                openError = String(localized: "剪贴板历史的数据库损坏了，另存时出错：\(error.localizedDescription)")
                return
            }
            guard case .success(let handle) = connect(url) else {
                openError = String(localized: "无法打开数据库")
                return
            }
            db = handle
        case .failure(.failed(let message)):
            openError = message
            return
        }
        if damagedCopyName == nil {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
            damagedCopyName = names.filter { $0.hasPrefix(Self.damagedPrefix) && $0.hasSuffix(".sqlite") }.max()
        }
        execute("PRAGMA synchronous = NORMAL")
        // 删除的内容用零覆盖，不留在数据库文件的空闲页里
        execute("PRAGMA secure_delete = ON")
        execute("""
            CREATE TABLE IF NOT EXISTS items (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                kind TEXT NOT NULL,
                text TEXT NOT NULL DEFAULT '',
                image_name TEXT,
                hash TEXT NOT NULL UNIQUE,
                source_app TEXT,
                created_at REAL NOT NULL,
                used_at REAL NOT NULL,
                pinned INTEGER NOT NULL DEFAULT 0,
                byte_size INTEGER NOT NULL DEFAULT 0
            )
            """)
        execute("CREATE INDEX IF NOT EXISTS items_order ON items (pinned DESC, used_at DESC)")
        // 第 2 版：加一列图片里识别出的文字
        if userVersion() < 2 {
            execute("ALTER TABLE items ADD COLUMN recognized_text TEXT")
            execute("PRAGMA user_version = 2")
        }
        if userVersion() == 2 {
            installSearchIndex()
        }
        hasSearchIndex = userVersion() == 3
        if hasSearchIndex {
            scheduleIndexBackfill()
        }
    }

    /// 第 3 版。只存三元组和记录 ID，不在索引里再存一份原文。
    /// SQLite 的 secure_delete 不会清理 FTS5 旧词条，必须同时打开索引自己的安全删除。
    /// 不支持时整次迁移回滚，保留原来的读写和搜索。
    private func installSearchIndex() {
        guard execute("BEGIN IMMEDIATE") else { return }
        if !execute("""
            CREATE VIRTUAL TABLE items_fts USING fts5(
                text, recognized_text, content='items', content_rowid='id',
                tokenize='trigram', detail=none, columnsize=0
            );
            INSERT INTO items_fts(items_fts, rank) VALUES ('secure-delete', 1);
            CREATE TABLE items_fts_pending (id INTEGER PRIMARY KEY);
            INSERT INTO items_fts_pending SELECT id FROM items;

            CREATE TRIGGER items_fts_insert AFTER INSERT ON items BEGIN
                INSERT INTO items_fts(rowid, text, recognized_text) VALUES (new.id, new.text, new.recognized_text);
            END;
            CREATE TRIGGER items_fts_update AFTER UPDATE OF text, recognized_text ON items
            WHEN NOT EXISTS (SELECT 1 FROM items_fts_pending WHERE id = old.id) BEGIN
                INSERT INTO items_fts(items_fts, rowid, text, recognized_text)
                    VALUES ('delete', old.id, old.text, old.recognized_text);
                INSERT INTO items_fts(rowid, text, recognized_text) VALUES (new.id, new.text, new.recognized_text);
            END;
            CREATE TRIGGER items_fts_delete AFTER DELETE ON items BEGIN
                INSERT INTO items_fts(items_fts, rowid, text, recognized_text)
                    SELECT 'delete', old.id, old.text, old.recognized_text
                    WHERE NOT EXISTS (SELECT 1 FROM items_fts_pending WHERE id = old.id);
                DELETE FROM items_fts_pending WHERE id = old.id;
            END;
            PRAGMA user_version = 3;
            COMMIT;
            """) {
            execute("ROLLBACK")
        }
    }

    /// 旧库只在打开时登记 ID，后台每次处理一小批，给搜索、复制和删除让出队列。
    /// 索引和进度一起提交，即使中途退出也能在下次启动时继续。
    private func scheduleIndexBackfill() {
        var pending = false
        guard run("SELECT 1 FROM items_fts_pending LIMIT 1", [], row: { _ in pending = true }), pending else { return }
        queue.async { [weak self] in
            guard let self, self.execute("BEGIN IMMEDIATE") else { return }
            let batch = "SELECT id FROM items_fts_pending ORDER BY id DESC LIMIT 32"
            guard self.execute("""
                INSERT INTO items_fts(rowid, text, recognized_text)
                    SELECT id, text, recognized_text FROM items WHERE id IN (\(batch));
                DELETE FROM items_fts_pending WHERE id IN (\(batch));
                COMMIT;
                """) else {
                self.execute("ROLLBACK")
                return
            }
            self.scheduleIndexBackfill()
        }
    }

    private static let damagedPrefix = "history-损坏-"

    private enum ConnectError: Error {
        case damaged
        case failed(String)
    }

    /// 打开数据库并切到 WAL。打开时不读文件内容，第一条语句才知道它是不是数据库、有没有损坏。
    private func connect(_ url: URL) -> Result<OpaquePointer, ConnectError> {
        var opened: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path(percentEncoded: false), &opened, flags, nil) == SQLITE_OK, let handle = opened else {
            let message = opened.map { String(cString: sqlite3_errmsg($0)) } ?? String(localized: "无法打开数据库")
            sqlite3_close_v2(opened)
            return .failure(.failed(message))
        }
        let status = sqlite3_exec(handle, "PRAGMA journal_mode = WAL; SELECT count(*) FROM sqlite_master", nil, nil, nil)
        guard status == SQLITE_OK else {
            let primary = status & 0xff
            let message = String(cString: sqlite3_errmsg(handle))
            sqlite3_close_v2(handle)
            return .failure(primary == SQLITE_NOTADB || primary == SQLITE_CORRUPT ? .damaged : .failed(message))
        }
        return .success(handle)
    }

    /// 把认不出来的数据库连同 -wal、-shm 和图片文件夹改名另存，返回另存的数据库文件名。
    private func moveDamagedFilesAside(database url: URL) throws -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let fileManager = FileManager.default
        let name = "\(Self.damagedPrefix)\(stamp).sqlite"
        try fileManager.moveItem(at: url, to: directory.appending(path: name))
        for suffix in ["-wal", "-shm"] {
            let side = directory.appending(path: url.lastPathComponent + suffix)
            if fileManager.fileExists(atPath: side.path(percentEncoded: false)) {
                try fileManager.moveItem(at: side, to: directory.appending(path: name + suffix))
            }
        }
        if fileManager.fileExists(atPath: imagesDirectory.path(percentEncoded: false)) {
            try fileManager.moveItem(at: imagesDirectory, to: directory.appending(path: "Images-损坏-\(stamp)", directoryHint: .isDirectory))
        }
        return name
    }

    private func userVersion() -> Int {
        var version = 0
        _ = run("PRAGMA user_version", []) { statement in
            version = Int(sqlite3_column_int(statement, 0))
        }
        return version
    }

    @discardableResult
    private func execute(_ sql: String) -> Bool {
        guard let db else { return false }
        return sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    /// 执行一条语句，逐行回调结果。只能在 queue 里调用。
    private func run(_ sql: String, _ values: [SQLValue], row: ((OpaquePointer) -> Void)? = nil) -> Bool {
        guard let db else { return false }
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &prepared, nil) == SQLITE_OK, let statement = prepared else { return false }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            switch value {
            case .text(let text):
                // 按完整的 UTF-8 字节数绑定：-1 会在内容里的零字符处截断
                let status = text.withCString { pointer in
                    sqlite3_bind_text64(statement, position, pointer, UInt64(text.utf8.count), sqliteTransient, UInt8(SQLITE_UTF8))
                }
                guard status == SQLITE_OK else { return false }
            case .int(let number):
                sqlite3_bind_int64(statement, position, number)
            case .double(let number):
                sqlite3_bind_double(statement, position, number)
            case .null:
                sqlite3_bind_null(statement, position)
            }
        }
        while true {
            let status = sqlite3_step(statement)
            guard status == SQLITE_ROW else { return status == SQLITE_DONE }
            row?(statement)
        }
    }

    /// 删除查询出来的记录和对应的图片文件，返回删除条数。只能在 queue 里调用。
    @discardableResult
    private func removeRows(selecting sql: String, _ values: [SQLValue]) -> Int {
        guard let db, execute("BEGIN IMMEDIATE") else { return 0 }
        var committed = false
        defer { if !committed { execute("ROLLBACK") } }
        var victims: [(id: Int64, imageName: String?)] = []
        let selected = run(sql, values) { statement in
            victims.append((id: sqlite3_column_int64(statement, 0), imageName: Self.text(statement, 1)))
        }
        guard selected, !victims.isEmpty else { return 0 }
        // 大量逐词安全删除会卡住清空操作。清理大半历史时在同一事务清掉整个索引，
        // 只给留下的记录重新建索引。回滚时原文、旧索引和待处理 ID 也会一起恢复。
        var resetIndex = false
        if hasSearchIndex, victims.count >= 32 {
            _ = run("SELECT COUNT(*) FROM items", []) { statement in
                resetIndex = Int64(victims.count) * 2 >= sqlite3_column_int64(statement, 0)
            }
            if resetIndex {
                guard execute("INSERT INTO items_fts(items_fts) VALUES ('delete-all')"),
                      execute("INSERT OR IGNORE INTO items_fts_pending SELECT id FROM items") else { return 0 }
            }
        }
        for victim in victims {
            guard run("DELETE FROM items WHERE id = ?", [.int(victim.id)]), sqlite3_changes(db) == 1 else { return 0 }
        }
        guard execute("COMMIT") else { return 0 }
        committed = true
        if resetIndex { scheduleIndexBackfill() }
        for victim in victims {
            if let name = victim.imageName {
                try? FileManager.default.removeItem(at: imagesDirectory.appending(path: name))
            }
        }
        return victims.count
    }

    /// 删掉数据库里没有引用的图片（比如写完图片还没来得及记录就退出了）。只能在 queue 里调用。
    private func removeOrphanImages() {
        var referenced = Set<String>()
        let selected = run("SELECT image_name FROM items WHERE image_name IS NOT NULL", []) { statement in
            if let name = Self.text(statement, 0) {
                referenced.insert(name)
            }
        }
        guard selected else { return }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: imagesDirectory.path(percentEncoded: false))) ?? []
        for name in files where name.hasSuffix(".png") && !referenced.contains(name) {
            try? FileManager.default.removeItem(at: imagesDirectory.appending(path: name))
        }
    }

    private static func text(_ statement: OpaquePointer, _ column: Int32) -> String? {
        guard let pointer = sqlite3_column_text(statement, column) else { return nil }
        let length = Int(sqlite3_column_bytes(statement, column))
        return String(decoding: UnsafeBufferPointer(start: pointer, count: length), as: UTF8.self)
    }

    private static func item(from statement: OpaquePointer) -> ClipboardItem? {
        guard let kind = text(statement, 1).flatMap(ClipboardItem.Kind.init(rawValue:)) else { return nil }
        return ClipboardItem(id: sqlite3_column_int64(statement, 0),
                             kind: kind,
                             text: text(statement, 2) ?? "",
                             imageName: text(statement, 3),
                             sourceApp: text(statement, 4),
                             createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 5)),
                             usedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 6)),
                             pinned: sqlite3_column_int(statement, 7) != 0,
                             byteSize: Int(sqlite3_column_int64(statement, 8)),
                             recognizedText: text(statement, 9))
    }

    static func escapeLike(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}
