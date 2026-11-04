import Foundation

/// 一行（= 一段）是什么块。Folio 和 Ulysses 一样按行编辑：一行就是一段。
public enum BlockKind: Equatable, Sendable {
    case paragraph
    case heading(level: Int)
    case blockquote
    case unorderedList
    case orderedList
    case divider
    case codeFence
    case code
    case comment
    case table
    /// 脚注的内容：`[^1]: 这里写注释`（一般放在文末）。
    case footnote
}

public enum InlineKind: Equatable, Sendable {
    case strong, emphasis, code, strikethrough, highlight, link, image, footnoteRef, comment
    /// 公式：`$…$` 行内、`$$…$$` 显示式（单独一行时居中成一块）。
    case math, displayMath
    /// 反斜杠转义（`\[`）：反斜杠淡化，后面那个字照字面显示。
    case escape
}

/// 行内的一段标记。range 含标记符号；markup 是要淡化显示的符号本身。都按 UTF-16（NSString）计。
public struct InlineSpan: Equatable, Sendable {
    public var kind: InlineKind
    public var range: NSRange
    public var markup: [NSRange]

    public init(kind: InlineKind, range: NSRange, markup: [NSRange]) {
        self.kind = kind
        self.range = range
        self.markup = markup
    }
}

public struct LineMarkup: Equatable, Sendable {
    public var block: BlockKind
    /// 行首的块标记（`## `、`> `、`- `、`1. `），相对行首。
    public var marker: NSRange?
    public var inlines: [InlineSpan]

    public init(block: BlockKind, marker: NSRange? = nil, inlines: [InlineSpan] = []) {
        self.block = block
        self.marker = marker
        self.inlines = inlines
    }
}

public enum MarkupParser {
    /// 解析一行（不含换行符）。inCodeBlock：这一行是否在 ``` 代码块里面。
    public static func parse(line: String, inCodeBlock: Bool = false) -> LineMarkup {
        let ns = line as NSString
        if let fence = Regex.fence.firstMatch(in: line, range: ns.fullRange) {
            return LineMarkup(block: .codeFence, marker: fence.range)
        }
        if inCodeBlock { return LineMarkup(block: .code) }
        if Regex.commentLine.firstMatch(in: line, range: ns.fullRange) != nil {
            return LineMarkup(block: .comment)
        }

        var block = BlockKind.paragraph
        var marker: NSRange?
        if let m = Regex.heading.firstMatch(in: line, range: ns.fullRange) {
            block = .heading(level: m.range(at: 1).length)
            marker = m.range
        } else if Regex.divider.firstMatch(in: line, range: ns.fullRange) != nil {
            return LineMarkup(block: .divider, marker: ns.fullRange)
        } else if let m = Regex.blockquote.firstMatch(in: line, range: ns.fullRange) {
            block = .blockquote
            marker = m.range
        } else if let m = Regex.unordered.firstMatch(in: line, range: ns.fullRange) {
            block = .unorderedList
            marker = m.range
        } else if let m = Regex.ordered.firstMatch(in: line, range: ns.fullRange) {
            block = .orderedList
            marker = m.range
        } else if Regex.tableRow.firstMatch(in: line, range: ns.fullRange) != nil {
            block = .table
        } else if let m = Regex.footnoteDefinition.firstMatch(in: line, range: ns.fullRange) {
            // 开头的 [^1]: 是块标记，不再当成行内的脚注引用
            let spans = inlines(in: line).filter { NSIntersectionRange($0.range, m.range).length == 0 }
            return LineMarkup(block: .footnote, marker: m.range, inlines: spans)
        }
        return LineMarkup(block: block, marker: marker, inlines: inlines(in: line))
    }

    /// 解析整篇，按行返回（空行也是一行）。
    public static func parse(document: String) -> [LineMarkup] {
        var inCode = false
        return document.components(separatedBy: "\n").map { raw in
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            let m = parse(line: line, inCodeBlock: inCode)
            if m.block == .codeFence { inCode.toggle() }
            return m
        }
    }

    /// 表格的分隔行（| :--- | --- |）。
    public static func isTableSeparator(_ line: String) -> Bool {
        Regex.tableSeparator.firstMatch(in: line, range: (line as NSString).fullRange) != nil
    }

    // MARK: - 行内

    static func inlines(in line: String) -> [InlineSpan] {
        let ns = line as NSString
        let full = ns.fullRange
        var spans: [InlineSpan] = []
        var protected: [NSRange] = []  // 这些范围里不再认加粗 / 斜体

        func free(_ r: NSRange) -> Bool { !protected.contains { NSIntersectionRange($0, r).length > 0 } }

        for m in Regex.code.matches(in: line, range: full) {
            let tick = m.range(at: 1).length
            spans.append(InlineSpan(kind: .code, range: m.range, markup: [
                NSRange(location: m.range.location, length: tick),
                NSRange(location: NSMaxRange(m.range) - tick, length: tick),
            ]))
            protected.append(m.range)
        }
        // 公式先于转义认（LaTeX 里满是 \, \{ 这种，不是 Markdown 的转义）；公式里的 _ * 不是斜体；价格那种 $5 和 $10 不算（$ 后紧跟数字的不收尾、开头紧跟空格的不开头）
        for (kind, regex, width) in [(InlineKind.displayMath, Regex.displayMath, 2), (InlineKind.math, Regex.inlineMath, 1)] {
            for m in regex.matches(in: line, range: full) where free(m.range) {
                spans.append(InlineSpan(kind: kind, range: m.range, markup: [
                    NSRange(location: m.range.location, length: width),
                    NSRange(location: NSMaxRange(m.range) - width, length: width),
                ]))
                protected.append(m.range)
            }
        }
        for m in Regex.escape.matches(in: line, range: full) where free(m.range) {
            spans.append(InlineSpan(kind: .escape, range: m.range, markup: [NSRange(location: m.range.location, length: 1)]))
            protected.append(m.range)
        }
        for m in Regex.inlineComment.matches(in: line, range: full) where free(m.range) {
            spans.append(InlineSpan(kind: .comment, range: m.range, markup: [m.range]))
            protected.append(m.range)
        }
        for m in Regex.footnote.matches(in: line, range: full) where free(m.range) {
            // [^ 和 ] 是标记，中间的编号显示成上标
            spans.append(InlineSpan(kind: .footnoteRef, range: m.range, markup: [
                NSRange(location: m.range.location, length: 2),
                NSRange(location: NSMaxRange(m.range) - 1, length: 1),
            ]))
            protected.append(m.range)
        }
        for m in Regex.linkOrImage.matches(in: line, range: full) where free(m.range) {
            let isImage = m.range(at: 1).length > 0
            let open = NSRange(location: m.range.location, length: isImage ? 2 : 1)
            let tail = NSRange(location: m.range(at: 3).location, length: NSMaxRange(m.range) - m.range(at: 3).location)
            spans.append(InlineSpan(kind: isImage ? .image : .link, range: m.range, markup: [open, tail]))
            protected.append(isImage ? m.range : tail)
        }
        for (kind, regex, width) in Regex.emphasisFamily {
            for m in regex.matches(in: line, range: full) {
                let open = NSRange(location: m.range.location, length: width)
                let close = NSRange(location: NSMaxRange(m.range) - width, length: width)
                guard free(open), free(close) else { continue }
                spans.append(InlineSpan(kind: kind, range: m.range, markup: [open, close]))
            }
        }
        return spans.sorted { $0.range.location < $1.range.location }
    }
}

// MARK: - 正则（ICU，按 UTF-16 计范围，和 NSString / TextKit 一致）

private enum Regex {
    static let fence = make(#"^ {0,3}```.*$"#)
    static let commentLine = make(#"^\s*<!--.*-->\s*$"#)
    static let heading = make(#"^ {0,3}(#{1,6})(?!#) *"#)
    static let divider = make(#"^ {0,3}(-{3,}|\*{3,}|_{3,}) *$"#)
    static let blockquote = make(#"^ {0,3}(?:> ?)+"#)
    static let unordered = make(#"^\s*[-*+] +"#)
    static let ordered = make(#"^\s*\d{1,9}[.)] +"#)
    static let tableRow = make(#"^\s*\|.*\|\s*$"#)
    static let tableSeparator = make(#"^\s*\|?(\s*:?-{3,}:?\s*\|)+\s*(:?-{3,}:?\s*)?$"#)

    static let code = make(#"(`+)(?!`)(.+?)(?<!`)\1(?!`)"#)
    static let inlineComment = make(#"<!--.*?-->"#)
    static let escape = make(#"\\[!-/:-@\[-`{-~]"#)
    static let footnote = make(#"\[\^[^\]\s]+\]"#)
    static let displayMath = make(#"(?<![\$\\])\$\$(?=\S)(.+?)(?<=[^\s\\])\$\$"#)
    static let inlineMath = make(#"(?<![\$\\])\$(?=[^\s$])(.+?)(?<=[^\s\\$])\$(?![\$\d])"#)
    static let footnoteDefinition = make(#"^\[\^[^\]\s]+\]:[ \t]*"#)
    /// 1: 图片的 !；2: 文字；3: 从 ] 开始的尾巴。目标可以用尖括号包起来（CommonMark：里面能有空格）
    static let linkOrImage = make(#"(!?)\[([^\]]*)(\]\((?:<[^>\n]*>|[^)\s]*)(?: "[^"]*")?\))"#)

    static let emphasisFamily: [(InlineKind, NSRegularExpression, Int)] = [
        (.strong, make(#"\*\*(?=\S)(.+?)(?<=\S)\*\*"#), 2),
        (.strong, make(#"(?<![_A-Za-z0-9])__(?=\S)(.+?)(?<=\S)__(?![_A-Za-z0-9])"#), 2),
        (.emphasis, make(#"(?<!\*)\*(?=[^*\s])(.+?)(?<=[^*\s])\*(?!\*)"#), 1),
        (.emphasis, make(#"(?<![_A-Za-z0-9])_(?=[^_\s])(.+?)(?<=[^_\s])_(?![_A-Za-z0-9])"#), 1),
        (.strikethrough, make(#"~~(?=\S)(.+?)(?<=\S)~~"#), 2),
        (.highlight, make(#"==(?=\S)(.+?)(?<=\S)=="#), 2),
    ]

    private static func make(_ pattern: String) -> NSRegularExpression {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern)
    }
}

extension NSString {
    var fullRange: NSRange { NSRange(location: 0, length: length) }
}

extension NSRegularExpression {
    func firstMatch(in string: String, range: NSRange) -> NSTextCheckingResult? {
        firstMatch(in: string, options: [], range: range)
    }

    func matches(in string: String, range: NSRange) -> [NSTextCheckingResult] {
        matches(in: string, options: [], range: range)
    }
}
