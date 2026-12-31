import AppKit
import SQLite3
import XCTest
@testable import Pop

final class ClipboardStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "pop-clipboard-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func text(_ value: String, source: String? = nil) -> ClipboardCapture {
        ClipboardCapture(kind: .text, text: value, sourceApp: source)
    }

    func testDamagedDatabaseIsSetAsideAndRebuilt() throws {
        let images = directory.appending(path: "Images", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        let garbage = Data("这不是一个数据库".utf8) + Data(repeating: 0x5A, count: 4096)
        try garbage.write(to: directory.appending(path: "history.sqlite"))
        try Data([1, 2, 3]).write(to: images.appending(path: "old.png"))

        let store = ClipboardStore(directory: directory)
        XCTAssertNil(store.openError)
        XCTAssertTrue(store.isAvailable)
        let name = try XCTUnwrap(store.damagedCopyName)
        XCTAssertTrue(name.hasPrefix("history-损坏-") && name.hasSuffix(".sqlite"), name)
        XCTAssertEqual(try Data(contentsOf: directory.appending(path: name)), garbage)
        let stamp = name.dropFirst("history-损坏-".count).dropLast(".sqlite".count)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appending(path: "Images-损坏-\(stamp)/old.png").path(percentEncoded: false)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: images.appending(path: "old.png").path(percentEncoded: false)))

        let id = try XCTUnwrap(store.add(text("重新开始")))
        XCTAssertEqual(ClipboardStore(directory: directory).items().map(\.id), [id])
        // 另存的文件还在就一直提示，删掉以后不再提示
        XCTAssertEqual(ClipboardStore(directory: directory).damagedCopyName, name)
        try FileManager.default.removeItem(at: directory.appending(path: name))
        XCTAssertNil(ClipboardStore(directory: directory).damagedCopyName)
    }

    func testDeletedTextDoesNotStayInTheDatabaseFiles() throws {
        let store = ClipboardStore(directory: directory)
        let trigram = "🔦🎺🧪"
        let marker = "\(trigram)-pop-secret-\(UUID().uuidString)"
        let id = try XCTUnwrap(store.add(text(marker)))
        _ = try XCTUnwrap(store.add(text("留下来的")))
        store.delete(id: id)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("history.sqlite") }
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let data = try Data(contentsOf: file)
            XCTAssertNil(data.range(of: Data(marker.utf8)), file.lastPathComponent)
            XCTAssertNil(data.range(of: Data(trigram.utf8)), file.lastPathComponent)
        }
        XCTAssertEqual(store.items().map(\.text), ["留下来的"])
    }

    func testAddDeduplicateAndSearch() throws {
        let store = ClipboardStore(directory: directory)
        XCTAssertTrue(store.isAvailable)
        XCTAssertNil(store.openError)
        let start = Date(timeIntervalSince1970: 1_000_000)

        let first = try XCTUnwrap(store.add(text("hello world", source: "com.apple.TextEdit"), at: start))
        let second = try XCTUnwrap(store.add(text("second"), at: start + 10))
        XCTAssertNotEqual(first, second)

        // 同样的内容再复制一次：不新增，只把它挪到最前面，来源保持原来的
        XCTAssertEqual(store.add(text("hello world"), at: start + 20), first)
        let items = store.items()
        XCTAssertEqual(items.map(\.text), ["hello world", "second"])
        XCTAssertEqual(items.first?.sourceApp, "com.apple.TextEdit")
        XCTAssertEqual(items.first?.createdAt, start)
        XCTAssertEqual(items.first?.usedAt, start + 20)

        XCTAssertEqual(store.items(matching: "WORLD").map(\.text), ["hello world"])
        XCTAssertEqual(store.items(matching: "100%").count, 0)
        XCTAssertEqual(store.items(limit: 1).count, 1)
        XCTAssertEqual(store.statistics().count, 2)
        XCTAssertEqual(store.statistics().bytes, "hello world".utf8.count + "second".utf8.count)

        // 重新打开数据库，记录还在
        XCTAssertEqual(ClipboardStore(directory: directory).items().map(\.id), items.map(\.id))
    }

    func testTextWithZerosRoundTripsAndDeduplicatesAfterReopen() throws {
        let values = ["", "\0", "\0leading", "middle\0suffix", "trailing\0", "\0\0",
                      "same\0one", "same\0two", "中文🙂e\u{301}\0尾"]
        func write() throws -> [Int64] {
            let store = ClipboardStore(directory: directory)
            return try values.map { try XCTUnwrap(store.add(text($0))) }
        }
        let ids = try write()
        let reopened = ClipboardStore(directory: directory)
        for (id, value) in zip(ids, values) {
            let item = try XCTUnwrap(reopened.item(id: id))
            XCTAssertEqual(Data(item.text.utf8), Data(value.utf8))
            XCTAssertEqual(item.byteSize, value.utf8.count)
            XCTAssertEqual(reopened.add(text(value)), id)
        }
        XCTAssertEqual(reopened.statistics().count, values.count)
        XCTAssertEqual(reopened.statistics().bytes, values.reduce(0) { $0 + $1.utf8.count })
    }

    func testRecognizedTextWithZerosSurvivesReopen() throws {
        let store = ClipboardStore(directory: directory)
        let image = ClipboardCapture(kind: .image, text: "", imagePNG: Data([0x89, 0x50, 0x4E, 0x47]))
        let id = try XCTUnwrap(store.add(image))
        let recognized = "\0识别🙂\0结果\0"
        store.setRecognizedText(recognized, id: id)
        let reopened = ClipboardStore(directory: directory)
        let read = try XCTUnwrap(reopened.item(id: id)?.recognizedText)
        XCTAssertEqual(Data(read.utf8), Data(recognized.utf8))
        XCTAssertTrue(reopened.imagesWithoutRecognizedText(limit: 10).isEmpty)
    }

    func testCleanupKeepsPinnedItems() throws {
        let store = ClipboardStore(directory: directory)
        let start = Date(timeIntervalSince1970: 2_000_000)
        for index in 0..<5 {
            store.add(text("item \(index)"), at: start + Double(index))
        }
        let oldest = try XCTUnwrap(store.items().last)
        XCTAssertEqual(oldest.text, "item 0")
        store.setPinned(true, id: oldest.id)

        // 最多保留 2 条（固定的不算）
        XCTAssertEqual(store.cleanup(retentionDays: 0, maxItems: 2, now: start + 10), 2)
        XCTAssertEqual(store.items().map(\.text), ["item 0", "item 4", "item 3"])

        // 超过 1 天的删掉，固定的保留
        XCTAssertEqual(store.cleanup(retentionDays: 1, maxItems: 100, now: start + 2 * 86_400), 2)
        XCTAssertEqual(store.items().map(\.text), ["item 0"])

        store.clear(keepPinned: true)
        XCTAssertEqual(store.items().map(\.text), ["item 0"])
        store.clear(keepPinned: false)
        XCTAssertTrue(store.items().isEmpty)
    }

    func testImagesAndFiles() throws {
        let store = ClipboardStore(directory: directory)
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
        let imageID = try XCTUnwrap(store.add(ClipboardCapture(kind: .image, text: "", imagePNG: png, sourceApp: nil)))
        let image = try XCTUnwrap(store.item(id: imageID))
        let imageURL = try XCTUnwrap(store.imageURL(for: image))
        XCTAssertEqual(try Data(contentsOf: imageURL), png)
        XCTAssertEqual(image.byteSize, png.count)
        // 同一张图不会存两份
        XCTAssertEqual(store.add(ClipboardCapture(kind: .image, text: "", imagePNG: png, sourceApp: nil)), imageID)
        let imageFiles = try FileManager.default.contentsOfDirectory(atPath: store.imagesDirectory.path(percentEncoded: false))
        XCTAssertEqual(imageFiles.count, 1)

        store.delete(id: imageID)
        XCTAssertNil(store.item(id: imageID))
        XCTAssertFalse(FileManager.default.fileExists(atPath: imageURL.path(percentEncoded: false)))

        let files = ClipboardMonitor.capture(.files([URL(fileURLWithPath: "/tmp/a.txt"), URL(fileURLWithPath: "/tmp/b c.txt")]), sourceApp: nil)
        XCTAssertEqual(files?.text, "/tmp/a.txt\n/tmp/b c.txt")
        let fileID = try XCTUnwrap(store.add(try XCTUnwrap(files)))
        XCTAssertEqual(store.item(id: fileID)?.fileURLs.map(\.lastPathComponent), ["a.txt", "b c.txt"])
    }

    private func database(_ store: ClipboardStore, execute sql: String) throws {
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open(store.directory.appending(path: "history.sqlite").path, &connection), SQLITE_OK)
        let handle = try XCTUnwrap(connection)
        defer { sqlite3_close(handle) }
        XCTAssertEqual(sqlite3_exec(handle, sql, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(handle)))
    }

    private func databaseInteger(_ sql: String) throws -> Int64 {
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open(directory.appending(path: "history.sqlite").path, &connection), SQLITE_OK)
        let handle = try XCTUnwrap(connection)
        defer { sqlite3_close(handle) }
        var prepared: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(handle, sql, -1, &prepared, nil), SQLITE_OK, String(cString: sqlite3_errmsg(handle)))
        let statement = try XCTUnwrap(prepared)
        defer { sqlite3_finalize(statement) }
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        return sqlite3_column_int64(statement, 0)
    }

    func testIndexedSearchKeepsLiteralSubstringAndOrderingRules() throws {
        let store = ClipboardStore(directory: directory)
        XCTAssertEqual(try databaseInteger("PRAGMA user_version"), 3)
        XCTAssertEqual(try databaseInteger("SELECT v FROM items_fts_config WHERE k='secure-delete'"), 1)
        let first = try XCTUnwrap(store.add(text("abc-剪贴板-XYZ 😃星星 100%_\\ a\"b OR * ÄBC")))
        let second = try XCTUnwrap(store.add(text("ABC-剪贴板-xyz"), at: .distantFuture))
        _ = try XCTUnwrap(store.add(text("abc-其他-xyz 100xy\\ a b")))
        store.setPinned(true, id: first)
        XCTAssertEqual(store.items(matching: " ABC-剪贴板-xyz ").map(\.id), [first, second])
        XCTAssertEqual(store.items(matching: "剪贴板", limit: 1).map(\.id), [first])
        XCTAssertEqual(store.items(matching: "贴板").map(\.id), [first, second])
        for keyword in ["😃星星", "100%_\\", "a\"b", "OR *", "ÄBC"] {
            XCTAssertEqual(store.items(matching: keyword).map(\.id), [first], keyword)
        }
        XCTAssertTrue(store.items(matching: "äbc").isEmpty)
        XCTAssertTrue(store.items(matching: "abc-剪贴板-xyz", limit: 0).isEmpty)
    }

    func testIndexTracksOCRReplacementsAndDeletionAcrossReopen() throws {
        let store = ClipboardStore(directory: directory)
        let saved = try image(store, value: 7)
        store.setRecognizedText("图片文字", id: saved.id)
        XCTAssertEqual(store.items(matching: "片文字").map(\.id), [saved.id])
        store.setRecognizedText("新识别结果", id: saved.id)
        XCTAssertEqual(try databaseInteger("SELECT count(*) FROM items_fts WHERE items_fts MATCH '片文字'"), 0)
        let reopened = ClipboardStore(directory: directory)
        XCTAssertEqual(reopened.items(matching: "识别结").map(\.id), [saved.id])
        reopened.delete(id: saved.id)
        XCTAssertEqual(try databaseInteger("SELECT count(*) FROM items_fts WHERE items_fts MATCH '识别结'"), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: saved.url.path))
    }

    private func image(_ store: ClipboardStore, value: UInt8) throws -> (id: Int64, url: URL, data: Data) {
        let data = Data([0x89, 0x50, 0x4e, 0x47, value])
        let id = try XCTUnwrap(store.add(ClipboardCapture(kind: .image, text: "", imagePNG: data)))
        let item = try XCTUnwrap(store.item(id: id))
        return (id, try XCTUnwrap(store.imageURL(for: item)), data)
    }

    func testFailedDeleteKeepsItsReferencedImageAndCanRetry() throws {
        let store = ClipboardStore(directory: directory)
        let saved = try image(store, value: 1)
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open(directory.appending(path: "history.sqlite").path, &connection), SQLITE_OK)
        let handle = try XCTUnwrap(connection)
        defer { sqlite3_close(handle) }
        XCTAssertEqual(sqlite3_exec(handle, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
        store.delete(id: saved.id)
        XCTAssertNotNil(store.item(id: saved.id))
        XCTAssertEqual(try Data(contentsOf: saved.url), saved.data)
        XCTAssertEqual(sqlite3_exec(handle, "ROLLBACK", nil, nil, nil), SQLITE_OK)
        store.delete(id: saved.id)
        XCTAssertNil(store.item(id: saved.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: saved.url.path))
    }

    func testFailedBatchDeleteRollsBackRowsAndKeepsEveryImage() throws {
        let store = ClipboardStore(directory: directory)
        let first = try image(store, value: 1)
        let second = try image(store, value: 2)
        try database(store, execute: """
            CREATE TRIGGER refuse_delete BEFORE DELETE ON items WHEN old.id = \(second.id)
            BEGIN SELECT RAISE(ABORT, 'fixture delete failure'); END;
            """)
        XCTAssertEqual(store.cleanup(retentionDays: 0, maxItems: 0), 0)
        XCTAssertEqual(Set(store.items().map(\.id)), [first.id, second.id])
        XCTAssertEqual(try Data(contentsOf: first.url), first.data)
        XCTAssertEqual(try Data(contentsOf: second.url), second.data)
        try database(store, execute: "DROP TRIGGER refuse_delete")
        XCTAssertEqual(store.cleanup(retentionDays: 0, maxItems: 0), 2)
        XCTAssertTrue(store.items().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.url.path))
    }

    func testIgnoredDeleteDoesNotRemoveTheImage() throws {
        let store = ClipboardStore(directory: directory)
        let saved = try image(store, value: 1)
        try database(store, execute: """
            CREATE TRIGGER ignore_delete BEFORE DELETE ON items
            BEGIN SELECT RAISE(IGNORE); END;
            """)
        store.clear(keepPinned: false)
        XCTAssertNotNil(store.item(id: saved.id))
        XCTAssertEqual(try Data(contentsOf: saved.url), saved.data)
    }

    func testFailedReferenceQueryKeepsImages() throws {
        let store = ClipboardStore(directory: directory)
        let saved = try image(store, value: 1)
        try database(store, execute: "ALTER TABLE items RENAME TO unavailable_items")
        store.clear(keepPinned: false)
        XCTAssertEqual(try Data(contentsOf: saved.url), saved.data)
        try database(store, execute: "ALTER TABLE unavailable_items RENAME TO items")
        XCTAssertNotNil(store.item(id: saved.id))
    }

    func testFailedImageInsertRemovesOnlyItsNewFile() throws {
        let store = ClipboardStore(directory: directory)
        let saved = try image(store, value: 1)
        try database(store, execute: """
            CREATE TRIGGER refuse_insert BEFORE INSERT ON items
            BEGIN SELECT RAISE(ABORT, 'fixture insert failure'); END;
            """)
        XCTAssertNil(store.add(ClipboardCapture(kind: .image, text: "", imagePNG: Data([1, 2, 3]))))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.imagesDirectory.path), [saved.url.lastPathComponent])
        XCTAssertEqual(try Data(contentsOf: saved.url), saved.data)
        try database(store, execute: "DROP TRIGGER refuse_insert")
        XCTAssertNotNil(store.add(text("retry")))
    }

    func testSkipsTwoFactorLinks() {
        // 两步验证的链接里写着密钥：剪贴板历史不记
        XCTAssertTrue(ClipboardMonitor.containsSecretLink("扫到的 OTPAUTH://totp/a?secret=JBSWY3DPEHPK3PXP"))
        XCTAssertTrue(ClipboardMonitor.containsSecretLink("otpauth-migration://offline?data=abc"))
        XCTAssertFalse(ClipboardMonitor.containsSecretLink("https://example.com/otpauth"))
    }

    func testCaptureHashDistinguishesKinds() {
        let asText = ClipboardCapture(kind: .text, text: "/tmp/a", sourceApp: nil)
        let asFiles = ClipboardCapture(kind: .files, text: "/tmp/a", sourceApp: nil)
        XCTAssertNotEqual(asText.hash, asFiles.hash)
        XCTAssertEqual(asText.hash, ClipboardCapture(kind: .text, text: "/tmp/a", sourceApp: "other").hash)
        XCTAssertEqual(ClipboardStore.escapeLike("50%_\\"), "50\\%\\_\\\\")
    }

    func testImagesAreFoundByTheirText() throws {
        let store = ClipboardStore(directory: directory)
        let png = try XCTUnwrap(Self.renderText("HELLO POP 2026"))
        let id = try XCTUnwrap(store.add(ClipboardCapture(kind: .image, text: "", imagePNG: png)))
        XCTAssertEqual(store.imagesWithoutRecognizedText(limit: 10).map(\.id), [id])
        XCTAssertTrue(store.items(matching: "hello").isEmpty)

        // 在本机识别图片里的文字，之后搜索能找到这张图
        ClipboardImageIndex.backfill(store: store)
        XCTAssertTrue(store.imagesWithoutRecognizedText(limit: 10).isEmpty)
        XCTAssertEqual(store.items(matching: "hello").map(\.id), [id])
        XCTAssertEqual(store.item(id: id)?.recognizedText?.uppercased().contains("POP"), true)

        // 识别过的不再识别
        store.setRecognizedText("", id: id)
        ClipboardImageIndex.index(png: png, id: id, store: store)
        XCTAssertEqual(store.item(id: id)?.recognizedText, "")
    }

    private func createLegacyDatabase(_ setup: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var handle: OpaquePointer?
        let path = directory.appending(path: "history.sqlite").path(percentEncoded: false)
        XCTAssertEqual(sqlite3_open(path, &handle), SQLITE_OK)
        let old = """
            CREATE TABLE items (id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, text TEXT NOT NULL DEFAULT '',
                image_name TEXT, hash TEXT NOT NULL UNIQUE, source_app TEXT, created_at REAL NOT NULL, used_at REAL NOT NULL,
                pinned INTEGER NOT NULL DEFAULT 0, byte_size INTEGER NOT NULL DEFAULT 0);
            \(setup)
            """
        XCTAssertEqual(sqlite3_exec(handle, old, nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)
    }

    func testMigratesTheFirstSchema() throws {
        try createLegacyDatabase("""
            INSERT INTO items (kind, text, hash, created_at, used_at) VALUES ('text', '旧的记录', 'text:old', 1, 1);
            PRAGMA user_version = 1;
            """)
        let store = ClipboardStore(directory: directory)
        XCTAssertEqual(store.items().map(\.text), ["旧的记录"])
        XCTAssertNil(store.items().first?.recognizedText)
        XCTAssertEqual(store.items(matching: "旧的").count, 1)
        XCTAssertEqual(store.items(matching: "的记录").count, 1)
        XCTAssertEqual(try databaseInteger("PRAGMA user_version"), 3)
    }

    func testFailedIndexMigrationLeavesTheOriginalDatabaseUsable() throws {
        try createLegacyDatabase("""
            ALTER TABLE items ADD COLUMN recognized_text TEXT;
            CREATE TABLE items_fts_pending (id INTEGER PRIMARY KEY);
            INSERT INTO items (kind, text, hash, created_at, used_at) VALUES ('text', '旧的记录', 'text:old', 1, 1);
            PRAGMA user_version = 2;
            """)
        let store = ClipboardStore(directory: directory)
        XCTAssertEqual(try databaseInteger("PRAGMA user_version"), 2)
        XCTAssertEqual(try databaseInteger("SELECT count(*) FROM sqlite_master WHERE name='items_fts'"), 0)
        XCTAssertEqual(store.items(matching: "的记录").count, 1)
        let newID = try XCTUnwrap(store.add(text("新的记录")))
        store.delete(id: newID)
        XCTAssertEqual(store.items().map(\.text), ["旧的记录"])
    }

    func testSearchWhileMigrating5000ItemsAndAfterBulkDeletion() async throws {
        try createLegacyDatabase("""
            ALTER TABLE items ADD COLUMN recognized_text TEXT;
            WITH RECURSIVE ids(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM ids WHERE i<5000)
            INSERT INTO items (kind, text, hash, created_at, used_at, pinned, recognized_text)
                SELECT 'text', '历史记录' || i, 'text:' || i, i, i, i=1, '图片识别第' || i || '项' FROM ids;
            PRAGMA user_version = 2;
            """)
        let store = ClipboardStore(directory: directory)
        let oldest = await store.searchItems(matching: "识别第1项")
        XCTAssertEqual(oldest.map(\.id), [1])
        store.setRecognizedText("迁移中更新", id: 2)
        store.delete(id: 3)
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while try databaseInteger("SELECT count(*) FROM items_fts_pending") > 0 {
            guard ContinuousClock.now < deadline else { return XCTFail("旧记录索引未完成") }
            try await Task.sleep(for: .milliseconds(20))
        }
        try database(store, execute: "INSERT INTO items_fts(items_fts, rank) VALUES ('integrity-check', 1)")
        let updated = await store.searchItems(matching: "迁移中更新")
        XCTAssertEqual(updated.map(\.id), [2])
        let newest = await store.searchItems(matching: "记录5000")
        XCTAssertEqual(newest.map(\.id), [5000])
        let limited = await store.searchItems(matching: "历史记录", limit: 3)
        XCTAssertEqual(limited.map(\.id), [1, 5000, 4999])
        store.clear(keepPinned: true)
        XCTAssertEqual(store.items(matching: "历史记录").map(\.id), [1])
        XCTAssertEqual(try databaseInteger("SELECT count(*) FROM items_fts WHERE items_fts MATCH '历史记'"), 1)
    }

    /// 白底黑字的一张图
    private static func renderText(_ text: String) -> Data? {
        let size = CGSize(width: 640, height: 140)
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 56, weight: .bold),
                                                      .foregroundColor: NSColor.black]).draw(at: CGPoint(x: 24, y: 36))
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}
