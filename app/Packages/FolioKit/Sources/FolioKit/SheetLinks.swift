import Foundation

/// 文稿之间的链接（和本地图片）：正文里就是标准 Markdown，`[文字](../组/某篇.md#小标题)`，路径相对这篇所在的文件夹。
/// 中文原样写，只把会弄坏链接的符号（空格、括号、#、% 等）写成 %xx——离开 Folio（Obsidian、Typora、GitHub）也能点。
/// Folio 自己改名、移动时把指向它的链接一起改掉（LibraryStore.updateReferences），正文里不放任何 Folio 专用的标记。
public enum SheetLinks {
    /// 正文里的一处链接或图片。
    public struct Occurrence: Equatable, Sendable {
        /// 整个 `[文字](目标)`（UTF-16，相对全文）。
        public var range: NSRange
        /// 括号里的目标，含尖括号（如果有），不含标题 `"…"`。改写时整段换掉。
        public var destinationRange: NSRange
        /// 目标原文（去掉尖括号，没解码）。
        public var destination: String
        public var label: String
        public var isImage: Bool
    }

    /// 目标指向哪。
    public enum Target: Equatable, Sendable {
        /// 带协议的（https:、mailto:、ulysses: …）：交给系统打开。
        case external(String)
        /// 本地路径（解过码），可能带 #小标题（解过码）。
        case local(path: String, fragment: String?)
        /// 只有 #小标题：这篇自己里面。
        case fragment(String)
        case empty
    }

    // MARK: - 找出来

    public static func occurrences(in text: String) -> [Occurrence] {
        guard text.contains("](") else { return [] }
        var result: [Occurrence] = []
        var lineStart = 0
        var inCode = false
        for raw in text.components(separatedBy: "\n") {
            let ns = raw as NSString
            let m = MarkupParser.parse(line: raw, inCodeBlock: inCode)
            if m.block == .codeFence { inCode.toggle() }
            for span in m.inlines where span.kind == .link || span.kind == .image {
                guard span.markup.count == 2 else { continue }
                let tail = span.markup[1]                       // `](目标 "标题")`
                let inner = NSRange(location: tail.location + 2, length: tail.length - 3)
                guard inner.length >= 0, NSMaxRange(inner) <= ns.length else { continue }
                var dest = ns.substring(with: inner)
                var destRange = inner
                if let q = dest.range(of: " \"") {               // 去掉标题
                    dest = String(dest[..<q.lowerBound])
                    destRange.length = (dest as NSString).length
                }
                let open = span.markup[0]
                let label = ns.substring(with: NSRange(location: NSMaxRange(open), length: tail.location - NSMaxRange(open)))
                let stripped = dest.hasPrefix("<") && dest.hasSuffix(">") && dest.count >= 2 ? String(dest.dropFirst().dropLast()) : dest
                result.append(Occurrence(
                    range: NSRange(location: lineStart + span.range.location, length: span.range.length),
                    destinationRange: NSRange(location: lineStart + destRange.location, length: destRange.length),
                    destination: stripped, label: label, isImage: span.kind == .image))
            }
            lineStart += ns.length + 1
        }
        return result
    }

    /// `](目标 "标题")` 这条尾巴里的目标（去掉尖括号和标题，没解码）。排版器、导出用。
    public static func destination(inTail tail: String) -> String {
        guard tail.hasPrefix("]("), tail.hasSuffix(")") else { return "" }
        var d = String(tail.dropFirst(2).dropLast())
        if let q = d.range(of: " \"") { d = String(d[..<q.lowerBound]) }
        if d.hasPrefix("<"), d.hasSuffix(">"), d.count >= 2 { d = String(d.dropFirst().dropLast()) }
        return d
    }

    /// 链接所在那一行去掉标记后的样子（反向链接里给用户看是在哪句话里提到的），太长就截出链接前后一段。
    public static func snippet(around range: NSRange, in text: String, limit: Int = 80) -> String {
        let ns = text as NSString
        guard NSMaxRange(range) <= ns.length else { return "" }
        let lineRange = ns.lineRange(for: range)
        let line = ns.substring(with: lineRange).trimmingCharacters(in: .newlines)
        let plain = SheetPreview.plain(line)
        guard plain.count > limit else { return plain }
        // 链接前面那段去掉标记后有多长，大致就是它在纯文字里的位置
        let before = SheetPreview.plain(ns.substring(with: NSRange(location: lineRange.location, length: range.location - lineRange.location)))
        let center = min(before.count, plain.count)
        let start = max(0, min(center - limit / 3, plain.count - limit))
        let chars = Array(plain)
        var s = String(chars[start..<min(chars.count, start + limit)])
        if start > 0 { s = "…" + s }
        if start + limit < chars.count { s += "…" }
        return s
    }

    /// 某个位置上的那处链接（光标、点击）。
    public static func occurrence(at location: Int, in text: String) -> Occurrence? {
        let ns = text as NSString
        guard ns.length > 0 else { return nil }
        let lineRange = ns.lineRange(for: NSRange(location: min(location, ns.length), length: 0))
        let line = ns.substring(with: lineRange)
        return occurrences(in: line).first { !$0.isImage && location >= lineRange.location + $0.range.location && location <= lineRange.location + NSMaxRange($0.range) }
            .map { o in
                var o = o
                o.range.location += lineRange.location
                o.destinationRange.location += lineRange.location
                return o
            }
    }

    private static let scheme = try! NSRegularExpression(pattern: #"^[A-Za-z][A-Za-z0-9+.\-]*:"#)

    public static func target(of destination: String) -> Target {
        let d = destination.trimmingCharacters(in: .whitespaces)
        if d.isEmpty { return .empty }
        if scheme.firstMatch(in: d, range: NSRange(location: 0, length: (d as NSString).length)) != nil { return .external(d) }
        // # 之前是路径、之后是小标题；文件名里的 # 写成了 %23，不会被当成分隔
        let parts = d.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let path = decode(parts[0])
        let fragment = parts.count > 1 ? decode(parts[1]) : nil
        if path.isEmpty { return fragment.map(Target.fragment) ?? .empty }
        return .local(path: path, fragment: fragment?.isEmpty == true ? nil : fragment)
    }

    /// 链接指向的文件（绝对路径）和小标题。外部链接、空链接返回 nil。
    public static func resolve(_ destination: String, from sheet: URL) -> (url: URL, fragment: String?)? {
        switch target(of: destination) {
        case .local(let path, let fragment):
            return (absolute(path, from: sheet), fragment)
        case .fragment(let f):
            return (sheet.standardizedFileURL, f)
        case .external, .empty:
            return nil
        }
    }

    static func absolute(_ path: String, from sheet: URL) -> URL {
        if path.hasPrefix("/") { return URL(fileURLWithPath: path).standardizedFileURL }
        return sheet.deletingLastPathComponent().appendingPathComponent(path).standardizedFileURL
    }

    // MARK: - 写出来

    /// 从 source 这篇链到 target 这篇（可选：它里面的某个小标题）要写的目标。
    public static func destination(from source: URL, to target: URL, heading: String? = nil) -> String {
        let path = source.standardizedFileURL == target.standardizedFileURL && heading != nil
            ? "" : relativePath(from: source.deletingLastPathComponent(), to: target)
        return path + (heading.map { "#" + encode($0) } ?? "")
    }

    /// 相对路径，各段编码过。同一个文件夹里就是文件名。
    public static func relativePath(from folder: URL, to target: URL) -> String {
        let from = folder.standardizedFileURL.pathComponents
        let to = target.standardizedFileURL.pathComponents
        var common = 0
        while common < from.count, common < to.count, from[common] == to[common] { common += 1 }
        let ups = Array(repeating: "..", count: from.count - common)
        return (ups + to[common...].map(encode)).joined(separator: "/")
    }

    /// 只编码会弄坏链接的字符；中文等原样留着，看得懂。
    public static func encode(_ s: String) -> String {
        let unsafe = Set(" ()<>#?%[]\\\"`^{}|".unicodeScalars)
        var out = ""
        for scalar in s.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F || unsafe.contains(scalar) || CharacterSet.whitespacesAndNewlines.contains(scalar) {
                for byte in String(scalar).utf8 { out += String(format: "%%%02X", byte) }
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    static func decode(_ s: String) -> String { s.removingPercentEncoding ?? s }

    // MARK: - 改写

    /// 这篇从 old 搬到了 new（可以是同一处），别的东西按 moved 搬了家（旧绝对路径 → 新的，没搬的返回 nil）。
    /// 把这篇里相对路径的链接和图片改成新的写法；没变返回 nil。小标题原样保留。
    public static func rewrite(_ text: String, from old: URL, to new: URL, moved: (URL) -> URL?) -> String? {
        let oldFolder = old.deletingLastPathComponent().standardizedFileURL
        let newFolder = new.deletingLastPathComponent().standardizedFileURL
        let sourceMoved = oldFolder != newFolder
        let out = NSMutableString(string: text)
        var changed = false
        for o in occurrences(in: text).reversed() {
            guard case .local(let path, _) = target(of: o.destination) else { continue }
            let oldTarget = absolute(path, from: old)
            let newTarget = moved(oldTarget) ?? oldTarget
            // 绝对路径的只在目标搬了家时改；相对路径在这篇或目标搬了家时重算
            if newTarget == oldTarget && (!sourceMoved || path.hasPrefix("/")) { continue }
            let rawFragment = o.destination.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).dropFirst().first.map(String.init)
            let dest = relativePath(from: newFolder, to: newTarget) + (rawFragment.map { "#" + $0 } ?? "")
            if dest == o.destination { continue }
            out.replaceCharacters(in: o.destinationRange, with: dest)
            changed = true
        }
        return changed ? out as String : nil
    }

    /// 链到 target 这篇的小标题改了名（旧 → 新）：把这篇里对应的 #小标题 换掉。没变返回 nil。
    public static func retargetHeadings(_ text: String, in sheet: URL, target: URL, renames: [String: String]) -> String? {
        let t = target.standardizedFileURL
        let out = NSMutableString(string: text)
        var changed = false
        for o in occurrences(in: text).reversed() where !o.isImage {
            guard let (url, fragment) = resolve(o.destination, from: sheet), url == t, let fragment,
                  let new = renames[fragment] ?? renames.first(where: { normalized($0.key) == normalized(fragment) })?.value else { continue }
            let base = o.destination.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            out.replaceCharacters(in: o.destinationRange, with: base + "#" + encode(new))
            changed = true
        }
        return changed ? out as String : nil
    }

    // MARK: - 小标题

    /// 链接里的 #小标题 在那篇里的哪一行：先按原文找，找不到再宽松地比（忽略大小写、空格、连字符和标点，GitHub 式的 #第一章-初见 也认）。
    public static func headingRange(for fragment: String, in text: String) -> NSRange? {
        let headings = DocumentOutline(markdown: text).headings
        if let h = headings.first(where: { $0.title == fragment }) { return h.range }
        let key = normalized(fragment)
        guard !key.isEmpty else { return nil }
        return headings.first { normalized($0.title) == key }?.range
    }

    static func normalized(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.punctuationCharacters.contains($0) && !CharacterSet.symbols.contains($0) }.map(Character.init))
    }

    /// 一篇关掉时，小标题改了名的那几个（旧 → 新）。只认个数没变、按位置一一对上的；结构大改就不猜。
    public static func headingRenames(from old: String, to new: String) -> [String: String] {
        let a = DocumentOutline(markdown: old).headings.map(\.title)
        let b = DocumentOutline(markdown: new).headings.map(\.title)
        guard a.count == b.count, a != b else { return [:] }
        var renames: [String: String] = [:]
        for (x, y) in zip(a, b) where x != y && !x.isEmpty && !y.isEmpty {
            // 同一个旧名出现两次、又改成不同的新名：不知道链的是哪个，不改
            if let existing = renames[x], existing != y { return [:] }
            renames[x] = y
        }
        // 改完以后旧名还在别的位置上：链接本来就能找到那个，不改
        return renames.filter { !b.contains($0.key) }
    }
}

// MARK: - 链接索引

/// 一篇里的一处链接，目标已经换成绝对路径。
public struct ResolvedLink: Equatable, Sendable {
    public var target: URL
    public var fragment: String?
    public var range: NSRange
    public var label: String
    public var isImage: Bool
}

/// 谁链到了谁：每篇读一次，按文件指纹缓存（没变的不重读）。反向链接、改名时找要改哪几篇都用它。
/// 没下载下来的 iCloud 文件不读（不替用户下载整个文库），下载下来后自然会被读到。
public final class LinkIndex: @unchecked Sendable {
    public static let shared = LinkIndex()

    private struct Entry {
        var stamp: FileStamp
        var links: [ResolvedLink]
    }

    private var entries: [String: Entry] = [:]
    private let lock = NSLock()

    public init() {}

    /// 这篇里的链接和图片（本地的）。
    public func links(of sheet: URL) -> [ResolvedLink] {
        let key = sheet.standardizedFileURL.path
        guard let stamp = FileStamp(sheet) else { return [] }
        lock.lock()
        if let e = entries[key], e.stamp == stamp { lock.unlock(); return e.links }
        lock.unlock()
        let links = Self.isLocal(sheet) ? Self.read(sheet) : []
        lock.lock()
        entries[key] = Entry(stamp: stamp, links: links)
        lock.unlock()
        return links
    }

    /// 自己刚写过的文件：下次一定重读。
    public func invalidate(_ urls: [URL]) {
        lock.lock()
        for u in urls { entries[u.standardizedFileURL.path] = nil }
        lock.unlock()
    }

    /// 文稿库里所有的文稿（跳过废纸篓、assets 和隐藏文件夹）。路径从 root 拼出来，和调用方给的一致。
    public static func sheets(in root: URL) -> [URL] {
        var result: [URL] = []
        var folders = [root]
        while let folder = folders.popLast() {
            guard let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { continue }
            for found in items {
                let isDir = (try? found.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                let url = folder.appendingPathComponent(found.lastPathComponent, isDirectory: isDir)
                if isDir {
                    if !LibraryScanner.hiddenFolders.contains(found.lastPathComponent) { folders.append(url) }
                } else if url.pathExtension.lowercased() == "md" {
                    result.append(url)
                }
            }
        }
        return result
    }

    /// 链到 target 这篇的地方（不含图片）。
    public func backlinks(to target: URL, in root: URL) -> [(source: URL, link: ResolvedLink)] {
        let t = target.standardizedFileURL
        var result: [(URL, ResolvedLink)] = []
        for sheet in Self.sheets(in: root) {
            for link in links(of: sheet) where !link.isImage && link.target == t && sheet.standardizedFileURL != t {
                result.append((sheet, link))
            }
        }
        return result
    }

    /// 把整库读一遍放进缓存（打开文稿库后在后台调用，之后改名时就快了）。
    public func warm(_ root: URL) {
        for sheet in Self.sheets(in: root) { _ = links(of: sheet) }
    }

    private static func isLocal(_ url: URL) -> Bool {
        guard let v = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              v.isUbiquitousItem == true else { return true }
        return v.ubiquitousItemDownloadingStatus == .current
    }

    private static let marker = Data("](".utf8)

    private static func read(_ sheet: URL) -> [ResolvedLink] {
        guard let data = try? Data(contentsOf: sheet), data.range(of: marker) != nil else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        return SheetLinks.occurrences(in: text).compactMap { o in
            guard let (url, fragment) = SheetLinks.resolve(o.destination, from: sheet) else { return nil }
            return ResolvedLink(target: url, fragment: fragment, range: o.range, label: o.label, isImage: o.isImage)
        }
    }
}
