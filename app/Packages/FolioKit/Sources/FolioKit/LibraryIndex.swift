import Foundation

/// 写作目标（Ulysses 的 goal 附件原样搬过来的字段名）。
public struct SheetGoal: Hashable, Sendable {
    public enum Metric: String, Sendable, CaseIterable {
        case characters, charactersWithoutSpaces, words, sentences, paragraphs, lines, pages, readingTime
    }

    public enum Kind: String, Sendable, CaseIterable {
        case about, atLeast = "at_least", atMost = "at_most"
    }

    public var target: Int
    public var metric: Metric
    public var kind: Kind

    public init(target: Int, metric: Metric, kind: Kind) {
        self.target = target
        self.metric = metric
        self.kind = kind
    }

    init?(_ dict: [String: Any]) {
        guard let t = (dict["targetResult"] as? String).flatMap(Int.init) ?? dict["targetResult"] as? Int else { return nil }
        target = t
        metric = (dict["counterIdentifier"] as? String).flatMap(Metric.init(rawValue:)) ?? .characters
        kind = (dict["goalType"] as? String).flatMap(Kind.init(rawValue:)) ?? .about
    }

    public var dictionary: [String: Any] {
        ["targetResult": String(target), "counterIdentifier": metric.rawValue, "goalType": kind.rawValue]
    }
}

/// 一篇文稿在 .folio.json 里的附加信息。
public struct SheetMeta: Hashable, Sendable {
    public var keywords: [String]
    public var notes: [String]
    public var favorite: Bool
    public var material: Bool
    public var goal: SheetGoal?
    /// 长篇四层里当哪种设定（background / storyline / characters），没标是 nil
    public var aiRole: String?

    public init(_ dict: [String: Any]) {
        keywords = dict["keywords"] as? [String] ?? []
        notes = dict["notes"] as? [String] ?? []
        favorite = dict["favorite"] as? Bool ?? false
        material = dict["material"] as? Bool ?? false
        goal = (dict["goal"] as? [String: Any]).flatMap(SheetGoal.init)
        aiRole = dict["aiRole"] as? String
    }
}

public struct SheetEntry: Identifiable, Hashable, Sendable {
    public var url: URL
    public var meta: SheetMeta
    public var created: Date
    public var modified: Date
    /// 还在 iCloud 上、没下载到这台设备（列表里先只显示文件名）
    public var inCloudOnly = false
    public var id: URL { url }
}

/// 整库扫一遍：每篇带上附注和日期。给「全部 / 近 7 天 / 收藏」、搜索、统计用。
public enum LibraryIndex {
    public static func entries(in root: URL) -> [SheetEntry] {
        var result: [SheetEntry] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey, .creationDateKey]
        var folders = [root]
        while let folder = folders.popLast() {
            guard let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { continue }
            let sheetsMeta = (LibraryStore(root: root).readManifest(folder)["sheets"] as? [String: Any]) ?? [:]
            for found in items {
                let v = try? found.resourceValues(forKeys: Set(keys))
                let isDir = v?.isDirectory == true
                let url = folder.appendingPathComponent(found.lastPathComponent, isDirectory: isDir)
                if isDir {
                    if !LibraryScanner.hiddenFolders.contains(url.lastPathComponent) { folders.append(url) }
                } else if url.pathExtension.lowercased() == "md" {
                    result.append(SheetEntry(
                        url: url,
                        meta: SheetMeta(sheetsMeta[url.lastPathComponent] as? [String: Any] ?? [:]),
                        created: v?.creationDate ?? .distantPast,
                        modified: v?.contentModificationDate ?? .distantPast,
                        inCloudOnly: CloudDownloads.isPlaceholder(url)
                    ))
                }
            }
        }
        return result.sorted { $0.modified > $1.modified }
    }

    /// 一个文件夹里的文稿，按列表显示的顺序（手动 / 排序方式），带附注。
    public static func entries(inFolder folder: URL) -> [SheetEntry] {
        let urls = (try? LibraryScanner.contents(of: folder).sheets) ?? []
        let metas = LibraryStore(root: folder).readManifest(folder)["sheets"] as? [String: Any] ?? [:]
        let keys: Set<URLResourceKey> = [.creationDateKey, .contentModificationDateKey]
        return urls.map { url in
            let v = try? url.resourceValues(forKeys: keys)
            return SheetEntry(url: url, meta: SheetMeta(metas[url.lastPathComponent] as? [String: Any] ?? [:]),
                              created: v?.creationDate ?? .distantPast, modified: v?.contentModificationDate ?? .distantPast,
                              inCloudOnly: CloudDownloads.isPlaceholder(url))
        }
    }

    /// 整组导出用：本组的文稿（显示顺序）在前，然后依次是各子分组（递归）。
    public static func sheetsInOrder(under folder: URL) -> [URL] {
        guard let c = try? LibraryScanner.contents(of: folder) else { return [] }
        return c.sheets + c.folders.flatMap { sheetsInOrder(under: $0) }
    }

    /// 单独打开的几个文件（没有附注）。
    public static func entries(forFiles urls: [URL]) -> [SheetEntry] {
        let keys: Set<URLResourceKey> = [.creationDateKey, .contentModificationDateKey]
        return urls.map { url in
            let v = try? url.resourceValues(forKeys: keys)
            return SheetEntry(url: url, meta: SheetMeta([:]), created: v?.creationDate ?? .distantPast,
                              modified: v?.contentModificationDate ?? .distantPast)
        }
    }

    public static func recent(_ entries: [SheetEntry], days: Int, now: Date = Date()) -> [SheetEntry] {
        let since = now.addingTimeInterval(-Double(days) * 86400)
        return entries.filter { $0.modified >= since }.sorted { $0.modified > $1.modified }
    }

    public static func favorites(_ entries: [SheetEntry]) -> [SheetEntry] {
        entries.filter(\.meta.favorite).sorted { $0.modified > $1.modified }
    }
}

/// 一个组里文稿的排序方式（存在 .folio.json 的 sort）。日期类「正序」是新的在前。
public struct SortMode: Hashable, Sendable {
    public enum By: String, Sendable, CaseIterable { case manual, title, modified, created }
    public var by: By
    public var descending: Bool

    public init(by: By, descending: Bool) {
        self.by = by
        self.descending = descending
    }

    public var allowsReordering: Bool { by == .manual }

    static let manual = SortMode(by: .manual, descending: false)

    init(_ dict: [String: Any]?) {
        by = (dict?["by"] as? String).flatMap(By.init(rawValue:)) ?? .manual
        descending = dict?["descending"] as? Bool ?? false
    }

    var dictionary: [String: Any] { ["by": by.rawValue, "descending": descending] }

    /// 按这个方式排一组文稿（手动排序不在这里排）。
    func sort(_ urls: [URL]) -> [URL] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .creationDateKey]
        func date(_ u: URL) -> Date {
            let v = try? u.resourceValues(forKeys: keys)
            return (by == .created ? v?.creationDate : v?.contentModificationDate) ?? .distantPast
        }
        let sorted: [URL]
        switch by {
        case .manual:
            return urls
        case .title:
            let zh = Locale(identifier: "zh_Hans")
            sorted = urls.sorted {
                $0.deletingPathExtension().lastPathComponent.compare(
                    $1.deletingPathExtension().lastPathComponent, options: [.numeric, .caseInsensitive], locale: zh
                ) == .orderedAscending
            }
        case .modified, .created:
            sorted = urls.sorted { date($0) > date($1) }
        }
        return descending ? sorted.reversed() : sorted
    }
}
