import Foundation

/// 一份本地备份：文稿库在某个时刻的普通文件夹副本（APFS 上是克隆，没改过的文件不占新空间）。
/// 文件夹名就是时间，比如「2026-10-07 21.29.05 +0800」，锁定的后面加「 锁定」。不用 Folio 也能直接打开看。
public struct Backup: Identifiable, Hashable, Sendable {
    public var url: URL
    public var date: Date
    public var isLocked: Bool
    public var id: URL { url }

    public init(url: URL, date: Date, isLocked: Bool) {
        self.url = url
        self.date = date
        self.isLocked = isLocked
    }

    static let lockedSuffix = " 锁定"

    static let nameFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss Z"
        return f
    }()

    static func name(date: Date, locked: Bool) -> String {
        nameFormatter.string(from: date) + (locked ? lockedSuffix : "")
    }

    /// 从文件夹名读回时间和锁定；不认识的名字返回 nil。重名时 Naming 加的「 (2)」忽略。
    public static func parse(_ name: String) -> (date: Date, locked: Bool)? {
        var n = name
        if let r = n.range(of: #" \(\d+\)$"#, options: .regularExpression) { n.removeSubrange(r) }
        let locked = n.hasSuffix(lockedSuffix)
        if locked { n.removeLast(lockedSuffix.count) }
        guard let date = nameFormatter.date(from: n) else { return nil }
        return (date, locked)
    }
}

/// 保留规则（和 Ulysses 一样）：最近 24 个有备份的小时、14 天、26 周各留最新的一份，每月最新的一份永远留。
/// 锁定的永远不清，也不占自动备份的名额。
public enum BackupRetention {
    public struct Policy: Sendable {
        public var hourly = 24
        public var daily = 14
        public var weekly = 26
        public static let ulysses = Policy()
    }

    public static func expired(_ backups: [Backup], policy: Policy = .ulysses, calendar: Calendar = .current) -> [Backup] {
        let auto = backups.filter { !$0.isLocked }.sorted { $0.date > $1.date }
        var iso = calendar
        iso.firstWeekday = 2
        iso.minimumDaysInFirstWeek = 4
        var keep = Set<URL>()

        func apply(_ limit: Int?, _ bucket: (Date) -> DateComponents) {
            var seen = Set<DateComponents>()
            for b in auto {
                let k = bucket(b.date)
                if seen.contains(k) { continue }
                if let limit, seen.count >= limit { break }
                seen.insert(k)
                keep.insert(b.url)
            }
        }
        apply(policy.hourly) { calendar.dateComponents([.year, .month, .day, .hour], from: $0) }
        apply(policy.daily) { calendar.dateComponents([.year, .month, .day], from: $0) }
        apply(policy.weekly) { iso.dateComponents([.yearForWeekOfYear, .weekOfYear], from: $0) }
        apply(nil) { calendar.dateComponents([.year, .month], from: $0) }
        return auto.filter { !keep.contains($0.url) }
    }
}

/// 什么时候该做自动备份：App 开着满 5 分钟后第一份，之后每小时一份。
public enum BackupSchedule {
    public static let warmUp: TimeInterval = 5 * 60
    public static let interval: TimeInterval = 60 * 60

    public static func isDue(last: Date?, activeSince: Date, now: Date,
                             warmUp: TimeInterval = warmUp, interval: TimeInterval = interval) -> Bool {
        guard now.timeIntervalSince(activeSince) >= warmUp else { return false }
        guard let last else { return true }
        return now.timeIntervalSince(last) >= interval
    }
}

/// 备份放在哪、怎么做、怎么清。只读文稿库，往自己的备份目录里写。
public final class BackupStore {
    public let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    /// 新的在前。
    public func list() -> [Backup] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap { name -> Backup? in
            guard !name.hasPrefix("."), let p = Backup.parse(name) else { return nil }
            return Backup(url: folder.appendingPathComponent(name, isDirectory: true), date: p.date, isLocked: p.locked)
        }
        .sorted { $0.date != $1.date ? $0.date > $1.date : $0.url.lastPathComponent > $1.url.lastPathComponent }
    }

    /// 做一份备份。自动备份（locked = false）在文稿库和最近一份一模一样时跳过，返回 nil；手动的总是做，并且锁定。
    @discardableResult
    public func create(from library: URL, locked: Bool = false, now: Date = Date()) throws -> Backup? {
        try prepareFolder()
        if !locked, let latest = list().first, Self.snapshot(of: latest.url) == Self.snapshot(of: library) {
            return nil
        }
        // 先复制到隐藏的临时名，复制完再改成正式名：半路被打断也不会留下一份残缺的「备份」
        let partial = folder.appendingPathComponent(".partial-\(UUID().uuidString)", isDirectory: true)
        var result: Result<Void, Error> = .success(())
        var coordError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: library, options: [], error: &coordError) { src in
            result = Result { try Self.copyTree(from: src, to: partial) { _ in false } }
        }
        do {
            if let coordError { throw coordError }
            try result.get()
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
        let name = Naming.unique(Backup.name(date: now, locked: locked), ext: nil, in: folder)
        let dest = folder.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.moveItem(at: partial, to: dest)
        return Backup(url: dest, date: Backup.parse(name)?.date ?? now, isLocked: locked)
    }

    public func setLocked(_ backup: Backup, _ locked: Bool) throws -> Backup {
        guard backup.isLocked != locked else { return backup }
        let name = Naming.unique(Backup.name(date: backup.date, locked: locked), ext: nil, in: folder)
        let dest = folder.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.moveItem(at: backup.url, to: dest)
        return Backup(url: dest, date: backup.date, isLocked: locked)
    }

    /// 按保留规则清掉过期的自动备份，返回清掉的。
    @discardableResult
    public func prune(calendar: Calendar = .current) throws -> [Backup] {
        let gone = BackupRetention.expired(list(), calendar: calendar)
        for b in gone { try FileManager.default.removeItem(at: b.url) }
        return gone
    }

    public func delete(_ backup: Backup) throws {
        try FileManager.default.removeItem(at: backup.url)
    }

    /// 建目录；备份目录不进 Time Machine / iCloud 设备备份（本地备份本来就是这台设备自己的，和 Ulysses 一样）。
    /// 上次没做完留下的临时目录顺手清掉。
    private func prepareFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var u = folder
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try u.setResourceValues(rv)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(".partial-") {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    // MARK: - 复制 / 比较

    /// 系统自己生成的、或 iCloud 还没下载下来的占位文件，不备份也不算改动。
    static func isJunk(_ name: String) -> Bool {
        name == ".DS_Store" || (name.hasPrefix(".") && name.hasSuffix(".icloud"))
    }

    /// 整棵目录树复制过去（每个文件用 copyItem，APFS 上自动克隆）。skip 收到相对路径。
    static func copyTree(from src: URL, to dst: URL, skip: (String) -> Bool) throws {
        try FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)
        guard let e = FileManager.default.enumerator(atPath: src.path) else { throw CocoaError(.fileReadUnknown) }
        while let rel = e.nextObject() as? String {
            let type = e.fileAttributes?[.type] as? FileAttributeType
            if isJunk((rel as NSString).lastPathComponent) || skip(rel) {
                if type == .typeDirectory { e.skipDescendants() }
                continue
            }
            let to = dst.appendingPathComponent(rel)
            if type == .typeDirectory {
                try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
            } else if type == .typeRegular {
                try FileManager.default.copyItem(at: src.appendingPathComponent(rel), to: to)
            }
        }
    }

    /// 一棵目录树的样子：每个文件的相对路径、大小、修改时间。两边一样就是没改过（复制会原样保留修改时间）。
    static func snapshot(of root: URL) -> [String] {
        guard let e = FileManager.default.enumerator(atPath: root.path) else { return [] }
        var lines: [String] = []
        while let rel = e.nextObject() as? String {
            let attrs = e.fileAttributes ?? [:]
            let type = attrs[.type] as? FileAttributeType
            if isJunk((rel as NSString).lastPathComponent) {
                if type == .typeDirectory { e.skipDescendants() }
                continue
            }
            if type == .typeDirectory {
                lines.append(rel + "/")
            } else if type == .typeRegular {
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? -1
                let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
                lines.append("\(rel)\t\(size)\t\(mtime)")
            }
        }
        return lines.sorted()
    }
}

// MARK: - 从备份恢复

extension LibraryStore {
    /// 把备份里的一篇 / 一个分组 / 整份备份恢复进文稿库。只往里添，不覆盖现有的：
    /// 单篇和分组放回原来所在的组（那个组没了就放文稿库根），重名自动编号，关键词等附注跟着回来；
    /// 整份备份变成文稿库根下的一个新分组「从备份恢复 …」（不含当时的废纸篓）。
    @discardableResult
    public func restore(fromBackup item: URL, backupRoot: URL) throws -> URL {
        let whole = item.standardizedFileURL.path == backupRoot.standardizedFileURL.path
        let isFolder = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true

        var folder = root
        let stem: String
        if whole {
            let date = Backup.parse(backupRoot.lastPathComponent)?.date ?? Date()
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd HH.mm"
            stem = "从备份恢复 " + f.string(from: date)
        } else {
            let base = backupRoot.standardizedFileURL.pathComponents
            let parent = item.deletingLastPathComponent().standardizedFileURL.pathComponents
            var candidate = root
            for part in parent.dropFirst(base.count) { candidate.appendPathComponent(part, isDirectory: true) }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue { folder = candidate }
            stem = isFolder ? item.lastPathComponent : item.deletingPathExtension().lastPathComponent
        }
        let ext = isFolder || item.pathExtension.isEmpty ? nil : item.pathExtension
        let dest = folder.appendingPathComponent(Naming.unique(stem, ext: ext, in: folder), isDirectory: isFolder)

        var result: Result<Void, Error> = .success(())
        var coordError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: dest, options: [], error: &coordError) { to in
            result = Result {
                if isFolder {
                    try BackupStore.copyTree(from: item, to: to) { rel in
                        whole && (rel == Self.trashFolderName || rel.hasPrefix(Self.trashFolderName + "/"))
                    }
                } else {
                    try FileManager.default.copyItem(at: item, to: to)
                }
            }
        }
        if let coordError { throw coordError }
        try result.get()

        let meta = isFolder ? nil : (readManifest(item.deletingLastPathComponent())["sheets"] as? [String: Any])?[item.lastPathComponent]
        try editManifest(folder) { m in
            var order = try visibleOrder(folder, manifest: m)
            if isFolder {
                let key = dest.lastPathComponent + "/"
                order.removeAll { $0 == key }
                let lastFolder = order.lastIndex { $0.hasSuffix("/") } ?? -1
                order.insert(key, at: lastFolder + 1)
            } else {
                order.removeAll { $0 == dest.lastPathComponent }
                order.insert(dest.lastPathComponent, at: 0)
            }
            m["order"] = order
            if let meta {
                var sheets = m["sheets"] as? [String: Any] ?? [:]
                sheets[dest.lastPathComponent] = meta
                m["sheets"] = sheets
            }
        }
        return dest
    }
}
