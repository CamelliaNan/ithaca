import Foundation

/// 读一个文件夹：子文件夹 + 文稿（.md），按 .folio.json 里 Ulysses 留下来的顺序排。
public enum LibraryScanner {
    public struct Contents: Equatable {
        public var folders: [URL]
        public var sheets: [URL]
    }

    static let manifestName = ".folio.json"
    static let hiddenFolders: Set<String> = ["assets"]

    public static func contents(of folder: URL) throws -> Contents {
        let m = LibraryStore(root: folder).readManifest(folder)
        var c = try contents(of: folder, order: m["order"] as? [String] ?? [])
        let mode = SortMode(m["sort"] as? [String: Any])
        if mode.by != .manual { c.sheets = mode.sort(c.sheets) }
        return c
    }

    /// order：文件夹带 / 结尾；没列进去的文件夹按名字、文稿按修改时间（新的在前）接在后面。
    static func contents(of folder: URL, order: [String]) throws -> Contents {
        let fm = FileManager.default
        let entries = try fm.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )
        var folders: [String: URL] = [:]
        var sheets: [String: URL] = [:]
        for found in entries {
            let name = found.lastPathComponent
            // 从调用方给的路径拼子项（不用系统解析出的 /private/var 之类），文件夹统一带目录标记，URL 才能拿来比
            if (try? found.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                if !hiddenFolders.contains(name) { folders[name] = folder.appendingPathComponent(name, isDirectory: true) }
            } else if found.pathExtension.lowercased() == "md" {
                sheets[name] = folder.appendingPathComponent(name, isDirectory: false)
            }
        }

        var orderedFolders: [URL] = []
        var orderedSheets: [URL] = []
        for item in order {
            if item.hasSuffix("/"), let url = folders.removeValue(forKey: String(item.dropLast())) {
                orderedFolders.append(url)
            } else if let url = sheets.removeValue(forKey: item) {
                orderedSheets.append(url)
            }
        }
        orderedFolders += folders.values.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        orderedSheets += sheets.values.sorted { modified($0) > modified($1) }
        return Contents(folders: orderedFolders, sheets: orderedSheets)
    }

    /// 「全部」：整个文稿库的文稿平铺，新改的在前。跳过隐藏文件夹（含废纸篓）和 assets。
    public static func allSheets(in root: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey]
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        var result: [(URL, Date)] = []
        for case let url as URL in e {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                if hiddenFolders.contains(url.lastPathComponent) { e.skipDescendants() }
            } else if url.pathExtension.lowercased() == "md" {
                result.append((url, values?.contentModificationDate ?? .distantPast))
            }
        }
        return result.sorted { $0.1 > $1.1 }.map(\.0)
    }


    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }
}

/// 文稿列表里显示的标题和摘要：和 Ulysses 一样取第一行当标题，后面几行当摘要，去掉标记符号。
public struct SheetPreview: Equatable, Sendable {
    public var title: String
    public var excerpt: String

    static let excerptLimit = 140

    public init(title: String, excerpt: String) {
        self.title = title
        self.excerpt = excerpt
    }

    public init(text: String) {
        var lines = text.split(whereSeparator: \.isNewline).lazy
            .map { SheetPreview.plain(String($0)) }
            .filter { !$0.isEmpty }
            .makeIterator()
        title = lines.next() ?? ""
        var parts: [String] = []
        var length = 0
        while length < Self.excerptLimit, let next = lines.next() {
            parts.append(next)
            length += next.count + 1
        }
        excerpt = String(parts.joined(separator: " ").prefix(Self.excerptLimit))
    }

    /// 一行去掉块标记和行内标记后的纯文字。
    static func plain(_ line: String) -> String {
        let m = MarkupParser.parse(line: line)
        if m.block == .codeFence || m.block == .divider || m.block == .comment { return "" }
        if m.block == .table {
            if MarkupParser.isTableSeparator(line) { return "" }
            let cells = line.split(separator: "|").map { plain(String($0)) }.filter { !$0.isEmpty }
            return cells.joined(separator: " ")
        }
        var remove = m.marker.map { [$0] } ?? []
        for span in m.inlines {
            remove += span.kind == .comment ? [span.range] : span.markup
        }
        let s = NSMutableString(string: line)
        for r in remove.sorted(by: { $0.location > $1.location }) where NSMaxRange(r) <= s.length {
            s.deleteCharacters(in: r)
        }
        // 尖括号括起来的网址（`<https://…>`）只留网址
        let result = autolink.stringByReplacingMatches(in: s as String, range: NSRange(location: 0, length: s.length), withTemplate: "$1")
        return result.trimmingCharacters(in: .whitespaces)
    }

    static let autolink = try! NSRegularExpression(pattern: #"<([A-Za-z][A-Za-z0-9+.-]*:[^<>\s]+)>"#)
}
