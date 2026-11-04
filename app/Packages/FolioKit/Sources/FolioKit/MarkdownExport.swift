import Foundation

/// 导出：Markdown → HTML（复制为 HTML / 富文本、导出 HTML / PDF 都从这里来）、纯文本、多篇合成一份。
/// 和编辑器一样按行理解：一行一段；批注（<!-- -->）不导出，素材文稿在多篇导出时排除（和 Ulysses 一样）。
public enum MarkdownExport {
    // MARK: - 多篇 / 纯文本

    /// 篇与篇之间的记号（一行批注，正文里不会出现）：导出 HTML / PDF / DOCX / ePub 时按样式分页、空几行或画分隔线。
    public static let sheetBreakMarker = "<!-- folio:sheet -->"

    /// 多篇按顺序合成一份：素材不算。纯文本 / Markdown 导出时篇与篇之间放分隔线；排版的格式放 sheetBreakMarker。
    public static func combine(_ sheets: [(text: String, material: Bool)], separator: String = "----") -> String {
        sheets.filter { !$0.material }
            .map { $0.text.trimmingCharacters(in: .newlines) }
            .joined(separator: "\n\n\(separator)\n\n")
    }

    static let imageLink = try! NSRegularExpression(pattern: #"(!\[[^\]]*\]\()([^)\s]+)(\))"#)

    /// 图片的相对路径换成绝对路径（多篇合成一份之前做，不然各篇的 assets/ 就分不清了）。网络图片不动。
    public static func absolutizeImages(_ markdown: String, base: URL) -> String {
        let ns = markdown as NSString
        var out = markdown
        for m in imageLink.matches(in: markdown, range: NSRange(location: 0, length: ns.length)).reversed() {
            let src = ns.substring(with: m.range(at: 2))
            if src.contains("://") || src.hasPrefix("data:") { continue }
            let path = src.removingPercentEncoding ?? src
            let abs = base.appendingPathComponent(path).absoluteString
            out = (out as NSString).replacingCharacters(in: m.range(at: 2), with: abs)
        }
        return out
    }

    /// 去掉标记的纯文本（复制为纯文本 / 导出 .txt）。
    public static func plainText(_ markdown: String) -> String {
        var lines = TextStatistics.plainLines(markdown)
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    // MARK: - HTML

    static let footnoteDef = try! NSRegularExpression(pattern: #"^\[\^([^\]\s]+)\]:\s*(.*)$"#)

    /// 公式换成什么 HTML（给 LaTeX 和是不是 $$…$$）：App 启动时设成「用 SwiftMath 排成图片」。没设或排不出来时原样留 LaTeX。
    nonisolated(unsafe) public static var mathHTML: ((_ latex: String, _ display: Bool) -> String?)?

    /// 生成 HTML 的开关（ePub 和网页 / PDF 不一样的地方）。
    public struct HTMLOptions {
        /// 写成 XHTML 也合法的样子（空元素自闭合），ePub 用
        public var xhtml = false
        /// 标题带锚点 id="h0"、"h1"……从这个数起（ePub 的目录要链过去）；nil 不带
        public var headingIDStart: Int?
        /// 脚注写成 ePub 的弹出脚注（<aside epub:type="footnote">），不然是文末的编号列表
        public var epubFootnotes = false
        /// 图片、公式换成别的写法（ePub 里换成包里的文件）；返回 nil 照常写
        public var override: ((ExportRun.Kind) -> String?)?

        public init() {}
    }

    /// 只有正文部分的 HTML。xhtml：写成 XHTML 也合法的样子（ePub 用：空元素自闭合）。
    public static func htmlBody(_ markdown: String, xhtml: Bool = false) -> String {
        var o = HTMLOptions()
        o.xhtml = xhtml
        return html(ExportDocument.parse(markdown), options: o)
    }

    /// 从导出用的中间结构生成 HTML。
    public static func html(_ doc: ExportDocument, options o: HTMLOptions = HTMLOptions()) -> String {
        var out: [String] = []
        let void = o.xhtml ? " />" : ">"
        var headingIndex = o.headingIDStart ?? 0
        for block in doc.blocks {
            switch block {
            case .heading(let level, let runs):
                let id = o.headingIDStart != nil ? #" id="h\#(headingIndex)""# : ""
                headingIndex += 1
                out.append("<h\(level)\(id)>\(inline(runs, o))</h\(level)>")
            case .paragraph(let runs):
                // 只有一张图的段落：居中、不缩进
                if runs.count == 1, case .image = runs[0].kind {
                    out.append(#"<p class="image">\#(inline(runs, o))</p>"#)
                } else {
                    out.append("<p>\(inline(runs, o))</p>")
                }
            case .quote(let paras):
                out.append("<blockquote>")
                out += paras.map { "<p>\(inline($0, o))</p>" }
                out.append("</blockquote>")
            case .list(let ordered, let start, let items):
                out.append(list(ordered: ordered, start: start, items: items, o))
            case .code(let lang, let text):
                let cls = lang.isEmpty ? "" : #" class="language-\#(escape(lang))""#
                out.append("<pre><code\(cls)>\(escape(text))</code></pre>")
            case .table(let header, let rows, let alignments):
                out.append(table(header: header, rows: rows, alignments: alignments, o))
            case .displayMath(let latex):
                out.append(#"<div class="math-display">\#(single(ExportRun(.math(latex: latex, display: true)), o))</div>"#)
            case .divider:
                out.append("<hr\(void)")
            case .sheetBreak:
                out.append(#"<div class="sheet-break"></div>"#)
            }
        }
        if !doc.footnotes.isEmpty {
            if o.epubFootnotes {
                for f in doc.footnotes where f.number != Int.max {
                    out.append(#"<aside epub:type="footnote" id="fn\#(f.number)"><p>\#(f.number). \#(inline(f.runs, o))</p></aside>"#)
                }
            } else {
                out.append(#"<section class="footnotes"><ol>"#)
                for f in doc.footnotes {
                    let id = f.number == Int.max ? "" : #" id="fn\#(f.number)""#
                    out.append("<li\(id)>\(inline(f.runs, o))</li>")
                }
                out.append("</ol></section>")
            }
        }
        return out.joined(separator: "\n")
    }

    /// 列表：缩进了的项套进上一项里成为子列表。
    static func list(ordered: Bool, start: Int, items: [ExportListItem], _ o: HTMLOptions) -> String {
        let tag = ordered ? "ol" : "ul"
        var lines = [ordered && start != 1 ? #"<ol start="\#(start)">"# : "<\(tag)>"]
        var levels = [items.first?.level ?? 0]
        for (k, item) in items.enumerated() {
            let content = "<li>" + inline(item.runs, o)
            if k > 0 {
                if item.level > levels[levels.count - 1] {
                    // 往里一层：子列表放在上一项里面（上一项先不关）
                    lines.append("<\(tag)>")
                    levels.append(item.level)
                } else {
                    lines[lines.count - 1] += "</li>"
                    while levels.count > 1, item.level < levels[levels.count - 1] {
                        levels.removeLast()
                        lines.append("</\(tag)></li>")
                    }
                }
            }
            lines.append(content)
        }
        lines[lines.count - 1] += "</li>"
        while levels.count > 1 {
            levels.removeLast()
            lines.append("</\(tag)></li>")
        }
        lines.append("</\(tag)>")
        return lines.joined(separator: "\n")
    }

    // MARK: - 行内

    /// 一串字的 HTML：同一个链接的几段合在一个 <a> 里，每段按样子套标签。
    static func inline(_ runs: [ExportRun], _ o: HTMLOptions = HTMLOptions()) -> String {
        var out = ""
        var k = 0
        while k < runs.count {
            let link = runs[k].link
            var j = k
            var body = ""
            while j < runs.count, runs[j].link == link {
                body += single(runs[j], o)
                j += 1
            }
            out += link.map { #"<a href="\#(escape($0))">\#(body)</a>"# } ?? body
            k = j
        }
        return out
    }

    static func single(_ run: ExportRun, _ o: HTMLOptions) -> String {
        if let custom = o.override?(run.kind) { return custom }
        var html: String
        switch run.kind {
        case .text(let s): html = escape(s)
        case .footnote(let n):
            if o.epubFootnotes { return ##"<sup><a epub:type="noteref" href="#fn\##(n)">\##(n)</a></sup>"## }
            return ##"<sup><a href="#fn\##(n)">\##(n)</a></sup>"##
        case .image(let src, let alt): return #"<img src="\#(escape(src))" alt="\#(escape(alt))"\#(o.xhtml ? " />" : ">")"#
        case .math(let latex, let display):
            // 公式：App 给了排公式的就换成图，不然原样留 LaTeX
            if var html = mathHTML?(latex, display) {
                if o.xhtml, html.hasSuffix(">"), !html.hasSuffix("/>") { html = String(html.dropLast()) + " />" }
                return html
            }
            let source = display ? "$$" + latex + "$$" : "$" + latex + "$"
            return #"<code class="math">\#(escape(source))</code>"#
        case .lineBreak: return o.xhtml ? "<br />" : "<br>"
        }
        let tags: [(ExportMarks, String)] = [(.code, "code"), (.highlight, "mark"), (.strike, "del"), (.italic, "em"), (.bold, "strong")]
        for (mark, tag) in tags where run.marks.contains(mark) {
            html = "<\(tag)>\(html)</\(tag)>"
        }
        return html
    }

    // MARK: - 表格

    static func table(header: [[ExportRun]]?, rows: [[[ExportRun]]], alignments: [TableAlignment], _ o: HTMLOptions) -> String {
        func style(_ c: Int) -> String {
            switch alignments.indices.contains(c) ? alignments[c] : .none {
            case .center: #" style="text-align:center""#
            case .right: #" style="text-align:right""#
            case .left, .none: ""
            }
        }
        var lines = ["<table>"]
        if let header {
            lines.append("<thead><tr>" + header.enumerated().map { "<th\(style($0.offset))>\(inline($0.element, o))</th>" }.joined() + "</tr></thead>")
        }
        lines.append("<tbody>")
        for r in rows {
            lines.append("<tr>" + r.enumerated().map { "<td\(style($0.offset))>\(inline($0.element, o))</td>" }.joined() + "</tr>")
        }
        lines.append("</tbody>")
        lines.append("</table>")
        return lines.joined(separator: "\n")
    }

    /// 转义；顺带去掉 XML 不允许的控制字符（ePub 是 XHTML，有一个就整章打不开）。
    static func escape(_ s: String) -> String {
        xml(s)
    }
}
