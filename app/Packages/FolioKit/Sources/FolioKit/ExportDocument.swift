import Foundation

/// 导出时一段字的样子：加粗、斜体……可以叠在一起。
public struct ExportMarks: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let bold = ExportMarks(rawValue: 1)
    public static let italic = ExportMarks(rawValue: 2)
    public static let code = ExportMarks(rawValue: 4)
    public static let strike = ExportMarks(rawValue: 8)
    public static let highlight = ExportMarks(rawValue: 16)
}

/// 一段同样样子的字，或一个脚注引用、一张图、一个公式、格子里的换行。
public struct ExportRun: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case text(String)
        /// 脚注引用，按正文里出现的先后编号（和 Ulysses 一样自动编号）
        case footnote(Int)
        case image(src: String, alt: String)
        case math(latex: String, display: Bool)
        /// 表格格子里的 <br>
        case lineBreak
    }

    public var kind: Kind
    public var marks: ExportMarks
    /// 外部链接的网址（文稿之间的链接导出时只留文字）
    public var link: String?

    public init(_ kind: Kind, marks: ExportMarks = [], link: String? = nil) {
        self.kind = kind
        self.marks = marks
        self.link = link
    }

    public static func text(_ s: String, _ marks: ExportMarks = [], link: String? = nil) -> ExportRun {
        ExportRun(.text(s), marks: marks, link: link)
    }
}

public struct ExportListItem: Equatable, Sendable {
    /// 第几层（0 是最外层）
    public var level: Int
    public var runs: [ExportRun]
}

/// 导出用的一块。
public enum ExportBlock: Equatable, Sendable {
    case heading(level: Int, runs: [ExportRun])
    case paragraph([ExportRun])
    /// 连着的几行引用，一行一段
    case quote([[ExportRun]])
    /// 连着的几项列表；有序列表从 start 开始数
    case list(ordered: Bool, start: Int, items: [ExportListItem])
    case code(language: String, text: String)
    case table(header: [[ExportRun]]?, rows: [[[ExportRun]]], alignments: [TableAlignment])
    case displayMath(String)
    /// 正文里的分隔线（场景切换之类）
    case divider
    /// 篇与篇之间（多篇一起导出时）
    case sheetBreak
}

/// 导出用的中间结构：Markdown 按行解析成一串块，块里是带样式的一段段字。DOCX、ePub 从它生成。
/// 规矩和 HTML 导出一样：一行一段；批注不导出；文稿之间的链接只留文字；脚注按出现先后编号、内容放在最后。
public struct ExportDocument: Equatable, Sendable {
    public var blocks: [ExportBlock]
    /// 脚注内容，按编号排好
    public var footnotes: [(number: Int, runs: [ExportRun])]

    public static func == (a: ExportDocument, b: ExportDocument) -> Bool {
        a.blocks == b.blocks && a.footnotes.map(\.number) == b.footnotes.map(\.number) && a.footnotes.map(\.runs) == b.footnotes.map(\.runs)
    }

    /// 标题（目录、ePub 的章节、PDF 书签用）：第几级、去掉标记的字。
    public var headings: [(level: Int, text: String)] {
        blocks.compactMap {
            if case .heading(let level, let runs) = $0 { return (level, Self.plain(runs)) }
            return nil
        }
    }

    /// 一串字去掉样式后的文字。
    public static func plain(_ runs: [ExportRun]) -> String {
        runs.map { r -> String in
            switch r.kind {
            case .text(let s): s
            case .footnote, .image: ""
            case .math(let latex, _): latex
            case .lineBreak: " "
            }
        }.joined()
    }

    public static func parse(_ markdown: String) -> ExportDocument {
        let numbers = Footnotes.numbering(markdown)
        var blocks: [ExportBlock] = []
        var notes: [(label: String, text: String)] = []
        var quote: [[ExportRun]] = []
        var list: (ordered: Bool, start: Int, items: [ExportListItem])?
        var code: (lang: String, lines: [String])?
        var table: [String] = []

        func flush() {
            if !quote.isEmpty { blocks.append(.quote(quote)); quote = [] }
            if let l = list { blocks.append(.list(ordered: l.ordered, start: l.start, items: l.items)); list = nil }
            if !table.isEmpty { blocks.append(Self.table(table, notes: numbers)); table = [] }
        }

        var lines = markdown.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        // 脚注内容先摘出来
        lines = lines.filter { line in
            let ns = line as NSString
            if let m = MarkdownExport.footnoteDef.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                notes.append((ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 2))))
                return false
            }
            return true
        }

        var inCodeBlock = false
        for line in lines {
            if line == MarkdownExport.sheetBreakMarker {
                flush()
                blocks.append(.sheetBreak)
                continue
            }
            let m = MarkupParser.parse(line: line, inCodeBlock: inCodeBlock)
            if m.block == .codeFence {
                if inCodeBlock, let c = code {
                    blocks.append(.code(language: c.lang, text: c.lines.joined(separator: "\n")))
                    code = nil
                } else {
                    flush()
                    code = (line.trimmingCharacters(in: .whitespaces).dropFirst(3).trimmingCharacters(in: .whitespaces), [])
                }
                inCodeBlock.toggle()
                continue
            }
            if m.block == .code { code?.lines.append(line); continue }
            if m.block == .table {
                if table.isEmpty { flush() }
                table.append(line)
                continue
            }
            if !table.isEmpty { blocks.append(Self.table(table, notes: numbers)); table = [] }
            if line.trimmingCharacters(in: .whitespaces).isEmpty { flush(); continue }

            switch m.block {
            case .comment:
                continue
            case .divider:
                flush()
                blocks.append(.divider)
            case .heading(let level):
                flush()
                blocks.append(.heading(level: level, runs: runs(line, m, notes: numbers)))
            case .blockquote:
                if let l = list { blocks.append(.list(ordered: l.ordered, start: l.start, items: l.items)); list = nil }
                quote.append(runs(line, m, notes: numbers))
            case .unorderedList, .orderedList:
                if !quote.isEmpty { blocks.append(.quote(quote)); quote = [] }
                let ordered = m.block == .orderedList
                let item = ExportListItem(level: indentLevel(line), runs: runs(line, m, notes: numbers))
                if var l = list, l.ordered == ordered {
                    l.items.append(item)
                    list = l
                } else {
                    if let l = list { blocks.append(.list(ordered: l.ordered, start: l.start, items: l.items)) }
                    list = (ordered, ordered ? startNumber(line) : 1, [item])
                }
            default:
                flush()
                // 单独一行的 $$…$$：一块居中的公式
                if m.inlines.count == 1, MarkdownStyler.isBlockMath(m.inlines[0], line: line as NSString) {
                    blocks.append(.displayMath(MarkdownStyler.latex(of: m.inlines[0], in: line as NSString)))
                    continue
                }
                let r = runs(line, m, notes: numbers)
                if !r.isEmpty, !Self.plain(r).trimmingCharacters(in: .whitespaces).isEmpty || r.contains(where: { if case .text = $0.kind { return false }; return true }) {
                    blocks.append(.paragraph(r))
                }
            }
        }
        if let c = code { blocks.append(.code(language: c.lang, text: c.lines.joined(separator: "\n"))) }
        flush()
        let footnotes = notes
            .map { (number: numbers[$0.label] ?? Int.max, runs: runs($0.text, MarkupParser.parse(line: $0.text), notes: numbers)) }
            .sorted { $0.number < $1.number }
        return ExportDocument(blocks: blocks, footnotes: footnotes)
    }

    // MARK: - 行内

    /// 一行的字切成一段段同样样子的：去掉块标记和标记符号。
    static func runs(_ line: String, _ m: LineMarkup, notes: [String: Int]) -> [ExportRun] {
        let ns = line as NSString
        let n = ns.length
        var removed = IndexSet()
        var marks = [ExportMarks](repeating: [], count: n)
        var links = [String?](repeating: nil, count: n)
        var specials: [Int: (end: Int, run: ExportRun?)] = [:]
        if let marker = m.marker { removed.insert(integersIn: marker.location..<NSMaxRange(marker)) }

        func content(_ span: InlineSpan) -> Range<Int>? {
            guard span.markup.count == 2 else { return nil }
            let a = NSMaxRange(span.markup[0]), b = span.markup[1].location
            return a <= b ? a..<b : nil
        }
        func hide(_ span: InlineSpan) {
            for r in span.markup { removed.insert(integersIn: r.location..<NSMaxRange(r)) }
        }
        func mark(_ span: InlineSpan, _ mark: ExportMarks) {
            guard let r = content(span) else { return }
            hide(span)
            for i in r { marks[i].insert(mark) }
        }

        for span in m.inlines {
            switch span.kind {
            case .strong: mark(span, .bold)
            case .emphasis: mark(span, .italic)
            case .code: mark(span, .code)
            case .strikethrough: mark(span, .strike)
            case .highlight: mark(span, .highlight)
            case .link:
                hide(span)
                let url = SheetLinks.destination(inTail: ns.substring(with: span.markup[1]))
                if case .external = SheetLinks.target(of: url), let r = content(span) {
                    for i in r { links[i] = url }
                }
            case .image:
                let tail = span.markup[1]
                let alt = ns.substring(with: NSRange(location: NSMaxRange(span.markup[0]), length: tail.location - NSMaxRange(span.markup[0])))
                let src = SheetLinks.destination(inTail: ns.substring(with: tail))
                specials[span.range.location] = (NSMaxRange(span.range), ExportRun(.image(src: src, alt: alt)))
            case .footnoteRef:
                let label = ns.substring(with: NSRange(location: span.range.location + 2, length: span.range.length - 3))
                let run = notes[label].map { ExportRun(.footnote($0)) } ?? .text("[^\(label)]")
                specials[span.range.location] = (NSMaxRange(span.range), run)
            case .comment:
                specials[span.range.location] = (NSMaxRange(span.range), nil)
            case .math, .displayMath:
                let latex = MarkdownStyler.latex(of: span, in: ns)
                specials[span.range.location] = (NSMaxRange(span.range), ExportRun(.math(latex: latex, display: span.kind == .displayMath)))
            case .escape:
                removed.insert(span.markup[0].location)
            }
        }

        var out: [ExportRun] = []
        var buffer = ""
        var current: (ExportMarks, String?) = ([], nil)
        func emit() {
            guard !buffer.isEmpty else { return }
            out.append(.text(buffer, current.0, link: current.1))
            buffer = ""
        }
        var i = 0
        while i < n {
            if let s = specials[i] {
                emit()
                if var run = s.run {
                    run.marks = marks[i]
                    out.append(run)
                }
                i = s.end
                continue
            }
            // 按整个字符走（表情、扩展区汉字在 UTF-16 里占两格）
            let ch = ns.rangeOfComposedCharacterSequence(at: i)
            if !removed.contains(i) {
                let style = (marks[i], links[i])
                if style != current { emit(); current = style }
                buffer += ns.substring(with: ch)
            }
            i = NSMaxRange(ch)
        }
        emit()
        return out
    }

    // MARK: - 表格

    static let lineBreakTag = try! NSRegularExpression(pattern: #"<br\s*/?>"#, options: [.caseInsensitive])

    static func table(_ rows: [String], notes: [String: Int]) -> ExportBlock {
        let text = rows.joined(separator: "\n")
        let ns = text as NSString
        guard let t = MarkdownTable.at(0, in: text, checkCode: false) else {
            return .paragraph([.text(text)])
        }
        func cell(_ r: NSRange) -> [ExportRun] {
            let raw = ns.substring(with: r)
            var out: [ExportRun] = []
            for run in runs(raw, MarkupParser.parse(line: raw), notes: notes) {
                guard case .text(let s) = run.kind else { out.append(run); continue }
                // 格子里的 <br> 是换行
                let parts = lineBreakTag.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "\u{0}")
                    .components(separatedBy: "\u{0}")
                for (k, p) in parts.enumerated() {
                    if k > 0 { out.append(ExportRun(.lineBreak, marks: run.marks)) }
                    if !p.isEmpty { out.append(.text(p, run.marks, link: run.link)) }
                }
            }
            return out
        }
        let columns = t.columnCount
        func row(_ r: MarkdownTable.Row) -> [[ExportRun]] {
            (0..<columns).map { c in r.cells.indices.contains(c) ? cell(r.cells[c].content) : [] }
        }
        let header = row(t.rows[0])
        let body = t.rows.dropFirst(2).map(row)
        var alignments = t.alignments
        if alignments.count < columns { alignments += Array(repeating: .none, count: columns - alignments.count) }
        return .table(header: header, rows: Array(body), alignments: Array(alignments.prefix(columns)))
    }

    // MARK: - 列表

    /// 列表项缩进了几层：一个 Tab 或两个空格算一层。
    static func indentLevel(_ line: String) -> Int {
        var width = 0
        for ch in line {
            if ch == "\t" { width += 2 } else if ch == " " { width += 1 } else { break }
        }
        return min(8, width / 2)
    }

    static func startNumber(_ line: String) -> Int {
        Int(line.trimmingCharacters(in: .whitespaces).prefix { $0.isNumber }) ?? 1
    }
}
