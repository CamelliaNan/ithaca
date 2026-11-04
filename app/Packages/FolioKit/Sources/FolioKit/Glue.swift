import Foundation

// MARK: - 几篇连着显示

/// 编辑器里把几篇连着显示（黏着的一串、或多选的几篇，Ulysses §2.2）：中间夹一行分隔，存盘时按分隔拆回各篇。
/// 分隔行两头是看不见的 U+2063，打字打不出来，所以拆回去一定一字不差。分隔行本身不许改（canEdit）。
public enum CompositeText {
    /// 中间是一个 ⁂：没有空格、不是常用字，查找替换碰不到它（查空格、查「·」都不会把分隔改坏）。
    public static let separatorLine = "\u{2063}⁂\u{2063}"
    public static let separator = "\n" + separatorLine + "\n"

    public static func join(_ parts: [String]) -> String {
        parts.joined(separator: separator)
    }

    public static func split(_ text: String) -> [String] {
        text.components(separatedBy: separator)
    }

    /// 各分隔在拼好的文字里的位置（UTF-16）。
    public static func separatorRanges(in text: String) -> [NSRange] {
        let ns = text as NSString
        var result: [NSRange] = []
        var search = NSRange(location: 0, length: ns.length)
        while search.length > 0 {
            let r = ns.range(of: separator, options: .literal, range: search)
            guard r.location != NSNotFound else { break }
            result.append(r)
            search = NSRange(location: NSMaxRange(r), length: ns.length - NSMaxRange(r))
        }
        return result
    }

    /// 每篇从哪开始。
    public static func segmentStarts(in text: String) -> [Int] {
        [0] + separatorRanges(in: text).map { NSMaxRange($0) }
    }

    /// 某个位置在第几篇（分隔行上的算前一篇）。
    public static func segmentIndex(at location: Int, starts: [Int]) -> Int {
        max(0, (starts.lastIndex { $0 <= location }) ?? 0)
    }

    /// 这次改动碰不碰分隔行：在某篇末尾、开头打字可以；删到分隔、选中跨两篇不行。
    public static func canEdit(_ range: NSRange, in text: String) -> Bool {
        for s in separatorRanges(in: text) {
            if range.length == 0 {
                if range.location > s.location && range.location < NSMaxRange(s) { return false }
            } else if range.location < NSMaxRange(s) && NSMaxRange(range) > s.location {
                return false
            }
        }
        return true
    }

    /// 统计用：分隔行换成空行。
    public static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: separator, with: "\n\n")
    }
}

// MARK: - 黏合 / 合并 / 拆分

public enum GlueError: LocalizedError {
    case differentFolders
    case needsTwo

    public var errorDescription: String? {
        switch self {
        case .differentFolders: "只能黏同一个组里的文稿。"
        case .needsTwo: "至少要选两篇。"
        }
    }
}

/// 黏着的一串存在所在组的 .folio.json 的 "glued" 里：[[文件名, …], …]，串里的先后就是显示的先后。
/// 黏着的总是排在一起：拖动时整串一起走，黏合后这个组改成手动排序（和 Ulysses 一样）。
extension LibraryStore {
    public func glueClusters(in folder: URL) -> [[String]] {
        let present = Set(((try? LibraryScanner.contents(of: folder).sheets) ?? []).map(\.lastPathComponent))
        return Self.clusters(readManifest(folder)).map { $0.filter(present.contains) }.filter { $0.count >= 2 }
    }

    /// 这篇所在的那一串（按顺序）；没黏就是 nil。
    public func cluster(containing url: URL) -> [URL]? {
        let folder = url.deletingLastPathComponent()
        guard let c = glueClusters(in: folder).first(where: { $0.contains(url.lastPathComponent) }) else { return nil }
        return c.map { folder.appendingPathComponent($0) }
    }

    /// 把同一个组里的几篇黏在一起（和已经黏着的连成一串），排到第一篇的位置。
    public func glue(_ urls: [URL]) throws {
        guard let folder = urls.first?.deletingLastPathComponent() else { return }
        guard urls.allSatisfy({ $0.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL }) else {
            throw GlueError.differentFolders
        }
        guard Set(urls.map(\.lastPathComponent)).count >= 2 else { throw GlueError.needsTwo }
        try editManifest(folder) { m in
            let order = try visibleOrder(folder, manifest: m)
            var names = Set(urls.map(\.lastPathComponent))
            var kept: [[String]] = []
            for c in Self.clusters(m) {
                if c.contains(where: names.contains) { names.formUnion(c) } else { kept.append(c) }
            }
            let group = order.filter(names.contains)
            let clusters = kept + [group]
            m["glued"] = clusters
            m["order"] = Self.keepTogether(order, clusters: clusters)
            m["sort"] = nil
        }
    }

    /// 从串里拿掉这几篇；剩下还连着的照样黏着。
    public func unglue(_ urls: [URL]) throws {
        for (folder, files) in Dictionary(grouping: urls, by: { $0.deletingLastPathComponent() }) {
            let remove = Set(files.map(\.lastPathComponent))
            try editManifest(folder) { m in
                Self.setClusters(&m, Self.runs(Self.clusters(m), removing: remove))
            }
        }
    }

    /// 几篇合成一篇：正文按顺序接起来（中间空一行）写进第一篇，关键词、附注合在一起，其他几篇进废纸篓（能恢复）。
    @discardableResult
    public func merge(_ urls: [URL]) throws -> URL {
        guard let first = urls.first, urls.count >= 2 else { throw GlueError.needsTwo }
        let texts = try urls.map { String(decoding: try FileOps.read($0), as: UTF8.self) }
        let merged = texts.map(Self.droppingTrailingNewlines).joined(separator: "\n\n") + "\n"
        let metas = urls.map(sheetMeta)
        var meta = metas[0]
        var keywords: [String] = []
        for m in metas {
            for k in m["keywords"] as? [String] ?? [] where !keywords.contains(k) { keywords.append(k) }
        }
        let notes = metas.flatMap { $0["notes"] as? [String] ?? [] }
        meta["keywords"] = keywords.isEmpty ? nil : keywords
        meta["notes"] = notes.isEmpty ? nil : notes
        if metas.contains(where: { $0["favorite"] as? Bool == true }) { meta["favorite"] = true }

        try FileOps.write(Data(merged.utf8), to: first)
        try updateSheetMeta(first) { $0 = meta }
        for u in urls.dropFirst() { try trash(u) }
        // 链到被合进来的那几篇的，改成链到合成的这篇（小标题都在这篇里了）
        updateReferences(after: urls.dropFirst().map { ($0, first) })
        return first
    }

    /// 在 offset（UTF-16）处拆开：后半截成新的一篇，排在原来那篇后面，两篇黏着（Ulysses 的 Split）。
    /// 在行首拆，换行留在前一篇；新的一篇按它的第一行起名。在开头或末尾（拆出来有一边是空的）什么也不做，返回 nil。
    @discardableResult
    public func split(_ url: URL, at offset: Int) throws -> URL? {
        let folder = url.deletingLastPathComponent()
        let ns = String(decoding: try FileOps.read(url), as: UTF8.self) as NSString
        var at = min(max(offset, 0), ns.length)
        // 光标前面只有这一行的标记（## 、> 、- 、缩进）：从这一行开头拆，标记跟着下半截走
        let lineStart = ns.lineRange(for: NSRange(location: at, length: 0)).location
        let before = ns.substring(with: NSRange(location: lineStart, length: at - lineStart))
        if !before.isEmpty, before.allSatisfy({ "#>-*+ \t".contains($0) }) { at = lineStart }
        var head = ns.substring(to: at)
        var tail = ns.substring(from: at)
        while tail.hasPrefix("\n") { tail.removeFirst() }
        let blank = { (t: String) in t.allSatisfy { $0.isWhitespace || $0.isNewline } }
        if blank(head) || blank(tail) { return nil }
        if !head.hasSuffix("\n") { head += "\n" }
        if !tail.isEmpty && !tail.hasSuffix("\n") { tail += "\n" }

        let base = Naming.safe(SheetPreview(text: tail).title, fallback: Self.untitled)
        let new = folder.appendingPathComponent(Naming.unique(base, ext: "md", in: folder))
        try FileOps.write(Data(head.utf8), to: url)
        try FileOps.write(Data(tail.utf8), to: new)

        let name = url.lastPathComponent, newName = new.lastPathComponent
        try editManifest(folder) { m in
            var order = try visibleOrder(folder, manifest: m)
            order.removeAll { $0 == newName }
            order.insert(newName, at: (order.firstIndex(of: name) ?? order.count - 1) + 1)
            var clusters = Self.clusters(m)
            if let i = clusters.firstIndex(where: { $0.contains(name) }), let j = clusters[i].firstIndex(of: name) {
                clusters[i].insert(newName, at: j + 1)
            } else {
                clusters.append([name, newName])
            }
            m["glued"] = clusters
            m["order"] = Self.keepTogether(order, clusters: clusters)
            m["sort"] = nil
        }
        return new
    }

    // MARK: - 维护（改名、移走、扔掉、拖动时调用）

    static func clusters(_ m: [String: Any]) -> [[String]] {
        m["glued"] as? [[String]] ?? []
    }

    static func setClusters(_ m: inout [String: Any], _ clusters: [[String]]) {
        m["glued"] = clusters.isEmpty ? nil : clusters
    }

    /// 拿掉一些后，每串按剩下连着的切开，不到两篇的不算串。
    static func runs(_ clusters: [[String]], removing: Set<String>) -> [[String]] {
        var out: [[String]] = []
        for c in clusters {
            var run: [String] = []
            for name in c {
                if removing.contains(name) {
                    if run.count >= 2 { out.append(run) }
                    run = []
                } else {
                    run.append(name)
                }
            }
            if run.count >= 2 { out.append(run) }
        }
        return out
    }

    /// 每串排到它最靠前那篇的位置、按串里的先后连在一起。
    static func keepTogether(_ order: [String], clusters: [[String]]) -> [String] {
        var result = order
        for c in clusters {
            let members = Set(c)
            guard let first = result.firstIndex(where: members.contains) else { continue }
            let present = c.filter(result.contains)
            result.removeAll { members.contains($0) }
            result.insert(contentsOf: present, at: min(first, result.count))
        }
        return result
    }

    static func renaming(_ clusters: [[String]], _ old: String, to new: String) -> [[String]] {
        clusters.map { $0.map { $0 == old ? new : $0 } }
    }

    private static func droppingTrailingNewlines(_ s: String) -> String {
        var s = s
        while s.hasSuffix("\n") || s.hasSuffix("\r") { s.removeLast() }
        return s
    }
}
