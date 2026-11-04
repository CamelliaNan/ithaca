import Foundation

/// Markdown → 电子书（ePub 3，带一份 ePub 2 的目录给老阅读器）。
/// 每篇一章，一篇里有一级标题的话每个一级标题另起一章；目录列到样式的目录级数。
/// 图片、公式（App 给了排公式的）放进包里；脚注写成阅读器能点开弹出的样子，放在引用它的那一章末尾。
/// 字号、页边距交给阅读器，样式只管字体、段落、标题这些。
public struct EpubWriter {
    public var style: ExportStyle
    public var title: String
    public var author: String
    /// 封面图（可选）
    public var cover: ExportImage?
    public var loadImage: (String) -> ExportImage?
    public var renderMath: ((String, Bool) -> ExportImage?)?
    /// 书的编号（同一本书每次导出用同一个，阅读器才认得是同一本的新版本）
    public var identifier: String

    public init(style: ExportStyle, title: String, author: String = "", cover: ExportImage? = nil,
                loadImage: @escaping (String) -> ExportImage? = ExportImage.file, renderMath: ((String, Bool) -> ExportImage?)? = nil,
                identifier: String = "urn:uuid:" + UUID().uuidString.lowercased()) {
        self.style = style
        self.title = title
        self.author = author
        self.cover = cover
        self.loadImage = loadImage
        self.renderMath = renderMath
        self.identifier = identifier
    }

    struct Chapter {
        var file: String
        var title: String
        var blocks: [ExportBlock]
        /// 这一章第一个标题的全书序号（标题锚点 h0、h1……接着数）
        var headingStart: Int
    }

    public func data(markdown: String, date: Date = Date()) -> Data {
        let doc = ExportDocument.parse(markdown)
        let chapters = Self.chapters(doc, bookTitle: title)
        var media: [(name: String, data: Data, type: String)] = []
        var cache: [String: String] = [:]
        var count = 0

        func add(_ img: ExportImage, key: String) -> String {
            if let name = cache[key] { return name }
            count += 1
            let name = "images/image\(count).\(img.ext)"
            media.append((name, img.data, Self.mediaType(img.ext)))
            cache[key] = name
            return name
        }
        var o = MarkdownExport.HTMLOptions()
        o.xhtml = true
        o.epubFootnotes = true
        o.override = { kind in
            switch kind {
            case .image(let src, let alt):
                guard let img = loadImage(src) else { return #"<span class="missing-image">［\#(xml(alt.isEmpty ? "图片" : alt))］</span>"# }
                return #"<img src="\#(add(img, key: src))" alt="\#(xml(alt))" />"#
            case .math(let latex, let display):
                guard let img = renderMath?(latex, display) else { return nil }
                let name = add(img, key: "math:\(display):\(latex)")
                let style = String(format: "width:%.1fpx;height:%.1fpx;vertical-align:-%.1fpx", img.width, img.height, img.descent)
                return #"<img class="math" src="\#(name)" alt="\#(xml(latex))" style="\#(style)" />"#
            default:
                return nil
            }
        }

        var zip = ZipWriter()
        zip.add("mimetype", "application/epub+zip", compress: false)
        zip.add("META-INF/container.xml", Self.container)
        zip.add("OEBPS/style.css", style.css(for: .ebook) + "\n" + Self.extraCSS)
        var coverName: String?
        if let cover {
            coverName = "images/cover.\(cover.ext)"
            media.append((coverName!, cover.data, Self.mediaType(cover.ext)))
            zip.add("OEBPS/cover.xhtml", page(title: "封面", body: #"<div class="cover"><img src="\#(coverName!)" alt="\#(xml(title))" /></div>"#))
        }
        for c in chapters {
            var o = o
            o.headingIDStart = c.headingStart
            let numbers = Self.footnotes(in: c.blocks)
            let notes = doc.footnotes.filter { numbers.contains($0.number) }
            let body = MarkdownExport.html(ExportDocument(blocks: c.blocks, footnotes: notes), options: o)
            zip.add("OEBPS/\(c.file)", page(title: c.title, body: body))
        }
        zip.add("OEBPS/nav.xhtml", nav(doc, chapters: chapters))
        zip.add("OEBPS/toc.ncx", ncx(doc, chapters: chapters))
        zip.add("OEBPS/content.opf", opf(chapters: chapters, media: media.map { ($0.name, $0.type) }, cover: coverName, date: date))
        for m in media { zip.add("OEBPS/\(m.name)", m.data, compress: false) }
        return zip.archive(date: date)
    }

    // MARK: - 分章

    /// 篇与篇之间分章；一篇里的一级标题前面也分章（第一块就是一级标题的不再分）。
    static func chapters(_ doc: ExportDocument, bookTitle: String) -> [Chapter] {
        var chapters: [Chapter] = []
        var current: [ExportBlock] = []
        var headingCount = 0
        var start = 0
        func close() {
            guard current.contains(where: { if case .sheetBreak = $0 { return false }; return true }) else {
                current = []
                return
            }
            let title = current.lazy.compactMap { b -> String? in
                if case .heading(_, let runs) = b { return ExportDocument.plain(runs) }
                return nil
            }.first ?? (chapters.isEmpty ? bookTitle : "\(bookTitle)（\(chapters.count + 1)）")
            chapters.append(Chapter(file: "chapter\(chapters.count + 1).xhtml", title: title, blocks: current, headingStart: start))
            current = []
        }
        for block in doc.blocks {
            switch block {
            case .sheetBreak:
                close()
                start = headingCount
            case .heading(let level, _):
                if level == 1, !current.isEmpty {
                    close()
                    start = headingCount
                }
                current.append(block)
                headingCount += 1
            default:
                current.append(block)
            }
        }
        close()
        if chapters.isEmpty {
            chapters.append(Chapter(file: "chapter1.xhtml", title: bookTitle, blocks: [], headingStart: 0))
        }
        return chapters
    }

    /// 这几块里引用了哪些脚注。
    static func footnotes(in blocks: [ExportBlock]) -> Set<Int> {
        var out: Set<Int> = []
        func scan(_ runs: [ExportRun]) {
            for r in runs { if case .footnote(let n) = r.kind { out.insert(n) } }
        }
        for b in blocks {
            switch b {
            case .heading(_, let runs), .paragraph(let runs): scan(runs)
            case .quote(let paras): paras.forEach(scan)
            case .list(_, _, let items): items.forEach { scan($0.runs) }
            case .table(let header, let rows, _):
                header?.forEach(scan)
                rows.forEach { $0.forEach(scan) }
            default: break
            }
        }
        return out
    }

    // MARK: - 包里的文件

    static let container = """
    <?xml version="1.0" encoding="UTF-8"?>
    <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
    <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
    </container>
    """

    static let extraCSS = """
    .cover { text-align: center; margin: 0; padding: 0; }
    .cover img { max-width: 100%; max-height: 100%; }
    .missing-image { color: #888; }
    aside { font-size: 0.85em; color: #555; }
    """

    static func mediaType(_ ext: String) -> String {
        switch ext {
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        default: "image/png"
        }
    }

    func page(title: String, body: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="zh-Hans" lang="zh-Hans">
        <head><meta charset="utf-8" /><title>\(xml(title))</title><link rel="stylesheet" type="text/css" href="style.css" /></head>
        <body>
        \(body)
        </body>
        </html>
        """
    }

    /// 目录里的一项：哪一章、锚点、第几级、字。
    private func tocEntries(_ doc: ExportDocument, chapters: [Chapter]) -> [(file: String, anchor: String?, level: Int, text: String)] {
        var entries: [(String, String?, Int, String)] = []
        let headings = doc.headings
        for c in chapters {
            let count = c.blocks.reduce(0) { n, b in if case .heading = b { return n + 1 }; return n }
            let mine = (c.headingStart..<min(headings.count, c.headingStart + count)).filter { headings[$0].level <= max(1, style.tocDepth) }
            if mine.isEmpty {
                entries.append((c.file, nil, 1, c.title))
            } else {
                for k in mine { entries.append((c.file, "h\(k)", headings[k].level, headings[k].text)) }
            }
        }
        return entries
    }

    func nav(_ doc: ExportDocument, chapters: [Chapter]) -> String {
        let entries = tocEntries(doc, chapters: chapters)
        // 按级数套成嵌套的列表
        var html = "<ol>"
        var stack: [Int] = []
        for (k, e) in entries.enumerated() {
            let level = e.level
            if k > 0 {
                if level > stack.last! {
                    html += "<ol>"
                    stack.append(level)
                } else {
                    html += "</li>"
                    while stack.count > 1, level < stack.last! {
                        stack.removeLast()
                        html += "</ol></li>"
                    }
                }
            } else {
                stack = [level]
            }
            let href = e.file + (e.anchor.map { "#\($0)" } ?? "")
            html += #"<li><a href="\#(href)">\#(xml(e.text.isEmpty ? "（无标题）" : e.text))</a>"#
        }
        if !entries.isEmpty { html += "</li>" }
        while stack.count > 1 {
            stack.removeLast()
            html += "</ol></li>"
        }
        html += "</ol>"
        return page(title: "目录", body: #"<nav epub:type="toc" id="toc"><h1>目录</h1>\#(html)</nav>"#)
    }

    func ncx(_ doc: ExportDocument, chapters: [Chapter]) -> String {
        let entries = tocEntries(doc, chapters: chapters)
        var points = ""
        for (k, e) in entries.enumerated() {
            let src = e.file + (e.anchor.map { "#\($0)" } ?? "")
            points += #"<navPoint id="p\#(k + 1)" playOrder="\#(k + 1)"><navLabel><text>\#(xml(e.text.isEmpty ? "（无标题）" : e.text))</text></navLabel><content src="\#(src)"/></navPoint>"#
        }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
        <head><meta name="dtb:uid" content="\(xml(identifier))"/><meta name="dtb:depth" content="1"/></head>
        <docTitle><text>\(xml(title))</text></docTitle>
        <navMap>\(points)</navMap>
        </ncx>
        """
    }

    func opf(chapters: [Chapter], media: [(name: String, type: String)], cover: String?, date: Date) -> String {
        let stamp = ISO8601DateFormatter().string(from: date)
        var manifest = #"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#
        manifest += #"<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>"#
        manifest += #"<item id="css" href="style.css" media-type="text/css"/>"#
        var spine = ""
        if cover != nil {
            manifest += #"<item id="cover" href="cover.xhtml" media-type="application/xhtml+xml"/>"#
            spine += #"<itemref idref="cover" linear="yes"/>"#
        }
        for (k, c) in chapters.enumerated() {
            manifest += #"<item id="c\#(k + 1)" href="\#(c.file)" media-type="application/xhtml+xml"/>"#
            spine += #"<itemref idref="c\#(k + 1)"/>"#
        }
        for (k, m) in media.enumerated() {
            let isCover = m.name == cover
            manifest += #"<item id="\#(isCover ? "cover-image" : "img\(k + 1)")" href="\#(m.name)" media-type="\#(m.type)"\#(isCover ? #" properties="cover-image""# : "")/>"#
        }
        let creator = author.isEmpty ? "" : "<dc:creator>\(xml(author))</dc:creator>"
        let coverMeta = cover != nil ? #"<meta name="cover" content="cover-image"/>"# : ""
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid" xml:lang="zh-Hans">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
        <dc:identifier id="bookid">\(xml(identifier))</dc:identifier><dc:title>\(xml(title))</dc:title>\(creator)<dc:language>zh-Hans</dc:language>
        <meta property="dcterms:modified">\(stamp.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression))</meta>\(coverMeta)
        </metadata>
        <manifest>\(manifest)</manifest>
        <spine toc="ncx">\(spine)</spine>
        </package>
        """
    }
}
