import Foundation
import Testing
@testable import FolioKit

@Suite("备份保留规则")
struct BackupRetentionTests {
    var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }()

    func at(_ s: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: s)!
    }

    func backup(_ s: String, locked: Bool = false) -> Backup {
        Backup(url: URL(fileURLWithPath: "/b/\(s)"), date: at(s), isLocked: locked)
    }

    func kept(_ all: [Backup]) -> Set<String> {
        let gone = Set(BackupRetention.expired(all, calendar: calendar).map(\.url))
        return Set(all.filter { !gone.contains($0.url) }.map { $0.url.lastPathComponent })
    }

    @Test func 同一小时里只留最新一份() {
        var all: [Backup] = []
        for h in 10...12 { for m in stride(from: 0, to: 60, by: 10) { all.append(backup(String(format: "2026-10-07 %02d:%02d", h, m))) } }
        #expect(kept(all) == ["2026-10-07 10:50", "2026-10-07 11:50", "2026-10-07 12:50"])
    }

    @Test func 每小时的只留最近24个() {
        // 10-05 00:30 到 10-06 05:30，每小时一份，共 30 份；前 6 份的那天还有更晚的、同一周也有更晚的
        var all: [Backup] = []
        var d = at("2026-10-05 00:30")
        for _ in 0..<30 {
            all.append(Backup(url: URL(fileURLWithPath: "/b/\(d.timeIntervalSince1970)"), date: d, isLocked: false))
            d = d.addingTimeInterval(3600)
        }
        let gone = BackupRetention.expired(all, calendar: calendar).map(\.date).sorted()
        #expect(gone == Array(all.prefix(6).map(\.date)))
    }

    @Test func 每天每周每月各有各的保留() {
        // 8-29 到 10-07 每天中午一份（40 份）
        var all: [Backup] = []
        var d = at("2026-08-29 12:00")
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        f.dateFormat = "MM-dd"
        for _ in 0..<40 {
            all.append(Backup(url: URL(fileURLWithPath: "/b/\(f.string(from: d))"), date: d, isLocked: false))
            d = d.addingTimeInterval(86400)
        }
        let k = kept(all)
        // 最近 24 份（有备份的 24 个小时）：9-14 到 10-07
        #expect(k.contains("09-14") && k.contains("10-07"))
        #expect(!k.contains("09-12"))
        // 每周最新：8-30（周日）、9-06、9-13
        #expect(k.contains("08-30") && k.contains("09-06") && k.contains("09-13"))
        // 每月最新：8-31（它那周更晚的是 9-06，只有按月才留得住）
        #expect(k.contains("08-31"))
        #expect(!k.contains("08-29") && !k.contains("09-01") && !k.contains("09-07"))
        #expect(k.count == 28)
    }

    @Test func 锁定的永远不清_也不占自动备份的名额() {
        let all = [backup("2026-10-07 10:10", locked: true), backup("2026-10-07 10:20"), backup("2026-10-07 10:30")]
        #expect(kept(all) == ["2026-10-07 10:10", "2026-10-07 10:30"])
    }

    @Test func 开满五分钟才备份_之后每小时一次() {
        let start = at("2026-10-07 10:00")
        #expect(!BackupSchedule.isDue(last: nil, activeSince: start, now: at("2026-10-07 10:04")))
        #expect(BackupSchedule.isDue(last: nil, activeSince: start, now: at("2026-10-07 10:05")))
        #expect(!BackupSchedule.isDue(last: at("2026-10-07 09:30"), activeSince: start, now: at("2026-10-07 10:20")))
        #expect(BackupSchedule.isDue(last: at("2026-10-07 09:30"), activeSince: start, now: at("2026-10-07 10:30")))
    }
}

@Suite("备份与恢复")
struct BackupStoreTests {
    let base: URL
    let library: URL
    let backups: BackupStore

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("folio-backup-\(UUID().uuidString)")
        library = base.appendingPathComponent("Folio", isDirectory: true)
        try FileManager.default.createDirectory(at: library.appendingPathComponent("小说/第一卷"), withIntermediateDirectories: true)
        try "# 一\n正文".write(to: library.appendingPathComponent("小说/第一卷/一.md"), atomically: true, encoding: .utf8)
        try "# 二".write(to: library.appendingPathComponent("小说/第一卷/二.md"), atomically: true, encoding: .utf8)
        try #"{"order":["二.md","一.md"],"sheets":{"一.md":{"keywords":["初稿"]}}}"#
            .write(to: library.appendingPathComponent("小说/第一卷/.folio.json"), atomically: true, encoding: .utf8)
        try "随手记".write(to: library.appendingPathComponent("随手记.md"), atomically: true, encoding: .utf8)
        try "x".write(to: library.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: library.appendingPathComponent(".folio-trash/abc"), withIntermediateDirectories: true)
        try "删掉的".write(to: library.appendingPathComponent(".folio-trash/abc/删掉的.md"), atomically: true, encoding: .utf8)
        backups = BackupStore(folder: base.appendingPathComponent("Backups.noindex", isDirectory: true))
    }

    func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    func keywords(_ name: String, in folder: URL) -> [String]? {
        LibraryIndex.entries(inFolder: folder).first { $0.url.lastPathComponent == name }?.meta.keywords
    }

    @Test func 备份是一份普通文件夹副本() throws {
        let b = try #require(try backups.create(from: library))
        #expect(try text(b.url.appendingPathComponent("小说/第一卷/一.md")) == "# 一\n正文")
        #expect(FileManager.default.fileExists(atPath: b.url.appendingPathComponent("小说/第一卷/.folio.json").path))
        #expect(FileManager.default.fileExists(atPath: b.url.appendingPathComponent(".folio-trash/abc/删掉的.md").path))
        #expect(!FileManager.default.fileExists(atPath: b.url.appendingPathComponent(".DS_Store").path))
        #expect(backups.list().map(\.url) == [b.url])
        #expect(!b.isLocked)
    }

    @Test func 备份目录不进系统备份() throws {
        _ = try backups.create(from: library)
        let v = try backups.folder.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(v.isExcludedFromBackup == true)
    }

    @Test func 文稿库没变就不重复备份() throws {
        #expect(try backups.create(from: library, now: Date(timeIntervalSinceNow: -7200)) != nil)
        #expect(try backups.create(from: library) == nil)
        #expect(backups.list().count == 1)
    }

    @Test func 改了一篇再备份就有新的() throws {
        _ = try backups.create(from: library, now: Date(timeIntervalSinceNow: -7200))
        try "# 一\n改过了".write(to: library.appendingPathComponent("小说/第一卷/一.md"), atomically: true, encoding: .utf8)
        let b = try #require(try backups.create(from: library))
        #expect(try text(b.url.appendingPathComponent("小说/第一卷/一.md")) == "# 一\n改过了")
        #expect(backups.list().count == 2)
        #expect(backups.list().first?.url == b.url)
    }

    @Test func 手动备份没变也做_并且锁定() throws {
        _ = try backups.create(from: library, now: Date(timeIntervalSinceNow: -7200))
        let b = try #require(try backups.create(from: library, locked: true))
        #expect(b.isLocked)
        #expect(backups.list().count == 2)
    }

    @Test func 同一秒做两份也不会撞名() throws {
        let now = Date()
        _ = try backups.create(from: library, locked: true, now: now)
        _ = try backups.create(from: library, locked: true, now: now)
        #expect(backups.list().count == 2)
    }

    @Test func 名字里读回时间和锁定() throws {
        let now = Date(timeIntervalSince1970: 1_791_000_000)
        let b = try #require(try backups.create(from: library, locked: true, now: now))
        let listed = try #require(backups.list().first)
        #expect(listed.date == now)
        #expect(listed.isLocked)
        #expect(listed.url == b.url)
    }

    @Test func 锁定和解锁() throws {
        let b = try #require(try backups.create(from: library))
        let locked = try backups.setLocked(b, true)
        #expect(locked.isLocked)
        #expect(backups.list().first?.isLocked == true)
        let unlocked = try backups.setLocked(locked, false)
        #expect(!unlocked.isLocked)
        #expect(backups.list().map(\.url) == [unlocked.url])
    }

    @Test func 清理过期的_锁定的留着() throws {
        let t = Date(timeIntervalSince1970: 1_791_000_000)
        _ = try backups.create(from: library, locked: true, now: t)
        try "a".write(to: library.appendingPathComponent("随手记.md"), atomically: true, encoding: .utf8)
        _ = try backups.create(from: library, now: t.addingTimeInterval(60))
        try "b".write(to: library.appendingPathComponent("随手记.md"), atomically: true, encoding: .utf8)
        let newest = try #require(try backups.create(from: library, now: t.addingTimeInterval(120)))
        let removed = try backups.prune()
        #expect(removed.count == 1)
        #expect(backups.list().count == 2)
        #expect(backups.list().first?.url == newest.url)
    }

    @Test func 删除一份备份() throws {
        let b = try #require(try backups.create(from: library))
        try backups.delete(b)
        #expect(backups.list().isEmpty)
    }

    // MARK: - 恢复（只往文稿库里添，不覆盖现有的）

    @Test func 恢复单篇_放回原来的组_重名加编号_附注跟着回来() throws {
        let b = try #require(try backups.create(from: library))
        let store = LibraryStore(root: library)
        let restored = try store.restore(fromBackup: b.url.appendingPathComponent("小说/第一卷/一.md"), backupRoot: b.url)
        #expect(restored.lastPathComponent == "一 (2).md")
        #expect(restored.deletingLastPathComponent().lastPathComponent == "第一卷")
        #expect(try text(restored) == "# 一\n正文")
        #expect(keywords(restored.lastPathComponent, in: restored.deletingLastPathComponent()) == ["初稿"])
        // 排在组里最前面，好找
        #expect(try LibraryScanner.contents(of: restored.deletingLastPathComponent()).sheets.first?.lastPathComponent == "一 (2).md")
    }

    @Test func 原来的组没了就放到文稿库根() throws {
        let b = try #require(try backups.create(from: library))
        try FileManager.default.removeItem(at: library.appendingPathComponent("小说"))
        let restored = try LibraryStore(root: library).restore(fromBackup: b.url.appendingPathComponent("小说/第一卷/二.md"), backupRoot: b.url)
        #expect(restored.deletingLastPathComponent().standardizedFileURL == library.standardizedFileURL)
        #expect(restored.lastPathComponent == "二.md")
    }

    @Test func 恢复整个分组_连子分组和附注() throws {
        let b = try #require(try backups.create(from: library))
        let restored = try LibraryStore(root: library).restore(fromBackup: b.url.appendingPathComponent("小说"), backupRoot: b.url)
        #expect(restored.lastPathComponent == "小说 (2)")
        #expect(try text(restored.appendingPathComponent("第一卷/一.md")) == "# 一\n正文")
        #expect(keywords("一.md", in: restored.appendingPathComponent("第一卷")) == ["初稿"])
    }

    @Test func 恢复整份备份_成为一个新分组_不含废纸篓() throws {
        let b = try #require(try backups.create(from: library, now: Date(timeIntervalSince1970: 1_791_000_000)))
        let restored = try LibraryStore(root: library).restore(fromBackup: b.url, backupRoot: b.url)
        #expect(restored.deletingLastPathComponent().standardizedFileURL == library.standardizedFileURL)
        #expect(restored.lastPathComponent.hasPrefix("从备份恢复 "))
        #expect(try text(restored.appendingPathComponent("随手记.md")) == "随手记")
        #expect(!FileManager.default.fileExists(atPath: restored.appendingPathComponent(".folio-trash").path))
        #expect(try LibraryScanner.contents(of: library).folders.map(\.lastPathComponent).contains(restored.lastPathComponent))
    }
}
