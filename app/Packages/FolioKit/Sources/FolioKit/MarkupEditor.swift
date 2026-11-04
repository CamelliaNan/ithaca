import Foundation

/// 一次文字修改：把 range 换成 replacement，然后选中 selection（都按 UTF-16）。
public struct TextEdit: Equatable, Sendable {
    public var range: NSRange
    public var replacement: String
    public var selection: NSRange

    public init(range: NSRange, replacement: String, selection: NSRange) {
        self.range = range
        self.replacement = replacement
        self.selection = selection
    }
}

/// 标记命令（快捷键 / 键盘工具条 / 菜单）。
public enum MarkupCommand: Equatable, Sendable {
    case strong, emphasis, code, strikethrough, highlight, link
    case heading(Int), blockquote, unorderedList, orderedList, codeBlock
    case removeMarkup
    /// 直引号换成弯引号（选中了只换选中的，没选就整篇）
    case curlyQuotes
    /// 补上光标前开了没合上的标记（Mac 上 Esc）
    case closeMarkup
}

/// 标记命令和 Smart Lists：纯文字变换，Mac 和手机的编辑器都用它，算出一个 TextEdit 交给文字视图去改（这样能撤销）。
public enum MarkupEditor {
    public static func apply(_ command: MarkupCommand, text: String, selection sel: NSRange) -> TextEdit? {
        switch command {
        case .strong: return toggleInline(text, sel, "**", "**")
        case .emphasis: return toggleInline(text, sel, "*", "*")
        case .code: return toggleInline(text, sel, "`", "`")
        case .strikethrough: return toggleInline(text, sel, "~~", "~~")
        case .highlight: return toggleInline(text, sel, "==", "==")
        case .link: return link(text, sel)
        case .heading(let n): return setBlock(text, sel) { _ in String(repeating: "#", count: max(1, min(n, 6))) + " " } matches: { $0 == .heading(level: n) }
        case .blockquote: return setBlock(text, sel) { _ in "> " } matches: { $0 == .blockquote }
        case .unorderedList: return setBlock(text, sel) { _ in "- " } matches: { $0 == .unorderedList }
        case .orderedList: return setBlock(text, sel) { "\($0 + 1). " } matches: { $0 == .orderedList }
        case .codeBlock: return codeBlock(text, sel)
        case .removeMarkup: return removeMarkup(text, sel)
        case .curlyQuotes:
            return Typography.curlyQuotes(text, in: sel.length > 0 ? sel : NSRange(location: 0, length: (text as NSString).length), keeping: sel)
        case .closeMarkup: return Typography.closeMarkup(text, sel)
        }
    }

    // MARK: - 行内

    static func toggleInline(_ text: String, _ sel: NSRange, _ open: String, _ close: String) -> TextEdit {
        let ns = text as NSString
        let o = (open as NSString).length, c = (close as NSString).length
        // 标记就在选区两边：去掉
        if sel.location >= o, NSMaxRange(sel) + c <= ns.length,
           ns.substring(with: NSRange(location: sel.location - o, length: o)) == open,
           ns.substring(with: NSRange(location: NSMaxRange(sel), length: c)) == close {
            let inner = ns.substring(with: sel)
            return TextEdit(range: NSRange(location: sel.location - o, length: sel.length + o + c), replacement: inner,
                            selection: NSRange(location: sel.location - o, length: sel.length))
        }
        // 选区连标记一起选中了：去掉
        let selected = ns.substring(with: sel)
        if sel.length >= o + c, selected.hasPrefix(open), selected.hasSuffix(close) {
            let inner = (selected as NSString).substring(with: NSRange(location: o, length: sel.length - o - c))
            return TextEdit(range: sel, replacement: inner, selection: NSRange(location: sel.location, length: (inner as NSString).length))
        }
        return TextEdit(range: sel, replacement: open + selected + close, selection: NSRange(location: sel.location + o, length: sel.length))
    }

    static func link(_ text: String, _ sel: NSRange) -> TextEdit {
        let selected = (text as NSString).substring(with: sel)
        let replacement = "[\(selected)]()"
        let cursor = sel.length == 0 ? sel.location + 1 : sel.location + (replacement as NSString).length - 1
        return TextEdit(range: sel, replacement: replacement, selection: NSRange(location: cursor, length: 0))
    }

    // MARK: - 块

    /// 选区覆盖到的整行。返回范围（不含最后一行的换行）和各行。
    static func lines(_ text: String, _ sel: NSRange) -> (range: NSRange, lines: [String]) {
        let ns = text as NSString
        var range = ns.lineRange(for: sel)
        if range.length > 0, ns.character(at: NSMaxRange(range) - 1) == 0x0A,
           NSMaxRange(range) > NSMaxRange(sel) || sel.length > 0 && NSMaxRange(sel) == NSMaxRange(range) {
            range.length -= 1
        }
        return (range, ns.substring(with: range).components(separatedBy: "\n"))
    }

    /// 给每一行换块标记；所有行已经是这种块就去掉标记（再按一次取消）。
    static func setBlock(_ text: String, _ sel: NSRange, marker: (Int) -> String, matches: (BlockKind) -> Bool) -> TextEdit {
        let (range, lines) = lines(text, sel)
        let parsed = lines.map { MarkupParser.parse(line: $0) }
        let nonEmpty = zip(lines, parsed).filter { !$0.0.trimmingCharacters(in: .whitespaces).isEmpty }
        let allMatch = !nonEmpty.isEmpty && nonEmpty.allSatisfy { matches($0.1.block) }
        var index = 0
        let out = zip(lines, parsed).map { line, m -> String in
            let body = m.marker.map { (line as NSString).substring(from: NSMaxRange($0)) } ?? line
            if line.trimmingCharacters(in: .whitespaces).isEmpty { return line }
            defer { index += 1 }
            return allMatch ? body : marker(index) + body
        }
        let replacement = out.joined(separator: "\n")
        let cursorOnly = sel.length == 0
        let delta = (replacement as NSString).length - range.length
        let selection = cursorOnly
            ? NSRange(location: max(range.location, min(sel.location + delta, range.location + (replacement as NSString).length)), length: 0)
            : NSRange(location: range.location, length: (replacement as NSString).length)
        return TextEdit(range: range, replacement: replacement, selection: selection)
    }

    static func codeBlock(_ text: String, _ sel: NSRange) -> TextEdit {
        let (range, lines) = lines(text, sel)
        let replacement: String
        if lines.count >= 2, lines.first!.hasPrefix("```"), lines.last!.hasPrefix("```") {
            replacement = lines.dropFirst().dropLast().joined(separator: "\n")
        } else {
            replacement = (["```"] + lines + ["```"]).joined(separator: "\n")
        }
        return TextEdit(range: range, replacement: replacement, selection: NSRange(location: range.location, length: (replacement as NSString).length))
    }

    static func removeMarkup(_ text: String, _ sel: NSRange) -> TextEdit {
        let (range, lines) = lines(text, sel)
        let out = lines.map { line -> String in
            let m = MarkupParser.parse(line: line)
            if m.block == .codeFence { return line }
            var remove = m.marker.map { [$0] } ?? []
            // 批注、脚注引用、公式不动（去掉 [^ ] 会剩个光秃秃的编号，去掉 $ 公式就成了乱码）
            for span in m.inlines where ![.comment, .footnoteRef, .math, .displayMath].contains(span.kind) { remove += span.markup }
            let s = NSMutableString(string: line)
            for r in remove.sorted(by: { $0.location > $1.location }) where NSMaxRange(r) <= s.length { s.deleteCharacters(in: r) }
            return s as String
        }
        let replacement = out.joined(separator: "\n")
        return TextEdit(range: range, replacement: replacement, selection: NSRange(location: range.location, length: (replacement as NSString).length))
    }

    // MARK: - Smart Lists

    static let orderedMarker = try! NSRegularExpression(pattern: #"^(\s*)(\d+)([.)])(\s+)$"#)

    /// 列表 / 引用里按回车：续一项（有序列表编号加一）；空的一项回车就结束列表。别的情况返回 nil，照常换行。
    public static func smartReturn(text: String, selection sel: NSRange) -> TextEdit? {
        guard sel.length == 0 else { return nil }
        let ns = text as NSString
        var lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        if lineRange.length > 0, ns.character(at: NSMaxRange(lineRange) - 1) == 0x0A { lineRange.length -= 1 }
        let line = ns.substring(with: lineRange)
        let m = MarkupParser.parse(line: line)
        guard [.unorderedList, .orderedList, .blockquote].contains(m.block), let marker = m.marker,
              sel.location >= lineRange.location + NSMaxRange(marker) else { return nil }
        let markerText = (line as NSString).substring(with: marker)
        let content = (line as NSString).substring(from: NSMaxRange(marker))
        if content.trimmingCharacters(in: .whitespaces).isEmpty {
            return TextEdit(range: lineRange, replacement: "", selection: NSRange(location: lineRange.location, length: 0))
        }
        var next = markerText
        if m.block == .orderedList,
           let g = orderedMarker.firstMatch(in: markerText, range: NSRange(location: 0, length: (markerText as NSString).length)) {
            let mt = markerText as NSString
            let n = (Int(mt.substring(with: g.range(at: 2))) ?? 0) + 1
            next = mt.substring(with: g.range(at: 1)) + "\(n)" + mt.substring(with: g.range(at: 3)) + mt.substring(with: g.range(at: 4))
        }
        let insert = "\n" + next
        return TextEdit(range: sel, replacement: insert, selection: NSRange(location: sel.location + (insert as NSString).length, length: 0))
    }

    /// 列表里 ⇥ 缩进两格、⇧⇥ 退回两格。不是列表返回 nil（照常输入 Tab）。
    public static func indent(text: String, selection sel: NSRange, outdent: Bool) -> TextEdit? {
        let (range, lines) = lines(text, sel)
        let parsed = lines.map { MarkupParser.parse(line: $0) }
        guard parsed.contains(where: { $0.block == .unorderedList || $0.block == .orderedList }) else { return nil }
        var firstDelta = 0
        var changed = false
        let out = zip(lines, parsed).enumerated().map { i, pair -> String in
            let (line, m) = pair
            guard m.block == .unorderedList || m.block == .orderedList else { return line }
            if outdent {
                let spaces = line.prefix(2).prefix { $0 == " " }.count
                if spaces == 0 { return line }
                changed = true
                if i == 0 { firstDelta = -spaces }
                return String(line.dropFirst(spaces))
            }
            changed = true
            if i == 0 { firstDelta = 2 }
            return "  " + line
        }
        guard changed else { return nil }
        let replacement = out.joined(separator: "\n")
        let selection = sel.length == 0
            ? NSRange(location: max(range.location, sel.location + firstDelta), length: 0)
            : NSRange(location: range.location, length: (replacement as NSString).length)
        return TextEdit(range: range, replacement: replacement, selection: selection)
    }
}
