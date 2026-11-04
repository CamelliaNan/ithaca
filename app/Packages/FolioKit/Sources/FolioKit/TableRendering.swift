import Foundation

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

extension NSAttributedString.Key {
    /// 画成格子的表格行（TableRowLayout）。有它的段落，字缩到看不见、行高等于格子高，格子由 TableRowFragment 画。
    public static let folioTableRow = NSAttributedString.Key("folio.tableRow")
}

/// 表格里一行画成什么样：各列位置、每格排好样子的字、行高。排版器算好放在这一行的属性里，版式片段照着画。
public final class TableRowLayout: NSObject, @unchecked Sendable {
    public enum Kind: Sendable { case header, separator, body }

    public let kind: Kind
    public let isFirst: Bool
    /// 各列左边（相对表格左边）和宽。
    public let lefts: [CGFloat]
    public let widths: [CGFloat]
    /// 每格的字（标记藏起来、加粗之类变成样子）。分隔行是空的。
    public let cells: [NSAttributedString]
    /// 格子的高（不含上下留的空）。
    public let rowHeight: CGFloat
    /// 表格上面 / 下面留的空（第一行 / 最后一行才有），算在这一行的行高里。
    public let topInset: CGFloat
    public let bottomInset: CGFloat
    /// 表格左边离文字区左边多远（= 正文左边挂标题井号的槽）。
    public let left: CGFloat
    /// 点进每一格时光标放哪（相对这一行开头）。
    public let caretTargets: [Int]
    let borderColor: PlatformColor
    let headerFill: PlatformColor

    init(kind: Kind, isFirst: Bool, lefts: [CGFloat], widths: [CGFloat], cells: [NSAttributedString], rowHeight: CGFloat,
         topInset: CGFloat, bottomInset: CGFloat, left: CGFloat, caretTargets: [Int], borderColor: PlatformColor, headerFill: PlatformColor) {
        self.kind = kind
        self.isFirst = isFirst
        self.lefts = lefts
        self.widths = widths
        self.cells = cells
        self.rowHeight = rowHeight
        self.topInset = topInset
        self.bottomInset = bottomInset
        self.left = left
        self.caretTargets = caretTargets
        self.borderColor = borderColor
        self.headerFill = headerFill
    }

    public var totalWidth: CGFloat { (lefts.last ?? 0) + (widths.last ?? 0) }
    public var lineHeight: CGFloat { topInset + rowHeight + bottomInset }

    /// 点在第几列（点在两边外面算最近的那列）。x 相对表格左边。
    public func column(at x: CGFloat) -> Int {
        lefts.lastIndex { x >= $0 } ?? 0
    }
}

// MARK: - 排版器：表格画成格子 / 变回文字

extension MarkdownStyler {
    static let cellPadding = CGSize(width: 8, height: 5)
    static let tableMargin: CGFloat = 8
    /// 分隔行在格子里只占一条线的高度。
    static let separatorHeight: CGFloat = 1

    /// 改动附近的表格：光标不在里面的画成格子，在里面的（或已经不成表格的）变回文字。
    func styleTables(_ text: NSMutableAttributedString, near r: NSRange) {
        let ns = text.string as NSString
        guard ns.length > 0 else { return }
        var p = min(r.location, ns.length)
        let end = min(NSMaxRange(r), ns.length)
        var handledUntil = -1
        repeat {
            let line = MarkdownTable.lineRange(ns, at: p)
            if line.location > handledUntil, isTableLine(text, ns, line) {
                handledUntil = styleTable(text, containing: line)
            }
            p = NSMaxRange(ns.paragraphRange(for: line))
        } while p < end
    }

    /// 光标挪了：它离开的、进去的表格要不要换样子。换了返回 true。
    @discardableResult
    public func refreshTables(_ text: NSMutableAttributedString, at locations: [Int]) -> Bool {
        let ns = text.string as NSString
        var changed = false
        var done: [NSRange] = []
        text.beginEditing()
        defer { text.endEditing() }
        for loc in locations {
            let line = MarkdownTable.lineRange(ns, at: max(0, min(loc, ns.length)))
            guard !done.contains(where: { NSLocationInRange(line.location, $0) }), isTableLine(text, ns, line) else { continue }
            let table = MarkdownTable.at(line.location, in: text.string, checkCode: false)
            let wantDisplay = table.map { !(isEditing?($0.range) ?? false) } ?? false
            let isDisplayed = text.attribute(.folioTableRow, at: line.location, effectiveRange: nil) != nil
            if let table { done.append(table.range) }
            guard wantDisplay != isDisplayed else { continue }
            _ = styleTable(text, containing: line)
            changed = true
        }
        return changed
    }

    private func isTableLine(_ text: NSAttributedString, _ ns: NSString, _ line: NSRange) -> Bool {
        line.length > 0 && MarkdownTable.isRow(ns, line)
            && text.attribute(.folioBlock, at: line.location, effectiveRange: nil) as? String == BlockKey.of(.table, closing: false)
    }

    /// 这一行所在的那串表格行：成表格且光标不在里面就画成格子，不然每行照普通文字排。返回这串的末尾。
    private func styleTable(_ text: NSMutableAttributedString, containing line: NSRange) -> Int {
        let ns = text.string as NSString
        var first = line, last = line
        while first.location > 0 {
            let prev = MarkdownTable.lineRange(ns, at: first.location - 1)
            guard isTableLine(text, ns, prev) else { break }
            first = prev
        }
        while NSMaxRange(last) < ns.length {
            let next = MarkdownTable.lineRange(ns, at: NSMaxRange(last) + 1)
            guard next.location > last.location, isTableLine(text, ns, next) else { break }
            last = next
        }
        var lines = [first]
        while NSMaxRange(lines[lines.count - 1]) < NSMaxRange(last) {
            lines.append(MarkdownTable.lineRange(ns, at: NSMaxRange(lines[lines.count - 1]) + 1))
        }
        if let table = MarkdownTable.make(ns, lines: lines), !(isEditing?(table.range) ?? false) {
            display(table, in: text)
        } else {
            for l in lines where text.attribute(.folioTableRow, at: l.location, effectiveRange: nil) != nil {
                let para = ns.paragraphRange(for: l)
                style(text, paragraph: para, lineLength: l.length, markup: MarkupParser.parse(line: ns.substring(with: l)), key: BlockKey.of(.table, closing: false))
            }
        }
        return NSMaxRange(last)
    }

    // MARK: 画成格子

    private func display(_ table: MarkdownTable, in text: NSMutableAttributedString) {
        let ns = text.string as NSString
        let n = table.columnCount
        let cells: [[NSAttributedString]] = table.rows.enumerated().map { i, row in
            guard i != 1 else { return [] }
            return (0..<n).map { c in
                let raw = c < row.cells.count ? ns.substring(with: row.cells[c].content) : ""
                return renderCell(raw, header: i == 0, alignment: c < table.alignments.count ? table.alignments[c] : .none)
            }
        }
        let available = max(120, tableWidth?() ?? theme.columnWidth - 8)
        let widths = columnWidths(cells, columns: n, available: available)
        var lefts: [CGFloat] = []
        var x: CGFloat = 0
        for w in widths { lefts.append(x); x += w }

        let pad = Self.cellPadding
        let minLine = ceil(theme.bodyFont.ascender - theme.bodyFont.descender + theme.bodyFont.leading) * 1.2
        let tiny = PlatformFont.systemFont(ofSize: 0.1)
        let border = theme.borderColor
        let fill = theme.textColor.withAlphaComponent(0.045)

        for (i, row) in table.rows.enumerated() {
            let height: CGFloat
            if i == 1 {
                height = Self.separatorHeight
            } else {
                let tallest = zip(cells[i], widths).map { cell, w in
                    ceil(cell.boundingRect(with: CGSize(width: max(1, w - pad.width * 2), height: .greatestFiniteMagnitude),
                                           options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height)
                }.max() ?? 0
                height = max(tallest, minLine) + pad.height * 2
            }
            let isLast = i == table.rows.count - 1
            let para = ns.paragraphRange(for: NSRange(location: row.range.location, length: 0))
            let targets = (0..<n).map { c -> Int in
                let end = c < row.cells.count ? NSMaxRange(row.cells[c].content) : NSMaxRange(row.range) - 1
                return max(0, end - para.location)
            }
            let layout = TableRowLayout(
                kind: i == 0 ? .header : (i == 1 ? .separator : .body), isFirst: i == 0,
                lefts: lefts, widths: widths, cells: i == 1 ? [] : cells[i], rowHeight: height,
                topInset: i == 0 ? Self.tableMargin : 0, bottomInset: isLast ? Self.tableMargin + theme.paragraphSpacing : 0,
                left: theme.gutter, caretTargets: targets, borderColor: border, headerFill: fill)
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = layout.lineHeight
            style.maximumLineHeight = layout.lineHeight
            style.lineBreakMode = .byClipping
            style.firstLineHeadIndent = theme.gutter
            style.headIndent = theme.gutter
            text.setAttributes([
                .font: tiny,
                .foregroundColor: PlatformColor.clear,
                .paragraphStyle: style.copy() as! NSParagraphStyle,
                .folioBlock: BlockKey.of(.table, closing: false),
                .folioTableRow: layout,
            ], range: para)
        }
    }

    /// 各列多宽：放得下就按内容宽；放不下时窄的列照内容宽，剩下的宽列平分余下的地方（和网页表格差不多）。
    func columnWidths(_ cells: [[NSAttributedString]], columns n: Int, available: CGFloat) -> [CGFloat] {
        guard n > 0 else { return [] }
        let pad = Self.cellPadding.width * 2
        let minWidth = min(theme.fontSize * 3 + pad, available / CGFloat(n))
        var natural = Array(repeating: minWidth, count: n)
        for row in cells {
            for (c, cell) in row.enumerated() where c < n {
                let w = ceil(cell.boundingRect(with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                                               options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).width) + pad
                natural[c] = max(natural[c], w)
            }
        }
        if natural.reduce(0, +) <= available { return natural }
        var widths = natural
        var open = Set(0..<n)
        var remaining = available
        while !open.isEmpty {
            let share = remaining / CGFloat(open.count)
            let fits = open.filter { natural[$0] <= share }
            if fits.isEmpty { break }
            for c in fits {
                remaining -= natural[c]
                open.remove(c)
            }
        }
        let share = floor(remaining / CGFloat(max(1, open.count)))
        for c in open { widths[c] = max(minWidth, share) }
        return widths
    }

    private static let lineBreakTag = try! NSRegularExpression(pattern: #"<br\s*/?>"#, options: [.caseInsensitive])

    /// 一格的字排成显示的样子：加粗、斜体、代码、删除线、高亮、链接照正文的画法，标记符号藏起来；<br> 换行。
    func renderCell(_ raw: String, header: Bool, alignment: TableAlignment) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.lineHeightMultiple = 1.2
        switch alignment {
        case .center: para.alignment = .center
        case .right: para.alignment = .right
        default: para.alignment = .natural
        }
        let font = header ? theme.bodyFont.bold : theme.bodyFont
        let s = NSMutableAttributedString(string: raw, attributes: [.font: font, .foregroundColor: theme.textColor, .paragraphStyle: para])
        var hidden = IndexSet()
        for span in MarkupParser.inlines(in: raw) {
            let r = span.range
            switch span.kind {
            case .strong:
                s.enumerateAttribute(.font, in: r) { value, sub, _ in
                    if let f = value as? PlatformFont { s.addAttribute(.font, value: f.bold, range: sub) }
                }
            case .emphasis: s.addAttribute(.obliqueness, value: 0.18, range: r)
            case .code: s.addAttribute(.font, value: theme.codeFont, range: r)
            case .strikethrough: s.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: r)
            case .highlight: s.addAttribute(.backgroundColor, value: theme.highlightColor, range: r)
            case .link, .image, .footnoteRef: s.addAttribute(.foregroundColor, value: theme.accentColor, range: r)
            case .math, .displayMath: s.addAttributes([.font: theme.codeFont, .foregroundColor: theme.accentColor], range: r)
            case .comment, .escape: break
            }
            guard span.kind != .footnoteRef else { continue }
            for m in span.markup { hidden.insert(integersIn: m.location..<NSMaxRange(m)) }
        }
        var edits: [(NSRange, String)] = hidden.rangeView.map { (NSRange(location: $0.lowerBound, length: $0.count), "") }
        for m in Self.lineBreakTag.matches(in: raw, range: NSRange(location: 0, length: s.length))
        where !hidden.intersects(integersIn: m.range.location..<NSMaxRange(m.range)) {
            edits.append((m.range, "\n"))
        }
        for (r, replacement) in edits.sorted(by: { $0.0.location > $1.0.location }) {
            s.replaceCharacters(in: r, with: replacement)
        }
        return s
    }
}

// MARK: - 版式片段：把一行表格画成格子

/// 画成格子的一行：不画原来的字（已经缩到看不见），画格子的框线、表头底色、每格的字。
public final class TableRowFragment: NSTextLayoutFragment {
    public let layout: TableRowLayout

    init(textElement: NSTextElement, range: NSTextRange?, layout: TableRowLayout) {
        self.layout = layout
        super.init(textElement: textElement, range: range)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 这段要画成格子的话，给它换成这种片段；不是就 nil。
    public static func make(for textElement: NSTextElement) -> NSTextLayoutFragment? {
        guard let para = textElement as? NSTextParagraph, para.attributedString.length > 0,
              let layout = para.attributedString.attribute(.folioTableRow, at: 0, effectiveRange: nil) as? TableRowLayout else { return nil }
        return TableRowFragment(textElement: textElement, range: textElement.elementRange, layout: layout)
    }

    /// 格子在片段里的位置。片段的框从首行缩进处开始，所以按文字区左边 + 槽宽算，再换成片段里的坐标（和图片一样）。
    var box: CGRect {
        let line = textLineFragments.first?.typographicBounds ?? .zero
        let padding = textLayoutManager?.textContainer?.lineFragmentPadding ?? 0
        let x = padding + layout.left - layoutFragmentFrame.minX
        return CGRect(x: x, y: line.minY + layout.topInset, width: layout.totalWidth, height: layout.rowHeight)
    }

    override public var renderingSurfaceBounds: CGRect {
        super.renderingSurfaceBounds.union(box.insetBy(dx: -2, dy: -2))
    }

    /// 点在这一行的哪里（片段坐标）→ 光标放在那一格内容的末尾（相对这一行开头）。
    public func caretOffset(at point: CGPoint) -> Int? {
        let x = point.x - box.minX
        let c = layout.column(at: x)
        return layout.caretTargets.indices.contains(c) ? layout.caretTargets[c] : nil
    }

    override public func draw(at point: CGPoint, in context: CGContext) {
        let r = box.offsetBy(dx: point.x, dy: point.y)
        context.saveGState()
        defer { context.restoreGState() }
        if layout.kind == .header {
            context.setFillColor(layout.headerFill.cgColor)
            context.fill(r)
        }
        // 1 像素的线，落在像素中间才不会糊
        let line: CGFloat = 1
        context.setStrokeColor(layout.borderColor.cgColor)
        context.setLineWidth(line)
        var segments: [CGPoint] = []
        if layout.isFirst { segments += [CGPoint(x: r.minX, y: r.minY + line / 2), CGPoint(x: r.maxX, y: r.minY + line / 2)] }
        if layout.kind != .separator { segments += [CGPoint(x: r.minX, y: r.maxY - line / 2), CGPoint(x: r.maxX, y: r.maxY - line / 2)] }
        for x in layout.lefts.dropFirst().map({ r.minX + $0 }) + [r.minX + line / 2, r.maxX - line / 2] {
            segments += [CGPoint(x: x, y: r.minY), CGPoint(x: x, y: r.maxY)]
        }
        context.strokeLineSegments(between: segments)

        guard !layout.cells.isEmpty else { return }
        let pad = MarkdownStyler.cellPadding
        #if canImport(AppKit)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        defer { NSGraphicsContext.restoreGraphicsState() }
        #else
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        #endif
        for (c, cell) in layout.cells.enumerated() where c < layout.widths.count {
            let rect = CGRect(x: r.minX + layout.lefts[c] + pad.width, y: r.minY + pad.height,
                              width: max(1, layout.widths[c] - pad.width * 2), height: r.height - pad.height * 2)
            cell.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        }
    }
}
