import Foundation
import ImageIO

/// 导出时要嵌进去的一张图：数据、扩展名、显示多大（点）。
public struct ExportImage: Sendable {
    public var data: Data
    public var ext: String
    public var width: Double
    public var height: Double
    /// 公式图：基线往下多少（点），排在句子里时往下挪这么多
    public var descent: Double

    public init(data: Data, ext: String, width: Double, height: Double, descent: Double = 0) {
        self.data = data
        self.ext = ext.lowercased()
        self.width = width
        self.height = height
        self.descent = descent
    }

    /// 读本地图片（file:// 或绝对路径），量出大小（按 72 dpi 算点数，Retina 截图按像素密度折回来）。网络图片不读。
    public static func file(_ src: String) -> ExportImage? {
        let url: URL
        if src.hasPrefix("file://") {
            guard let u = URL(string: src) else { return nil }
            url = u
        } else if src.hasPrefix("/") {
            url = URL(fileURLWithPath: src)
        } else {
            return nil
        }
        guard let data = try? Data(contentsOf: url),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Double, let h = props[kCGImagePropertyPixelHeight] as? Double else { return nil }
        let dpi = (props[kCGImagePropertyDPIWidth] as? Double).flatMap { $0 > 0 ? $0 : nil } ?? 72
        var ext = url.pathExtension.lowercased()
        if ext == "jpeg" { ext = "jpg" }
        guard ["png", "jpg", "gif"].contains(ext) else { return nil }
        return ExportImage(data: data, ext: ext, width: w * 72 / dpi, height: h * 72 / dpi)
    }
}

/// Markdown → Word 文档（.docx）。按导出样式设字体、段落、纸张、页边距、页码、目录；
/// 标题用 Word 的「标题 1–6」样式（导航窗格、目录认得），脚注是 Word 的脚注，列表是 Word 的编号，表格有框线，图片嵌进去。
/// 公式：App 给了排公式的就嵌成图，不然留 LaTeX 原文。
public struct DocxWriter {
    public var style: ExportStyle
    public var title: String
    public var author: String
    /// 找图片：给 Markdown 里的地址，返回图（App 默认读本地文件）。
    public var loadImage: (String) -> ExportImage?
    /// 公式排成图（LaTeX、是不是单独一行）。
    public var renderMath: ((String, Bool) -> ExportImage?)?

    public init(style: ExportStyle, title: String, author: String = "",
                loadImage: @escaping (String) -> ExportImage? = ExportImage.file, renderMath: ((String, Bool) -> ExportImage?)? = nil) {
        self.style = style
        self.title = title
        self.author = author
        self.loadImage = loadImage
        self.renderMath = renderMath
    }

    public func data(markdown: String, date: Date = Date()) -> Data {
        var ctx = Context(writer: self)
        let doc = ExportDocument.parse(markdown)
        ctx.defined = Set(doc.footnotes.map(\.number).filter { $0 != Int.max })
        let body = ctx.body(doc)
        let footnotes = ctx.footnotesXML(doc)

        var zip = ZipWriter()
        zip.add("[Content_Types].xml", ctx.contentTypes(hasFootnotes: footnotes != nil))
        zip.add("_rels/.rels", Self.packageRels)
        zip.add("docProps/core.xml", coreXML(date: date))
        zip.add("docProps/app.xml", #"\#(Self.xmlHeader)<Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties"><Application>Ithaca</Application></Properties>"#)
        zip.add("word/document.xml", ctx.documentXML(body))
        zip.add("word/styles.xml", stylesXML())
        zip.add("word/settings.xml", settingsXML(hasFootnotes: footnotes != nil))
        zip.add("word/numbering.xml", ctx.numberingXML())
        if let footnotes { zip.add("word/footnotes.xml", footnotes) }
        if style.pageNumbers { zip.add("word/footer1.xml", Self.footerXML) }
        zip.add("word/_rels/document.xml.rels", ctx.documentRels(hasFootnotes: footnotes != nil))
        for m in ctx.media { zip.add("word/media/\(m.name)", m.data, compress: false) }
        return zip.archive(date: date)
    }

    // MARK: - 量度

    static let xmlHeader = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"#
    static let ns = #"xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture""#

    /// 点 → 缇（1/20 点，Word 的长度单位）
    static func twips(_ pt: Double) -> Int { Int((pt * 20).rounded()) }
    /// 点 → EMU（图片大小的单位）
    static func emu(_ pt: Double) -> Int { Int((pt * 12700).rounded()) }
    static func pt(mm: Double) -> Double { mm * 72 / 25.4 }

    /// 正文栏宽（点）。
    var textWidth: Double { style.paper.size.width - 2 * Self.pt(mm: style.margin) }

    // MARK: - 包里的固定部分

    static let packageRels = """
    \(xmlHeader)<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
    <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>\
    <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>\
    <Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" Target="docProps/app.xml"/>\
    </Relationships>
    """

    static let footerXML = """
    \(xmlHeader)<w:ftr \(ns)><w:p><w:pPr><w:pStyle w:val="Footer"/><w:jc w:val="center"/></w:pPr>\
    <w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText xml:space="preserve"> PAGE </w:instrText></w:r>\
    <w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:t>1</w:t></w:r><w:r><w:fldChar w:fldCharType="end"/></w:r></w:p></w:ftr>
    """

    func coreXML(date: Date) -> String {
        let stamp = ISO8601DateFormatter().string(from: date)
        return """
        \(Self.xmlHeader)<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" \
        xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">\
        <dc:title>\(xml(title))</dc:title><dc:creator>\(xml(author))</dc:creator>\
        <dcterms:created xsi:type="dcterms:W3CDTF">\(stamp)</dcterms:created><dcterms:modified xsi:type="dcterms:W3CDTF">\(stamp)</dcterms:modified>\
        </cp:coreProperties>
        """
    }

    func settingsXML(hasFootnotes: Bool) -> String {
        // 有目录时让 Word 打开就更新一下域（目录的页码要排完才知道）
        let update = style.tableOfContents ? #"<w:updateFields w:val="true"/>"# : ""
        let notes = hasFootnotes ? #"<w:footnotePr><w:footnote w:id="-1"/><w:footnote w:id="0"/></w:footnotePr>"# : ""
        return """
        \(Self.xmlHeader)<w:settings \(Self.ns)>\(update)<w:defaultTabStop w:val="420"/>\
        <w:characterSpacingControl w:val="compressPunctuation"/>\(notes)<w:compat><w:compatSetting w:name="compatibilityMode" w:uri="http://schemas.microsoft.com/office/word" w:val="15"/></w:compat></w:settings>
        """
    }

    // MARK: - 样式

    func stylesXML() -> String {
        let (ascii, eastAsia) = style.font == .serif ? ("Times New Roman", "Songti SC") : ("Helvetica Neue", "PingFang SC")
        let size = Int((style.fontSize * 2).rounded())
        let line = Int((style.lineHeight * 240).rounded())
        let after = Self.twips(style.paragraphSpacing * style.fontSize)
        let indent = style.firstLineIndent ? #"<w:ind w:firstLineChars="200" w:firstLine="\#(Self.twips(style.fontSize * 2))"/>"# : ""
        let jc = style.justify ? #"<w:jc w:val="both"/>"# : ""
        let noIndent = #"<w:ind w:firstLineChars="0" w:firstLine="0"/>"#
        var s = """
        \(Self.xmlHeader)<w:styles \(Self.ns)>\
        <w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="\(ascii)" w:hAnsi="\(ascii)" w:eastAsia="\(eastAsia)" w:cs="\(ascii)"/>\
        <w:sz w:val="\(size)"/><w:szCs w:val="\(size)"/><w:lang w:val="en-US" w:eastAsia="zh-CN"/></w:rPr></w:rPrDefault>\
        <w:pPrDefault><w:pPr><w:spacing w:after="\(after)" w:line="\(line)" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults>\
        <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/><w:pPr>\(indent)\(jc)</w:pPr></w:style>
        """
        let headingSizes = [1.6, 1.3, 1.12, 1.0, 1.0, 1.0]
        for level in 1...6 {
            let hs = Int((style.fontSize * headingSizes[level - 1] * 2).rounded())
            let center = style.centerHeadings ? #"<w:jc w:val="center"/>"# : #"<w:jc w:val="left"/>"#
            let before = Self.twips(style.fontSize * (level == 1 && style.centerHeadings ? 2.4 : 1.4))
            s += """
            <w:style w:type="paragraph" w:styleId="Heading\(level)"><w:name w:val="heading \(level)"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/>\
            <w:pPr><w:keepNext/><w:keepLines/>\(level == 1 && style.chapterBreak ? "<w:pageBreakBefore/>" : "")<w:spacing w:before="\(before)" w:after="\(Self.twips(style.fontSize * 0.7))" w:line="300" w:lineRule="auto"/>\(noIndent)\(center)<w:outlineLvl w:val="\(level - 1)"/></w:pPr>\
            <w:rPr><w:b/><w:bCs/><w:sz w:val="\(hs)"/><w:szCs w:val="\(hs)"/></w:rPr></w:style>
            """
        }
        s += """
        <w:style w:type="paragraph" w:styleId="Title"><w:name w:val="Title"/><w:basedOn w:val="Normal"/><w:pPr>\(noIndent)<w:jc w:val="center"/></w:pPr><w:rPr><w:b/><w:sz w:val="\(size * 2)"/></w:rPr></w:style>\
        <w:style w:type="paragraph" w:styleId="TOCHeading"><w:name w:val="TOC Heading"/><w:basedOn w:val="Heading1"/><w:next w:val="Normal"/><w:pPr><w:jc w:val="center"/><w:outlineLvl w:val="9"/></w:pPr></w:style>
        """
        for level in 1...3 {
            s += #"<w:style w:type="paragraph" w:styleId="TOC\#(level)"><w:name w:val="toc \#(level)"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:pPr><w:tabs><w:tab w:val="right" w:leader="dot" w:pos="\#(Self.twips(textWidth))"/></w:tabs><w:spacing w:after="60"/><w:ind w:left="\#(Self.twips(style.fontSize * Double(level - 1)))" w:firstLineChars="0" w:firstLine="0"/><w:jc w:val="left"/></w:pPr></w:style>"#
        }
        s += """
        <w:style w:type="paragraph" w:styleId="Quote"><w:name w:val="Quote"/><w:basedOn w:val="Normal"/><w:qFormat/>\
        <w:pPr><w:pBdr><w:left w:val="single" w:sz="18" w:space="8" w:color="D0D0D5"/></w:pBdr><w:ind w:left="\(Self.twips(style.fontSize * 1.5))" w:firstLineChars="0" w:firstLine="0"/></w:pPr><w:rPr><w:color w:val="555555"/></w:rPr></w:style>\
        <w:style w:type="paragraph" w:styleId="ListParagraph"><w:name w:val="List Paragraph"/><w:basedOn w:val="Normal"/><w:qFormat/><w:pPr><w:spacing w:after="\(after / 2)"/>\(noIndent)</w:pPr></w:style>\
        <w:style w:type="paragraph" w:styleId="CodeBlock"><w:name w:val="Code Block"/><w:basedOn w:val="Normal"/>\
        <w:pPr><w:shd w:val="clear" w:color="auto" w:fill="F6F6F8"/><w:spacing w:before="120" w:after="\(max(after, 120))" w:line="260" w:lineRule="auto"/>\(noIndent)<w:jc w:val="left"/></w:pPr>\
        <w:rPr><w:rFonts w:ascii="Menlo" w:hAnsi="Menlo" w:cs="Menlo"/><w:sz w:val="\(max(16, size - 3))"/></w:rPr></w:style>\
        <w:style w:type="paragraph" w:styleId="Centered"><w:name w:val="Centered"/><w:basedOn w:val="Normal"/><w:pPr>\(noIndent)<w:jc w:val="center"/></w:pPr></w:style>\
        <w:style w:type="paragraph" w:styleId="TableText"><w:name w:val="Table Text"/><w:basedOn w:val="Normal"/><w:pPr><w:spacing w:before="40" w:after="40" w:line="264" w:lineRule="auto"/>\(noIndent)<w:jc w:val="left"/></w:pPr></w:style>\
        <w:style w:type="paragraph" w:styleId="FootnoteText"><w:name w:val="footnote text"/><w:basedOn w:val="Normal"/><w:pPr><w:spacing w:after="60" w:line="240" w:lineRule="auto"/>\(noIndent)<w:jc w:val="left"/></w:pPr><w:rPr><w:sz w:val="\(max(16, size - 4))"/></w:rPr></w:style>\
        <w:style w:type="paragraph" w:styleId="Footer"><w:name w:val="footer"/><w:basedOn w:val="Normal"/><w:pPr>\(noIndent)</w:pPr><w:rPr><w:sz w:val="\(max(16, size - 3))"/></w:rPr></w:style>\
        <w:style w:type="character" w:styleId="FootnoteReference"><w:name w:val="footnote reference"/><w:rPr><w:vertAlign w:val="superscript"/></w:rPr></w:style>\
        <w:style w:type="character" w:styleId="Hyperlink"><w:name w:val="Hyperlink"/><w:rPr><w:color w:val="0563C1"/><w:u w:val="single"/></w:rPr></w:style>\
        <w:style w:type="character" w:styleId="InlineCode"><w:name w:val="Inline Code"/><w:rPr><w:rFonts w:ascii="Menlo" w:hAnsi="Menlo" w:cs="Menlo"/><w:shd w:val="clear" w:color="auto" w:fill="F2F2F5"/></w:rPr></w:style>\
        </w:styles>
        """
        return s
    }

    // MARK: - 生成过程（关系编号、图片、列表编号）

    struct Media {
        var name: String
        var data: Data
        var rel: String
    }

    struct Context {
        let writer: DocxWriter
        var rels: [(id: String, type: String, target: String, external: Bool)] = []
        var media: [Media] = []
        /// 有序列表各自一个编号实例（从几开始）
        var orderedLists: [Int] = []
        var drawingID = 0
        /// 有内容的脚注编号（引用了但没写内容的不能写成 Word 脚注，不然 Word 打不开）
        var defined: Set<Int> = []
        /// 下一段从新的一页开始（目录后面、篇与篇之间）。写成段落的「段前分页」，不塞分页符：
        /// TextEdit、快速查看这些简化的读法会把分页符显示成一个方框
        var pendingBreak = false

        mutating func breakBefore() -> String {
            guard pendingBreak else { return "" }
            pendingBreak = false
            return "<w:pageBreakBefore/>"
        }

        /// 不是一段字的块（列表、表格……）前面要分页：只好放一个分页符
        mutating func breakParagraph() -> String {
            guard pendingBreak else { return "" }
            pendingBreak = false
            return #"<w:p><w:r><w:br w:type="page"/></w:r></w:p>"#
        }

        init(writer: DocxWriter) { self.writer = writer }

        var style: ExportStyle { writer.style }

        mutating func rel(type: String, target: String, external: Bool = false) -> String {
            let id = "rId\(rels.count + 10)"
            rels.append((id, type, target, external))
            return id
        }

        // MARK: 正文

        mutating func body(_ doc: ExportDocument) -> String {
            var out = ""
            if style.tableOfContents {
                out += toc(doc)
            }
            for (k, block) in doc.blocks.enumerated() {
                // 一级标题本来另起一页：文档第一块就是它时不分（不然开头多一张白纸）
                if style.chapterBreak, k == 0, !pendingBreak, case .heading(1, let runs) = block {
                    out += paragraph(runs, pPr: #"<w:pStyle w:val="Heading1"/><w:pageBreakBefore w:val="0"/>"#)
                    continue
                }
                out += self.block(block)
                // 表格不能是最后一块（Word 要求后面跟一段）
                if case .table = block, k == doc.blocks.count - 1 { out += "<w:p/>" }
            }
            return out
        }

        /// 目录：Word 的目录域（打开时更新出页码）；先放好标题列表，在不更新域的软件里也看得到。
        mutating func toc(_ doc: ExportDocument) -> String {
            let items = doc.headings.filter { $0.level <= style.tocDepth }
            guard !items.isEmpty else { return "" }
            var out = #"<w:p><w:pPr><w:pStyle w:val="TOCHeading"/></w:pPr><w:r><w:t>目录</w:t></w:r></w:p>"#
            let depth = max(1, min(style.tocDepth, 9))
            for (k, item) in items.enumerated() {
                var p = #"<w:p><w:pPr><w:pStyle w:val="TOC\#(min(3, item.level))"/></w:pPr>"#
                if k == 0 {
                    p += #"<w:r><w:fldChar w:fldCharType="begin" w:dirty="true"/></w:r><w:r><w:instrText xml:space="preserve"> TOC \o "1-\#(depth)" \h \z \u </w:instrText></w:r><w:r><w:fldChar w:fldCharType="separate"/></w:r>"#
                }
                p += "<w:r>\(text(item.text))</w:r>"
                if k == items.count - 1 { p += #"<w:r><w:fldChar w:fldCharType="end"/></w:r>"# }
                out += p + "</w:p>"
            }
            pendingBreak = true
            return out
        }

        mutating func block(_ block: ExportBlock) -> String {
            switch block {
            case .heading(let level, let runs):
                return paragraph(runs, pPr: #"<w:pStyle w:val="Heading\#(min(6, max(1, level)))"/>"# + breakBefore())
            case .paragraph(let runs):
                // 只有一张图的段落：居中、不缩进
                if runs.count == 1, case .image = runs[0].kind {
                    return paragraph(runs, pPr: #"<w:pStyle w:val="Centered"/>"# + breakBefore())
                }
                return paragraph(runs, pPr: breakBefore())
            case .sheetBreak:
                switch style.sheetSeparator {
                case .pageBreak:
                    pendingBreak = true
                    return ""
                case .divider: return #"<w:p><w:pPr><w:pBdr><w:bottom w:val="single" w:sz="6" w:space="1" w:color="D0D0D5"/></w:pBdr><w:spacing w:before="240" w:after="480"/></w:pPr></w:p>"#
                case .space: return #"<w:p><w:pPr><w:spacing w:after="480"/></w:pPr></w:p>"#
                }
            default:
                return breakParagraph() + other(block)
            }
        }

        mutating func other(_ block: ExportBlock) -> String {
            switch block {
            case .heading, .paragraph, .sheetBreak:
                return ""
            case .quote(let paras):
                return paras.map { paragraph($0, pPr: #"<w:pStyle w:val="Quote"/>"#) }.joined()
            case .list(let ordered, let start, let items):
                let numID: Int
                if ordered {
                    orderedLists.append(start)
                    numID = orderedLists.count + 1   // 1 是无序列表
                } else {
                    numID = 1
                }
                return items.map {
                    paragraph($0.runs, pPr: #"<w:pStyle w:val="ListParagraph"/><w:numPr><w:ilvl w:val="\#(min(8, $0.level))"/><w:numId w:val="\#(numID)"/></w:numPr>"#)
                }.joined()
            case .code(_, let code):
                let lines = code.components(separatedBy: "\n")
                let runs = lines.enumerated().map { k, line in
                    (k > 0 ? "<w:r><w:br/></w:r>" : "") + "<w:r>\(text(line))</w:r>"
                }.joined()
                return #"<w:p><w:pPr><w:pStyle w:val="CodeBlock"/></w:pPr>\#(runs)</w:p>"#
            case .table(let header, let rows, let alignments):
                return table(header: header, rows: rows, alignments: alignments)
            case .displayMath(let latex):
                return paragraph([ExportRun(.math(latex: latex, display: true))], pPr: #"<w:pStyle w:val="Centered"/>"#)
            case .divider:
                return divider()
            }
        }

        func divider() -> String {
            if style.ornamentalDivider {
                return #"<w:p><w:pPr><w:pStyle w:val="Centered"/><w:spacing w:before="240" w:after="240"/></w:pPr><w:r><w:rPr><w:color w:val="666666"/></w:rPr><w:t>＊　＊　＊</w:t></w:r></w:p>"#
            }
            return #"<w:p><w:pPr><w:pBdr><w:bottom w:val="single" w:sz="6" w:space="1" w:color="D0D0D5"/></w:pBdr><w:spacing w:before="120" w:after="240"/></w:pPr></w:p>"#
        }

        mutating func paragraph(_ runs: [ExportRun], pPr: String, jc: String? = nil) -> String {
            let props = pPr + (jc.map { #"<w:jc w:val="\#($0)"/>"# } ?? "")
            return "<w:p>" + (props.isEmpty ? "" : "<w:pPr>\(props)</w:pPr>") + inline(runs) + "</w:p>"
        }

        // MARK: 行内

        /// 一串字：同一个链接的几段合进一个超链接。
        mutating func inline(_ runs: [ExportRun]) -> String {
            var out = ""
            var k = 0
            while k < runs.count {
                let link = runs[k].link
                var j = k
                var body = ""
                while j < runs.count, runs[j].link == link {
                    body += run(runs[j], linked: link != nil)
                    j += 1
                }
                if let link {
                    let id = rel(type: "http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink", target: link, external: true)
                    out += #"<w:hyperlink r:id="\#(id)">\#(body)</w:hyperlink>"#
                } else {
                    out += body
                }
                k = j
            }
            return out
        }

        mutating func run(_ r: ExportRun, linked: Bool) -> String {
            switch r.kind {
            case .text(let s):
                return "<w:r>\(rPr(r.marks, linked: linked))\(text(s))</w:r>"
            case .lineBreak:
                return "<w:r><w:br/></w:r>"
            case .footnote(let n):
                guard defined.contains(n) else {
                    return #"<w:r><w:rPr><w:vertAlign w:val="superscript"/></w:rPr><w:t>\#(n)</w:t></w:r>"#
                }
                return #"<w:r><w:rPr><w:rStyle w:val="FootnoteReference"/></w:rPr><w:footnoteReference w:id="\#(n)"/></w:r>"#
            case .image(let src, let alt):
                guard let img = writer.loadImage(src) else { return "<w:r>\(text(alt.isEmpty ? "［图片］" : "［\(alt)］"))</w:r>" }
                return drawing(img, alt: alt)
            case .math(let latex, let display):
                if let img = writer.renderMath?(latex, display) {
                    return drawing(img, alt: latex, baselineShift: display ? 0 : img.descent)
                }
                let source = display ? "$$\(latex)$$" : "$\(latex)$"
                return #"<w:r><w:rPr><w:rStyle w:val="InlineCode"/></w:rPr>\#(text(source))</w:r>"#
            }
        }

        func rPr(_ marks: ExportMarks, linked: Bool) -> String {
            var p = ""
            if linked { p += #"<w:rStyle w:val="Hyperlink"/>"# } else if marks.contains(.code) { p += #"<w:rStyle w:val="InlineCode"/>"# }
            if marks.contains(.bold) { p += "<w:b/><w:bCs/>" }
            if marks.contains(.italic) { p += "<w:i/><w:iCs/>" }
            if marks.contains(.strike) { p += "<w:strike/>" }
            if marks.contains(.highlight) { p += #"<w:highlight w:val="yellow"/>"# }
            return p.isEmpty ? "" : "<w:rPr>\(p)</w:rPr>"
        }

        /// 一段字：Tab 换成 Word 的 Tab，其余原样（前后的空格保留）。
        func text(_ s: String) -> String {
            let parts = s.components(separatedBy: "\t")
            return parts.enumerated().map { k, p in
                (k > 0 ? "<w:tab/>" : "") + (p.isEmpty ? "" : #"<w:t xml:space="preserve">\#(xml(p))</w:t>"#)
            }.joined()
        }

        /// 嵌一张图（放不下就按栏宽缩）。
        mutating func drawing(_ img: ExportImage, alt: String, baselineShift: Double = 0) -> String {
            var w = img.width, h = img.height
            let maxW = writer.textWidth
            if w > maxW { h = h * maxW / w; w = maxW }
            let name = "image\(media.count + 1).\(img.ext)"
            let id = rel(type: "http://schemas.openxmlformats.org/officeDocument/2006/relationships/image", target: "media/\(name)")
            media.append(Media(name: name, data: img.data, rel: id))
            drawingID += 1
            let cx = DocxWriter.emu(w), cy = DocxWriter.emu(h)
            let shift = baselineShift > 0 ? #"<w:rPr><w:position w:val="-\#(Int((baselineShift * 2).rounded()))"/></w:rPr>"# : ""
            return """
            <w:r>\(shift)<w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0"><wp:extent cx="\(cx)" cy="\(cy)"/>\
            <wp:docPr id="\(drawingID)" name="Picture \(drawingID)" descr="\(xml(alt))"/>\
            <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic>\
            <pic:nvPicPr><pic:cNvPr id="\(drawingID)" name="\(name)"/><pic:cNvPicPr/></pic:nvPicPr>\
            <pic:blipFill><a:blip r:embed="\(id)"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>\
            <pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(cx)" cy="\(cy)"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr>\
            </pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>
            """
        }

        // MARK: 表格

        mutating func table(header: [[ExportRun]]?, rows: [[[ExportRun]]], alignments: [TableAlignment]) -> String {
            let columns = max(header?.count ?? 0, rows.map(\.count).max() ?? 0)
            guard columns > 0 else { return "" }
            let colWidth = DocxWriter.twips(writer.textWidth) / columns
            let border = #"w:val="single" w:sz="4" w:space="0" w:color="BFBFC4""#
            var out = #"<w:tbl><w:tblPr><w:tblW w:w="5000" w:type="pct"/><w:tblBorders><w:top \#(border)/><w:left \#(border)/><w:bottom \#(border)/><w:right \#(border)/><w:insideH \#(border)/><w:insideV \#(border)/></w:tblBorders><w:tblLayout w:type="autofit"/><w:tblCellMar><w:left w:w="100" w:type="dxa"/><w:right w:w="100" w:type="dxa"/></w:tblCellMar></w:tblPr><w:tblGrid>"#
            out += String(repeating: #"<w:gridCol w:w="\#(colWidth)"/>"#, count: columns) + "</w:tblGrid>"
            func align(_ c: Int) -> String {
                switch alignments.indices.contains(c) ? alignments[c] : .none {
                case .center: #"<w:jc w:val="center"/>"#
                case .right: #"<w:jc w:val="right"/>"#
                case .left, .none: ""
                }
            }
            func cells(_ row: [[ExportRun]], header: Bool) -> String {
                var tr = header ? "<w:tr><w:trPr><w:tblHeader/></w:trPr>" : "<w:tr>"
                for c in 0..<columns {
                    var runs = row.indices.contains(c) ? row[c] : []
                    if header { runs = runs.map { var r = $0; r.marks.insert(.bold); return r } }
                    let shade = header ? #"<w:shd w:val="clear" w:color="auto" w:fill="F2F2F5"/>"# : ""
                    tr += #"<w:tc><w:tcPr><w:tcW w:w="\#(colWidth)" w:type="dxa"/>\#(shade)</w:tcPr>"#
                    tr += paragraph(runs, pPr: #"<w:pStyle w:val="TableText"/>\#(align(c))"#) + "</w:tc>"
                }
                return tr + "</w:tr>"
            }
            if let header { out += cells(header, header: true) }
            for r in rows { out += cells(r, header: false) }
            return out + "</w:tbl>"
        }

        // MARK: 别的部件

        mutating func footnotesXML(_ doc: ExportDocument) -> String? {
            let notes = doc.footnotes.filter { $0.number != Int.max }
            guard !notes.isEmpty else { return nil }
            var out = """
            \(DocxWriter.xmlHeader)<w:footnotes \(DocxWriter.ns)>\
            <w:footnote w:type="separator" w:id="-1"><w:p><w:pPr><w:spacing w:after="0" w:line="240" w:lineRule="auto"/></w:pPr><w:r><w:separator/></w:r></w:p></w:footnote>\
            <w:footnote w:type="continuationSeparator" w:id="0"><w:p><w:pPr><w:spacing w:after="0" w:line="240" w:lineRule="auto"/></w:pPr><w:r><w:continuationSeparator/></w:r></w:p></w:footnote>
            """
            for note in notes {
                out += #"<w:footnote w:id="\#(note.number)"><w:p><w:pPr><w:pStyle w:val="FootnoteText"/></w:pPr><w:r><w:rPr><w:rStyle w:val="FootnoteReference"/></w:rPr><w:footnoteRef/></w:r><w:r><w:t xml:space="preserve"> </w:t></w:r>"#
                out += inline(note.runs) + "</w:p></w:footnote>"
            }
            return out + "</w:footnotes>"
        }

        func numberingXML() -> String {
            var out = "\(DocxWriter.xmlHeader)<w:numbering \(DocxWriter.ns)>"
            let bullets = ["•", "◦", "▪"]
            for (abstract, ordered) in [(0, false), (1, true)] {
                out += #"<w:abstractNum w:abstractNumId="\#(abstract)"><w:multiLevelType w:val="hybridMultilevel"/>"#
                for level in 0..<9 {
                    let left = DocxWriter.twips(style.fontSize * 1.8 * Double(level + 1))
                    let fmt = ordered ? "decimal" : "bullet"
                    let text = ordered ? "%\(level + 1)." : bullets[level % 3]
                    out += #"<w:lvl w:ilvl="\#(level)"><w:start w:val="1"/><w:numFmt w:val="\#(fmt)"/><w:lvlText w:val="\#(text)"/><w:lvlJc w:val="left"/><w:pPr><w:ind w:left="\#(left)" w:hanging="\#(DocxWriter.twips(style.fontSize * 1.4))"/></w:pPr></w:lvl>"#
                }
                out += "</w:abstractNum>"
            }
            out += #"<w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>"#
            for (k, start) in orderedLists.enumerated() {
                out += #"<w:num w:numId="\#(k + 2)"><w:abstractNumId w:val="1"/><w:lvlOverride w:ilvl="0"><w:startOverride w:val="\#(start)"/></w:lvlOverride></w:num>"#
            }
            return out + "</w:numbering>"
        }

        func documentXML(_ body: String) -> String {
            let size = style.paper.size
            let m = DocxWriter.twips(DocxWriter.pt(mm: style.margin))
            let footer = style.pageNumbers ? #"<w:footerReference w:type="default" r:id="rIdFooter"/>"# : ""
            return """
            \(DocxWriter.xmlHeader)<w:document \(DocxWriter.ns)><w:body>\(body)\
            <w:sectPr>\(footer)<w:pgSz w:w="\(DocxWriter.twips(size.width))" w:h="\(DocxWriter.twips(size.height))"/>\
            <w:pgMar w:top="\(m)" w:right="\(m)" w:bottom="\(m)" w:left="\(m)" w:header="\(m / 2)" w:footer="\(m / 2)" w:gutter="0"/></w:sectPr>\
            </w:body></w:document>
            """
        }

        func documentRels(hasFootnotes: Bool) -> String {
            let base = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
            var out = """
            \(DocxWriter.xmlHeader)<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
            <Relationship Id="rIdStyles" Type="\(base)styles" Target="styles.xml"/>\
            <Relationship Id="rIdSettings" Type="\(base)settings" Target="settings.xml"/>\
            <Relationship Id="rIdNumbering" Type="\(base)numbering" Target="numbering.xml"/>
            """
            if hasFootnotes { out += #"<Relationship Id="rIdFootnotes" Type="\#(base)footnotes" Target="footnotes.xml"/>"# }
            if style.pageNumbers { out += #"<Relationship Id="rIdFooter" Type="\#(base)footer" Target="footer1.xml"/>"# }
            for r in rels {
                out += #"<Relationship Id="\#(r.id)" Type="\#(r.type)" Target="\#(xml(r.target))"\#(r.external ? #" TargetMode="External""# : "")/>"#
            }
            return out + "</Relationships>"
        }

        func contentTypes(hasFootnotes: Bool) -> String {
            let w = "application/vnd.openxmlformats-officedocument.wordprocessingml"
            var out = """
            \(DocxWriter.xmlHeader)<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\
            <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
            <Default Extension="xml" ContentType="application/xml"/>\
            <Default Extension="png" ContentType="image/png"/><Default Extension="jpg" ContentType="image/jpeg"/><Default Extension="gif" ContentType="image/gif"/>\
            <Override PartName="/word/document.xml" ContentType="\(w).document.main+xml"/>\
            <Override PartName="/word/styles.xml" ContentType="\(w).styles+xml"/>\
            <Override PartName="/word/settings.xml" ContentType="\(w).settings+xml"/>\
            <Override PartName="/word/numbering.xml" ContentType="\(w).numbering+xml"/>\
            <Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>\
            <Override PartName="/docProps/app.xml" ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/>
            """
            if hasFootnotes { out += #"<Override PartName="/word/footnotes.xml" ContentType="\#(w).footnotes+xml"/>"# }
            if style.pageNumbers { out += #"<Override PartName="/word/footer1.xml" ContentType="\#(w).footer+xml"/>"# }
            return out + "</Types>"
        }
    }
}

/// XML 里的文字：转义，去掉 XML 不允许的控制字符（不然 Word 打不开整个文件）。
func xml(_ s: String) -> String {
    var out = ""
    out.reserveCapacity(s.utf16.count)
    for u in s.unicodeScalars {
        switch u {
        case "&": out += "&amp;"
        case "<": out += "&lt;"
        case ">": out += "&gt;"
        case "\"": out += "&quot;"
        case "\t", "\n", "\r": out.unicodeScalars.append(u)
        default:
            if u.value < 0x20 || u.value == 0xFFFE || u.value == 0xFFFF { continue }
            out.unicodeScalars.append(u)
        }
    }
    return out
}
