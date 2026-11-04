import Foundation

public struct SearchHit: Identifiable, Sendable, Equatable {
    public var url: URL
    public var title: String
    /// 正文命中处前后一小段（去掉标记）。标题命中时是开头一段。
    public var snippet: String
    public var inTitle: Bool
    /// 第一个词在原文里命中的位置（点了跳过去）。
    public var range: NSRange
    public var id: URL { url }
}

/// 快速打开 / 全库搜索 / 组内过滤：每个词都要命中（标题或正文），标题命中的排前面。
public enum LibrarySearch {
    public static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    public static func terms(_ query: String) -> [String] {
        query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    /// content：取一篇的全文（可以带缓存）；isCancelled：新的查询来了就停。
    public static func search(_ query: String, in urls: [URL], limit: Int = 300,
                              content: (URL) -> String?, isCancelled: () -> Bool = { false }) -> [SearchHit] {
        let terms = terms(query)
        guard !terms.isEmpty else { return [] }
        var titleHits: [SearchHit] = []
        var bodyHits: [SearchHit] = []
        for url in urls {
            if isCancelled() || titleHits.count + bodyHits.count >= limit { break }
            guard let text = content(url) else { continue }
            let ns = text as NSString
            guard terms.allSatisfy({ ns.range(of: $0, options: options).location != NSNotFound }) else { continue }
            let preview = SheetPreview(text: String(text.prefix(2000)))
            let title = preview.title.isEmpty ? url.deletingPathExtension().lastPathComponent : preview.title
            let first = ns.range(of: terms[0], options: options)
            let inTitle = terms.allSatisfy { title.range(of: $0, options: options) != nil }
            let hit = SearchHit(url: url, title: title,
                                snippet: inTitle ? preview.excerpt : snippet(ns, around: first),
                                inTitle: inTitle, range: first)
            if inTitle { titleHits.append(hit) } else { bodyHits.append(hit) }
        }
        return titleHits + bodyHits
    }

    /// 命中处所在那一行，去掉标记，截出前后各约 30 字。
    static func snippet(_ ns: NSString, around r: NSRange) -> String {
        let lineRange = ns.lineRange(for: r)
        let line = ns.substring(with: lineRange).trimmingCharacters(in: .newlines)
        let plain = SheetPreview.plain(line) as NSString
        let term = ns.substring(with: r)
        let at = plain.range(of: term, options: options)
        guard at.location != NSNotFound else { return String((plain as String).prefix(80)) }
        let start = max(0, at.location - 30)
        let end = min(plain.length, NSMaxRange(at) + 30)
        var s = plain.substring(with: NSRange(location: start, length: end - start))
        if start > 0 { s = "…" + s }
        if end < plain.length { s += "…" }
        return s
    }
}
