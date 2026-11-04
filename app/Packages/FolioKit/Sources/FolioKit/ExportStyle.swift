import Foundation

/// 导出样式（Ulysses 的 Export Style）：PDF、DOCX、ePub、HTML 共用一份，管字体字号、段落、纸张、页码、目录。
/// 内置几套，导出预览里可以改，改过的另存成自己的。
public struct ExportStyle: Codable, Hashable, Sendable, Identifiable {
    public enum Font: String, Codable, Hashable, Sendable, CaseIterable {
        /// 苹方 / Helvetica
        case sans
        /// 宋体 / New York
        case serif
    }

    public enum Paper: String, Codable, Hashable, Sendable, CaseIterable {
        case a4, a5, b5, letter

        /// 纸张大小（点，1 点 = 1/72 英寸）
        public var size: (width: Double, height: Double) {
            switch self {
            case .a4: (595.28, 841.89)
            case .a5: (419.53, 595.28)
            case .b5: (498.9, 708.66)
            case .letter: (612, 792)
            }
        }

        public var title: String {
            switch self {
            case .a4: "A4"
            case .a5: "A5"
            case .b5: "B5"
            case .letter: "Letter"
            }
        }
    }

    /// 多篇一起导出时，篇与篇之间
    public enum SheetSeparator: String, Codable, Hashable, Sendable, CaseIterable {
        /// 下一篇从新的一页开始
        case pageBreak
        /// 一条分隔线
        case divider
        /// 空几行
        case space

        public var title: String {
            switch self {
            case .pageBreak: "另起一页"
            case .divider: "分隔线"
            case .space: "空几行"
            }
        }
    }

    public var id: String
    public var name: String
    public var font: Font
    /// 正文字号（点）
    public var fontSize: Double
    /// 行高（字号的几倍）
    public var lineHeight: Double
    /// 段后空多少（字号的几倍）
    public var paragraphSpacing: Double
    /// 段首空两个字
    public var firstLineIndent: Bool
    /// 两端对齐
    public var justify: Bool
    /// 标题居中（书稿的章节名）
    public var centerHeadings: Bool
    /// 正文里的分隔线画成居中的「＊ ＊ ＊」（小说的场景切换），不然是一条细线
    public var ornamentalDivider: Bool
    /// 一级标题另起一页（每章从新的一页开始）
    public var chapterBreak: Bool
    public var sheetSeparator: SheetSeparator
    public var paper: Paper
    /// 页边距（毫米）
    public var margin: Double
    public var pageNumbers: Bool
    public var tableOfContents: Bool
    /// 目录列到第几级标题
    public var tocDepth: Int

    public init(id: String, name: String, font: Font, fontSize: Double, lineHeight: Double, paragraphSpacing: Double,
                firstLineIndent: Bool, justify: Bool, centerHeadings: Bool, ornamentalDivider: Bool, chapterBreak: Bool,
                sheetSeparator: SheetSeparator, paper: Paper, margin: Double, pageNumbers: Bool, tableOfContents: Bool, tocDepth: Int) {
        self.id = id
        self.name = name
        self.font = font
        self.fontSize = fontSize
        self.lineHeight = lineHeight
        self.paragraphSpacing = paragraphSpacing
        self.firstLineIndent = firstLineIndent
        self.justify = justify
        self.centerHeadings = centerHeadings
        self.ornamentalDivider = ornamentalDivider
        self.chapterBreak = chapterBreak
        self.sheetSeparator = sheetSeparator
        self.paper = paper
        self.margin = margin
        self.pageNumbers = pageNumbers
        self.tableOfContents = tableOfContents
        self.tocDepth = tocDepth
    }

    public var isBuiltIn: Bool { Self.builtIn.contains { $0.id == id } }

    // MARK: - 内置

    /// 简洁：无衬线、段与段之间空一点、不缩进。笔记、文章、发给别人看的。
    public static let plain = ExportStyle(id: "plain", name: "简洁", font: .sans, fontSize: 11, lineHeight: 1.7, paragraphSpacing: 0.6,
                                          firstLineIndent: false, justify: false, centerHeadings: false, ornamentalDivider: false, chapterBreak: false,
                                          sheetSeparator: .divider, paper: .a4, margin: 22, pageNumbers: true, tableOfContents: false, tocDepth: 2)
    /// 书稿：宋体、段首空两字、两端对齐、段间不空、章节名居中、每篇另起一页、带目录。小说。
    public static let book = ExportStyle(id: "book", name: "书稿", font: .serif, fontSize: 11.5, lineHeight: 1.85, paragraphSpacing: 0,
                                         firstLineIndent: true, justify: true, centerHeadings: true, ornamentalDivider: true, chapterBreak: true,
                                         sheetSeparator: .pageBreak, paper: .a5, margin: 18, pageNumbers: true, tableOfContents: true, tocDepth: 1)
    /// 稿件：宋体、两倍行距、段首空两字、页边宽，投稿和打印出来改稿。
    public static let manuscript = ExportStyle(id: "manuscript", name: "稿件", font: .serif, fontSize: 12, lineHeight: 2.0, paragraphSpacing: 0,
                                               firstLineIndent: true, justify: true, centerHeadings: false, ornamentalDivider: true, chapterBreak: true,
                                               sheetSeparator: .pageBreak, paper: .a4, margin: 28, pageNumbers: true, tableOfContents: false, tocDepth: 2)

    /// 内置几套的顺序；第一套是默认。
    public static let builtIn: [ExportStyle] = [.manuscript, .book, .plain]
    /// 还没选过样式时用的
    public static var standard: ExportStyle { builtIn[0] }

    // MARK: - CSS（HTML、PDF、ePub 用）

    /// 中文在前；彩色表情字体要带上，不然导 PDF 时表情变问号框（实测）。
    public var fontStack: String {
        let emoji = #""Apple Color Emoji", "Segoe UI Emoji""#
        switch font {
        case .serif: return #""Songti SC", "STSong", "New York", Georgia, \#(emoji), serif"#
        case .sans: return #"-apple-system, "PingFang SC", "Helvetica Neue", \#(emoji), sans-serif"#
        }
    }

    /// 排版样式。media：screen 是 HTML 导出（网页上看，限宽居中）；print 是 PDF（纸张和页边距由打印管）；ebook 是 ePub（阅读器管字号）。
    public func css(for media: Media) -> String {
        let size = media == .ebook ? "1em" : (media == .print ? "\(fmt(fontSize))pt" : "\(fmt(fontSize * 16 / 11))px")
        let after = paragraphSpacing > 0 ? "\(fmt(paragraphSpacing))em" : "0"
        var rules: [String] = []
        switch media {
        case .screen:
            rules.append("body { font-family: \(fontStack); font-size: \(size); line-height: \(fmt(lineHeight)); color: #1d1d1f; max-width: 680px; margin: 48px auto; padding: 0 24px; }")
        case .print:
            rules.append("body { font-family: \(fontStack); font-size: \(size); line-height: \(fmt(lineHeight)); color: #000; margin: 0; padding: 0; }")
        case .ebook:
            rules.append("body { font-family: \(fontStack); line-height: \(fmt(lineHeight)); margin: 0 4%; }")
        }
        rules.append("p { margin: 0 0 \(after); \(firstLineIndent ? "text-indent: 2em; " : "")\(justify ? "text-align: justify; " : "")}")
        rules.append("h1, h2, h3, h4, h5, h6 { line-height: 1.35; margin: 1.6em 0 0.7em; text-indent: 0; page-break-after: avoid; \(centerHeadings ? "text-align: center; " : "")}")
        rules.append("h1 { font-size: 1.6em; } h2 { font-size: 1.3em; } h3 { font-size: 1.12em; } h4, h5, h6 { font-size: 1em; }")
        if centerHeadings { rules.append("h1 { margin-top: 2.4em; margin-bottom: 1.6em; }") }
        rules.append("blockquote { margin: 1em 0; padding: 0 1em; border-left: 3px solid #d0d0d5; color: #555; }")
        rules.append("blockquote p { text-indent: 0; }")
        rules.append("li p, li { text-indent: 0; }")
        rules.append("code { font-family: ui-monospace, Menlo, monospace; font-size: 0.9em; background: #f2f2f5; padding: 0.1em 0.3em; border-radius: 4px; }")
        rules.append("pre { background: #f6f6f8; padding: 12px 14px; border-radius: 6px; overflow-x: auto; white-space: pre-wrap; }")
        rules.append("pre code { background: none; padding: 0; }")
        rules.append("mark { background: #fff1a8; }")
        if ornamentalDivider {
            rules.append("hr { border: none; text-align: center; margin: 1.6em 0; height: 1.2em; } hr::after { content: \"＊　＊　＊\"; color: #666; letter-spacing: 0.2em; }")
        } else {
            rules.append("hr { border: none; border-top: 1px solid #d0d0d5; margin: 2em 0; }")
        }
        switch sheetSeparator {
        case .pageBreak:
            rules.append(".sheet-break { page-break-before: always; break-before: page; height: 0; }")
        case .divider:
            rules.append(".sheet-break { border-top: 1px solid #d0d0d5; margin: 2.4em 0; }")
        case .space:
            rules.append(".sheet-break { height: 3em; }")
        }
        rules.append("table { border-collapse: collapse; margin: 1em 0; }")
        rules.append("th, td { border: 1px solid #d0d0d5; padding: 6px 10px; text-align: left; vertical-align: top; text-indent: 0; }")
        rules.append("th { background: #f6f6f8; }")
        rules.append("img { max-width: 100%; }")
        rules.append("p.image { text-indent: 0; text-align: center; }")
        if chapterBreak, media == .print {
            rules.append("h1 { page-break-before: always; break-before: page; }")
            rules.append("body > h1:first-child, .sheet-break + h1, .toc + h1, .toc h1 { page-break-before: auto; break-before: auto; }")
        }
        rules.append(".footnotes { font-size: 0.85em; color: #555; border-top: 1px solid #e0e0e5; margin-top: 3em; }")
        rules.append(".footnotes p, .footnotes li { text-indent: 0; text-align: left; }")
        rules.append(".math-display { text-align: center; margin: 1em 0; text-indent: 0; }")
        rules.append("img.math { display: inline; margin: 0; }")
        rules.append(".toc { page-break-after: always; break-after: page; }")
        rules.append(".toc h1 { text-align: center; }")
        rules.append(".toc ol { list-style: none; padding: 0; margin: 0; }")
        rules.append(".toc li { margin: 0.35em 0; display: flex; align-items: baseline; }")
        rules.append(".toc li .title { flex: 0 1 auto; }")
        rules.append(".toc li .dots { flex: 1 1 auto; border-bottom: 1px dotted #999; margin: 0 0.4em; }")
        rules.append(".toc li .page { flex: 0 0 auto; }")
        for level in 2...6 { rules.append(".toc li.l\(level) { padding-left: \(level - 1)em; }") }
        return rules.joined(separator: "\n")
    }

    public enum Media: Sendable { case screen, print, ebook }

    private func fmt(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.2f", v).replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
    }
}

extension MarkdownExport {
    /// 按样式排好的完整 HTML 页面（导出 HTML、生成 PDF 用）。toc：在正文前面放一页目录（PDF 用；页码先空着，排完再填）。
    public static func htmlDocument(_ markdown: String, title: String, style: ExportStyle, media: ExportStyle.Media,
                                    tocPages: [Int]? = nil) -> String {
        let doc = ExportDocument.parse(markdown)
        var body = ""
        if style.tableOfContents, media != .ebook {
            body += tableOfContents(doc, style: style, pages: tocPages) + "\n"
        }
        body += html(doc)
        return """
        <!doctype html>
        <html lang="zh-Hans"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escape(title))</title>
        <style>
        \(style.css(for: media))
        </style></head><body>
        \(body)
        </body></html>
        """
    }

    /// 目录：列到 tocDepth 级的标题。pages 给了就是每个标题在第几页（PDF 排完一遍才知道），没给留空。
    public static func tableOfContents(_ doc: ExportDocument, style: ExportStyle, pages: [Int]?) -> String {
        let items = doc.headings.enumerated().filter { $0.element.level <= style.tocDepth }
        guard !items.isEmpty else { return "" }
        var lines = [#"<nav class="toc"><h1>目录</h1><ol>"#]
        for (k, item) in items.enumerated() {
            let page = pages.flatMap { $0.indices.contains(k) ? String($0[k]) : nil } ?? "\u{2007}\u{2007}"
            lines.append(#"<li class="l\#(item.element.level)"><span class="title">\#(escape(item.element.text))</span><span class="dots"></span><span class="page">\#(page)</span></li>"#)
        }
        lines.append("</ol></nav>")
        return lines.joined(separator: "\n")
    }

    /// 目录里列的那些标题（PDF 排完找它们在第几页、加书签用），和 tableOfContents 列的一样。
    public static func tocHeadings(_ markdown: String, depth: Int) -> [(level: Int, text: String)] {
        ExportDocument.parse(markdown).headings.filter { $0.level <= depth }
    }
}

/// PDF 排完以后，在每页的文字里按顺序找标题：第几页、在那页文字里的位置（目录页码、书签用）。
/// 比的时候去掉空白（长标题会折行，PDF 里的文字带换行），按 Unicode 兼容规则归一（PDF 里抽出来的字常是
/// 「⽬」「⾬」这种康熙部首字形，全角半角也可能不一样）。找不到的是 nil，后面的接着从上一个找到的地方往后找。
public enum PDFHeadingLocator {
    static func normalized(_ ch: Character) -> [Character] {
        Array(String(ch).precomposedStringWithCompatibilityMapping).filter { !$0.isWhitespace }
    }

    /// 部首字形（康熙部首、部首补充）：PDF 字体常把「长」「风」抽成「⻓」「⻛」，兼容规则也换不回来，比的时候当作哪个字都行。
    static func isRadical(_ ch: Character) -> Bool {
        guard let u = ch.unicodeScalars.first?.value else { return false }
        return (0x2E80...0x2FDF).contains(u)
    }

    public static func locate(_ headings: [String], in pages: [String]) -> [(page: Int, offset: Int)?] {
        // 每页去掉空白、归一后的字，和每个字在原文里的位置
        let stripped: [(chars: [Character], origin: [Int])] = pages.map { page in
            var chars: [Character] = [], origin: [Int] = []
            var offset = 0
            for ch in page {
                for n in normalized(ch) { chars.append(n); origin.append(offset) }
                offset += ch.utf16.count
            }
            return (chars, origin)
        }
        var result: [(page: Int, offset: Int)?] = []
        var page = 0, pos = 0
        for heading in headings {
            let needle = heading.flatMap(normalized)
            guard !needle.isEmpty else { result.append(nil); continue }
            var found: (Int, Int)?
            var p = page, start = pos
            while p < stripped.count, found == nil {
                let hay = stripped[p].chars
                if hay.count >= needle.count, start <= hay.count - needle.count {
                    var i = start
                    while i <= hay.count - needle.count {
                        var j = 0
                        while j < needle.count, hay[i + j] == needle[j] || isRadical(hay[i + j]) { j += 1 }
                        if j == needle.count { found = (p, i); break }
                        i += 1
                    }
                }
                if found == nil { p += 1; start = 0 }
            }
            if let (fp, fi) = found {
                result.append((fp, stripped[fp].origin[fi]))
                page = fp
                pos = fi + needle.count
            } else {
                result.append(nil)
            }
        }
        return result
    }
}

extension MarkdownExport {
    /// 只有目录的一页（PDF 用：正文排完知道每个标题在第几页了，再单独排目录放在前面）。
    public static func tocDocument(_ markdown: String, title: String, style: ExportStyle, pages: [Int]?) -> String {
        let toc = tableOfContents(ExportDocument.parse(markdown), style: style, pages: pages)
        return """
        <!doctype html>
        <html lang="zh-Hans"><head><meta charset="utf-8"><title>\(escape(title))</title>
        <style>
        \(style.css(for: .print))
        .toc { page-break-after: auto; break-after: auto; }
        </style></head><body>
        \(toc)
        </body></html>
        """
    }
}
