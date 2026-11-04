import Foundation

/// 一列怎么对齐（分隔行里的冒号：`:---` 左、`:---:` 中、`---:` 右）。
public enum TableAlignment: Equatable, Sendable {
    case none, left, center, right

    var separatorCell: String {
        switch self {
        case .none: " --- "
        case .left: " :--- "
        case .center: " :---: "
        case .right: " ---: "
        }
    }
}

/// 一张标准 Markdown 表格（GFM）：第一行表头、第二行分隔行，后面是内容行，每行两头都有竖线。
/// 正文里永远是这样的纯文字；编辑器把它画成格子，这里管解析和「加一行 / 挪一列」这类改法。范围都按 UTF-16、相对全文。
public struct MarkdownTable: Equatable, Sendable {
    public struct Cell: Equatable, Sendable {
        /// 两条竖线之间（不含竖线）。
        public var range: NSRange
        /// 去掉两边空格后的内容。空格子长度为 0，位置是光标该停的地方。
        public var content: NSRange
    }

    public struct Row: Equatable, Sendable {
        /// 这一行，不含换行。
        public var range: NSRange
        public var cells: [Cell]
    }

    /// 所有行，rows[1] 是分隔行。
    public var rows: [Row]
    public var alignments: [TableAlignment]

    public var range: NSRange {
        NSRange(location: rows[0].range.location, length: NSMaxRange(rows[rows.count - 1].range) - rows[0].range.location)
    }

    /// 列数按表头算（内容行多出来的格子不显示，少的补空）。
    public var columnCount: Int { rows[0].cells.count }

    // MARK: - 找表格

    /// 光标所在的表格。不在表格里（或在代码块里）返回 nil。
    /// checkCode：要不要看是不是在代码块里（排版器自己知道，传 false 省得每次从头数围栏）。
    public static func at(_ location: Int, in text: String, checkCode: Bool = true) -> MarkdownTable? {
        let ns = text as NSString
        guard location >= 0, location <= ns.length else { return nil }
        var first = lineRange(ns, at: location)
        guard isRow(ns, first) else { return nil }
        var last = first
        while first.location > 0 {
            let prev = lineRange(ns, at: first.location - 1)
            guard isRow(ns, prev) else { break }
            first = prev
        }
        while NSMaxRange(last) < ns.length {
            let next = lineRange(ns, at: NSMaxRange(last) + 1)
            guard next.location > last.location, isRow(ns, next) else { break }
            last = next
        }
        if checkCode, insideCodeBlock(ns, before: first.location) { return nil }
        var lines: [NSRange] = [first]
        while NSMaxRange(lines[lines.count - 1]) < NSMaxRange(last) {
            lines.append(lineRange(ns, at: NSMaxRange(lines[lines.count - 1]) + 1))
        }
        return make(ns, lines: lines)
    }

    /// 由连着的几行拼一张表：第二行得是分隔行。
    static func make(_ ns: NSString, lines: [NSRange]) -> MarkdownTable? {
        guard lines.count >= 2, MarkupParser.isTableSeparator(ns.substring(with: lines[1])) else { return nil }
        let rows = lines.map { Row(range: $0, cells: cells(ns, line: $0)) }
        guard !rows[0].cells.isEmpty else { return nil }
        let alignments = rows[1].cells.map { cell -> TableAlignment in
            let s = ns.substring(with: cell.content)
            switch (s.hasPrefix(":"), s.hasSuffix(":")) {
            case (true, true): return .center
            case (true, false): return .left
            case (false, true): return .right
            default: return .none
            }
        }
        return MarkdownTable(rows: rows, alignments: alignments)
    }

    /// 一行（不含换行）的范围。
    static func lineRange(_ ns: NSString, at location: Int) -> NSRange {
        var r = ns.lineRange(for: NSRange(location: min(location, ns.length), length: 0))
        if r.length > 0, ns.character(at: NSMaxRange(r) - 1) == 0x0A { r.length -= 1 }
        if r.length > 0, ns.character(at: NSMaxRange(r) - 1) == 0x0D { r.length -= 1 }
        return r
    }

    static func isRow(_ ns: NSString, _ line: NSRange) -> Bool {
        line.length >= 2 && rowRegex.firstMatch(in: ns as String, options: [], range: line) != nil
    }

    private static let rowRegex = try! NSRegularExpression(pattern: #"^\s*\|.*\|\s*$"#, options: [.anchorsMatchLines])
    private static let fenceRegex = try! NSRegularExpression(pattern: #"^ {0,3}```"#, options: [.anchorsMatchLines])

    static func insideCodeBlock(_ ns: NSString, before location: Int) -> Bool {
        fenceRegex.numberOfMatches(in: ns as String, options: [], range: NSRange(location: 0, length: location)) % 2 == 1
    }

    /// 按没转义的竖线切格子。
    static func cells(_ ns: NSString, line: NSRange) -> [Cell] {
        var pipes: [Int] = []
        var i = line.location
        while i < NSMaxRange(line) {
            let c = ns.character(at: i)
            if c == 0x5C { i += 2; continue }  // \| 不算
            if c == 0x7C { pipes.append(i) }
            i += 1
        }
        guard pipes.count >= 2 else { return [] }
        return zip(pipes, pipes.dropFirst()).map { a, b in
            let range = NSRange(location: a + 1, length: b - a - 1)
            return Cell(range: range, content: trimmed(ns, range))
        }
    }

    static func trimmed(_ ns: NSString, _ r: NSRange) -> NSRange {
        var s = r.location, e = NSMaxRange(r)
        while s < e, isSpace(ns.character(at: s)) { s += 1 }
        while e > s, isSpace(ns.character(at: e - 1)) { e -= 1 }
        if s == e {
            // 空格子：光标停在第一个空格后面（`| ▏ |`）
            return NSRange(location: r.location + min(1, r.length), length: 0)
        }
        return NSRange(location: s, length: e - s)
    }

    private static func isSpace(_ c: unichar) -> Bool { c == 0x20 || c == 0x09 || c == 0xA0 || c == 0x3000 }

    // MARK: - 光标在哪一格

    /// 光标在第几行、第几列。紧挨在竖线前算左边那格，第一条竖线前算第一格，最后一条竖线后算最后一格。
    public func position(of location: Int) -> (row: Int, column: Int)? {
        guard let r = rows.firstIndex(where: { location >= $0.range.location && location <= NSMaxRange($0.range) }) else { return nil }
        let cells = rows[r].cells
        guard !cells.isEmpty else { return (r, 0) }
        let c = cells.lastIndex { location >= $0.range.location } ?? 0
        return (r, min(c, columnCount - 1))
    }

    /// 某一格（行里没有这一格时取最后一格）。
    func cell(_ row: Int, _ column: Int) -> Cell? {
        let cells = rows[row].cells
        return cells.isEmpty ? nil : cells[min(column, cells.count - 1)]
    }
}

// MARK: - 改表格

/// 表格的改法：都算出一个 TextEdit 交给文字视图（能撤销）。只挪光标的，range 长度为 0、replacement 为空。
public enum TableEditor {
    public enum Command: Equatable, Sendable {
        case nextCell, previousCell
        case insertRowAbove, insertRowBelow, insertColumnLeft, insertColumnRight
        case deleteRow, deleteColumn
        case moveRowUp, moveRowDown, moveColumnLeft, moveColumnRight
        case align(TableAlignment)
        case sort(ascending: Bool)
    }

    public static func apply(_ command: Command, text: String, selection sel: NSRange) -> TextEdit? {
        guard let t = MarkdownTable.at(sel.location, in: text), let pos = t.position(of: sel.location) else { return nil }
        let ns = text as NSString
        // 光标在分隔行上当作在表头
        let row = pos.row == 1 ? 0 : pos.row
        let col = pos.column
        switch command {
        case .nextCell: return nextCell(t, ns, row: row, col: col, sel: sel)
        case .previousCell: return previousCell(t, row: row, col: col) ?? TextEdit(range: NSRange(location: sel.location, length: 0), replacement: "", selection: sel)
        case .insertRowAbove: return row < 2 ? nil : insertRow(t, ns, at: row)
        case .insertRowBelow: return insertRow(t, ns, at: max(row + 1, 2))
        case .insertColumnLeft: return insertColumn(t, ns, at: col, caretRow: pos.row)
        case .insertColumnRight: return insertColumn(t, ns, at: col + 1, caretRow: pos.row)
        case .deleteRow: return deleteRow(t, ns, row: row, col: col)
        case .deleteColumn: return deleteColumn(t, ns, col: col, caretRow: pos.row)
        case .moveRowUp: return row < 3 ? nil : swapRows(t, ns, row, row - 1, col: col)
        case .moveRowDown: return row < 2 || row + 1 >= t.rows.count ? nil : swapRows(t, ns, row, row + 1, col: col)
        case .moveColumnLeft: return col == 0 ? nil : swapColumns(t, ns, col, col - 1, caretRow: pos.row)
        case .moveColumnRight: return col + 1 >= t.columnCount ? nil : swapColumns(t, ns, col, col + 1, caretRow: pos.row)
        case .align(let a): return align(t, ns, col: col, a, caretRow: pos.row)
        case .sort(let ascending): return sort(t, ns, col: col, ascending: ascending)
        }
    }

    /// 回车：在下面加一行，光标进它的第一格。最后一行是空的再按回车：去掉它、离开表格。
    /// 选中了一格里的字（Tab 跳过来时就是选中的）也这样，不把字换成换行；选区跨了行才照常换掉。
    public static func smartReturn(text: String, selection sel: NSRange) -> TextEdit? {
        guard let t = MarkdownTable.at(sel.location, in: text), let pos = t.position(of: sel.location),
              sel.length == 0 || t.position(of: NSMaxRange(sel))?.row == pos.row else { return nil }
        let ns = text as NSString
        let row = pos.row == 1 ? 0 : pos.row
        if row >= 2, row == t.rows.count - 1, t.rows[row].cells.allSatisfy({ $0.content.length == 0 }) {
            let r = t.rows[row].range
            return TextEdit(range: r, replacement: "", selection: NSRange(location: r.location, length: 0))
        }
        return insertRow(t, ns, at: row + 1 < 2 ? 2 : row + 1)
    }

    /// 格子里换行：Markdown 表格的一格只能写在一行里，用 <br>。
    public static func lineBreak(text: String, selection sel: NSRange) -> TextEdit? {
        guard MarkdownTable.at(sel.location, in: text) != nil else { return nil }
        return TextEdit(range: sel, replacement: "<br>", selection: NSRange(location: sel.location + 4, length: 0))
    }

    /// 插一张空表（3 列，表头加两行），光标进表头第一格。光标在一段话里时插在这段后面，不把话劈开；
    /// 前后和别的段之间空一行（不然别的 Markdown 软件会把紧挨着的下一行也当成表格的一行）。
    public static func insertTable(text: String, selection: NSRange, columns: Int = 3, rows: Int = 2) -> TextEdit {
        let row = "|" + String(repeating: "  |", count: columns)
        let block = ([row, "|" + String(repeating: " --- |", count: columns)] + Array(repeating: row, count: rows)).joined(separator: "\n")
        let ns = text as NSString
        let line = MarkdownTable.lineRange(ns, at: selection.location)
        func blank(_ r: NSRange) -> Bool { ns.substring(with: r).trimmingCharacters(in: .whitespaces).isEmpty }
        let onEmptyLine = blank(line)
        var prefix = onEmptyLine ? "" : "\n\n"
        if onEmptyLine, line.location > 0, !blank(MarkdownTable.lineRange(ns, at: line.location - 1)) { prefix = "\n" }
        let suffix = NSMaxRange(line) < ns.length && !blank(MarkdownTable.lineRange(ns, at: NSMaxRange(line) + 1)) ? "\n" : ""
        let range = onEmptyLine ? line : NSRange(location: NSMaxRange(line), length: 0)
        let caret = range.location + (prefix as NSString).length + 2
        return TextEdit(range: range, replacement: prefix + block + suffix, selection: NSRange(location: caret, length: 0))
    }

    // MARK: 光标走

    static func move(to cell: MarkdownTable.Cell) -> TextEdit {
        // 跳到一格时选中里面的字，直接打字就是改它（和表格软件一样）
        TextEdit(range: NSRange(location: cell.content.location, length: 0), replacement: "", selection: cell.content)
    }

    static func nextCell(_ t: MarkdownTable, _ ns: NSString, row: Int, col: Int, sel: NSRange) -> TextEdit? {
        if col + 1 < t.columnCount, let c = t.cell(row, col + 1), t.rows[row].cells.count > col + 1 { return move(to: c) }
        let next = row == 0 ? 2 : row + 1
        if next < t.rows.count, let c = t.cell(next, 0) { return move(to: c) }
        // 最后一格再往后：加一行
        return insertRow(t, ns, at: t.rows.count)
    }

    static func previousCell(_ t: MarkdownTable, row: Int, col: Int) -> TextEdit? {
        if col > 0, let c = t.cell(row, col - 1) { return move(to: c) }
        guard row > 0 else { return nil }
        let prev = row == 2 ? 0 : row - 1
        guard let c = t.cell(prev, t.columnCount - 1) else { return nil }
        return move(to: c)
    }

    // MARK: 整张表重写

    /// 每行的格子（原样，含两边空格）。少的补空格子，多的照留。
    static func grid(_ t: MarkdownTable, _ ns: NSString) -> [[String]] {
        t.rows.enumerated().map { i, row in
            var cells = row.cells.map { ns.substring(with: $0.range) }
            while cells.count < t.columnCount { cells.append(i == 1 ? " --- " : "  ") }
            return cells
        }
    }

    /// 行首的缩进（照原样留着）。
    static func indent(_ t: MarkdownTable, _ ns: NSString, _ row: Int) -> String {
        let r = t.rows[row].range
        let first = t.rows[row].cells.first?.range.location ?? r.location + 1
        return ns.substring(with: NSRange(location: r.location, length: max(0, first - 1 - r.location)))
    }

    static func line(_ cells: [String], indent: String) -> String {
        indent + "|" + cells.joined(separator: "|") + "|"
    }

    /// 把整张表换成这些行，光标放在第 caret.row 行第 caret.col 格的内容末尾（selectContent 时选中内容）。
    static func rewrite(_ t: MarkdownTable, _ ns: NSString, lines: [String], caret: (row: Int, col: Int), selectContent: Bool = false) -> TextEdit {
        let replacement = lines.joined(separator: "\n")
        let start = t.range.location
        var selection = NSRange(location: start, length: 0)
        let rns = replacement as NSString
        if let new = MarkdownTable.make(rns, lines: lineRanges(rns)), caret.row < new.rows.count, let c = new.cell(caret.row, caret.col) {
            selection = selectContent
                ? NSRange(location: start + c.content.location, length: c.content.length)
                : NSRange(location: start + NSMaxRange(c.content), length: 0)
        }
        return TextEdit(range: t.range, replacement: replacement, selection: selection)
    }

    static func lineRanges(_ ns: NSString) -> [NSRange] {
        var out: [NSRange] = []
        var loc = 0
        while loc <= ns.length {
            let r = MarkdownTable.lineRange(ns, at: loc)
            out.append(r)
            if NSMaxRange(r) >= ns.length { break }
            loc = NSMaxRange(r) + 1
        }
        return out
    }

    static func lines(_ t: MarkdownTable, _ ns: NSString) -> [String] {
        t.rows.map { ns.substring(with: $0.range) }
    }

    // MARK: 行

    static func emptyRow(_ t: MarkdownTable, _ ns: NSString) -> String {
        line(Array(repeating: "  ", count: t.columnCount), indent: indent(t, ns, 0))
    }

    static func insertRow(_ t: MarkdownTable, _ ns: NSString, at index: Int) -> TextEdit {
        var all = lines(t, ns)
        all.insert(emptyRow(t, ns), at: min(index, all.count))
        return rewrite(t, ns, lines: all, caret: (min(index, all.count - 1), 0))
    }

    static func deleteRow(_ t: MarkdownTable, _ ns: NSString, row: Int, col: Int) -> TextEdit? {
        guard row >= 2 else { return nil }  // 表头不删
        var all = lines(t, ns)
        all.remove(at: row)
        let caretRow = row < all.count ? row : (all.count > 2 ? all.count - 1 : 0)
        return rewrite(t, ns, lines: all, caret: (caretRow, col))
    }

    static func swapRows(_ t: MarkdownTable, _ ns: NSString, _ a: Int, _ b: Int, col: Int) -> TextEdit {
        var all = lines(t, ns)
        all.swapAt(a, b)
        return rewrite(t, ns, lines: all, caret: (b, col))
    }

    static func sort(_ t: MarkdownTable, _ ns: NSString, col: Int, ascending: Bool) -> TextEdit? {
        guard t.rows.count > 3 else { return nil }
        let zh = Locale(identifier: "zh_Hans")
        let body = (2..<t.rows.count).map { i -> (String, String) in
            let key = t.rows[i].cells.count > col ? ns.substring(with: t.rows[i].cells[col].content) : ""
            return (key, ns.substring(with: t.rows[i].range))
        }
        // 空格子排最后
        let sorted = body.sorted { a, b in
            if a.0.isEmpty != b.0.isEmpty { return b.0.isEmpty }
            let r = a.0.compare(b.0, options: [.numeric, .caseInsensitive], locale: zh)
            return ascending ? r == .orderedAscending : r == .orderedDescending
        }
        let all = lines(t, ns).prefix(2) + sorted.map(\.1)
        return rewrite(t, ns, lines: Array(all), caret: (0, col))
    }

    // MARK: 列

    static func insertColumn(_ t: MarkdownTable, _ ns: NSString, at index: Int, caretRow: Int) -> TextEdit {
        let g = grid(t, ns)
        let out = g.enumerated().map { i, cells -> String in
            var c = cells
            c.insert(i == 1 ? " --- " : "  ", at: min(index, c.count))
            return line(c, indent: indent(t, ns, i))
        }
        return rewrite(t, ns, lines: out, caret: (caretRow == 1 ? 0 : caretRow, index))
    }

    static func deleteColumn(_ t: MarkdownTable, _ ns: NSString, col: Int, caretRow: Int) -> TextEdit? {
        guard t.columnCount > 1 else { return nil }
        let g = grid(t, ns)
        let out = g.enumerated().map { i, cells -> String in
            var c = cells
            if col < c.count { c.remove(at: col) }
            return line(c, indent: indent(t, ns, i))
        }
        return rewrite(t, ns, lines: out, caret: (caretRow == 1 ? 0 : caretRow, min(col, t.columnCount - 2)))
    }

    static func swapColumns(_ t: MarkdownTable, _ ns: NSString, _ a: Int, _ b: Int, caretRow: Int) -> TextEdit {
        let g = grid(t, ns)
        let out = g.enumerated().map { i, cells -> String in
            var c = cells
            if a < c.count, b < c.count { c.swapAt(a, b) }
            return line(c, indent: indent(t, ns, i))
        }
        return rewrite(t, ns, lines: out, caret: (caretRow == 1 ? 0 : caretRow, b))
    }

    static func align(_ t: MarkdownTable, _ ns: NSString, col: Int, _ alignment: TableAlignment, caretRow: Int) -> TextEdit {
        var g = grid(t, ns)
        g[1][col] = alignment.separatorCell
        let out = g.enumerated().map { i, cells in line(cells, indent: indent(t, ns, i)) }
        return rewrite(t, ns, lines: out, caret: (caretRow == 1 ? 0 : caretRow, col))
    }
}
