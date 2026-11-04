import Foundation

/// 网页（.html / .htm）：Folio 只看不改（访达里打开的、外部文件夹里的网页能直接看，不再转成文稿）。
/// 文稿还是 .md；网页只在它所在的组、「打开文件」里列出来，不进全部 / 近 7 天、搜索、导出、统计，也不改名、不记附注。
public enum HTMLPages {
    public static let extensions: Set<String> = ["html", "htm"]

    public static func isPage(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }

    /// 同一个文件夹里同名的另一版（常见用法：先写「汇报.md」，再做成「汇报.html」）：
    /// 网页找同名 .md，文稿找同名 .html / .htm。没有就是 nil
    public static func twin(of url: URL) -> URL? {
        let base = url.deletingPathExtension()
        let candidates = isPage(url) ? ["md"] : url.pathExtension.lowercased() == "md" ? ["html", "htm"] : []
        return candidates.lazy.map { base.appendingPathExtension($0) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// 一个组里的网页（只看这一层），按文件名排；列表里接在文稿后面
    public static func entries(inFolder folder: URL) -> [SheetEntry] {
        ViewOnlyFiles.entries(inFolder: folder, matching: isPage)
    }

    /// 列表里那一行：标题用 <title>（没有就第一个 <h1>，再没有用文件名），摘要是正文开头的字
    public static func preview(of html: String, fallbackTitle: String) -> SheetPreview {
        let title = [firstMatch(#"<title[^>]*>(.*?)</title>"#, in: html), firstMatch(#"<h1[^>]*>(.*?)</h1>"#, in: html)]
            .compactMap { $0.map { plain($0) } }
            .first { !$0.isEmpty } ?? fallbackTitle
        var body = html
        // (?s)：. 也认换行（头、脚本、样式往往跨好几行）
        for block in [#"(?s)<head(\s[^>]*)?>.*?</head>"#, #"(?s)<script[^>]*>.*?</script>"#, #"(?s)<style[^>]*>.*?</style>"#, #"(?s)<!--.*?-->"#] {
            body = body.replacingOccurrences(of: block, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        var text = plain(body)
        if text.hasPrefix(title) { text = String(text.dropFirst(title.count)).trimmingCharacters(in: .whitespaces) }
        return SheetPreview(title: title, excerpt: String(text.prefix(SheetPreview.excerptLimit)))
    }

    /// 去掉标签、认出常见的字符实体、空白并成一个
    static func plain(_ html: String) -> String {
        // 列表只读文件开头一截：截在一个没写完的标签中间（塞着图片的 <img src="data:…）那半截也不要
        var s = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]*$", with: " ", options: .regularExpression)
        let entities = ["&nbsp;": " ", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&middot;": "·", "&mdash;": "—", "&hellip;": "…", "&amp;": "&"]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        return s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }
}

/// 只看的文件（网页、PDF）：接在组里文稿的后面列出来、点开在编辑器那栏看；
/// 不进全部 / 近 7 天、搜索、导出、统计，不改名、不记附注，删除进系统废纸篓
public enum ViewOnlyFiles {
    public enum Kind: Sendable { case html, pdf }

    public static func kind(of url: URL) -> Kind? {
        if HTMLPages.isPage(url) { return .html }
        if PDFFiles.isPDF(url) { return .pdf }
        return nil
    }

    public static func isViewOnly(_ url: URL) -> Bool { kind(of: url) != nil }

    /// 一个组里这一层的网页和 PDF，按文件名排
    public static func entries(inFolder folder: URL) -> [SheetEntry] {
        entries(inFolder: folder, matching: isViewOnly)
    }

    static func entries(inFolder folder: URL, matching keep: (URL) -> Bool) -> [SheetEntry] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .creationDateKey, .contentModificationDateKey]
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        return found
            .filter(keep)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .map { url in
                let v = try? url.resourceValues(forKeys: Set(keys))
                return SheetEntry(url: url, meta: SheetMeta([:]), created: v?.creationDate ?? .distantPast,
                                  modified: v?.contentModificationDate ?? .distantPast, inCloudOnly: CloudDownloads.isPlaceholder(url))
            }
    }
}
