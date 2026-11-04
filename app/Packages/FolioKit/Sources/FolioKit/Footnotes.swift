import Foundation

/// 脚注：正文里是标准 Markdown 的 `[^1]`，内容是这一篇末尾的 `[^1]: 内容` 一行。编辑器里点脚注弹框改内容，
/// 这里管找、加、改、删。几篇连着显示时只看光标所在的那一篇（segment），内容加在那一篇的末尾。范围都按 UTF-16。
public enum Footnotes {
    /// 一条脚注的内容那一行。
    public struct Note: Equatable, Sendable {
        public var label: String
        /// 整行（不含换行）。
        public var line: NSRange
        /// `[^1]: ` 后面的内容。
        public var text: NSRange
    }

    static let definition = try! NSRegularExpression(pattern: #"^\[\^([^\]\s]+)\]:[ \t]*(.*)$"#, options: [.anchorsMatchLines])
    static let reference = try! NSRegularExpression(pattern: #"\[\^([^\]\s]+)\]"#)

    /// 这一篇里所有脚注的内容行。
    public static func notes(in text: String, segment: NSRange) -> [Note] {
        let ns = text as NSString
        return definition.matches(in: text, range: segment).map {
            Note(label: ns.substring(with: $0.range(at: 1)), line: $0.range, text: $0.range(at: 2))
        }
    }

    /// 光标在哪个脚注引用上（在 `[^1]` 里面，或紧挨在它后面）。
    public static func reference(at location: Int, in text: String) -> (label: String, range: NSRange)? {
        let ns = text as NSString
        let line = ns.lineRange(for: NSRange(location: min(location, ns.length), length: 0))
        return references(in: text, segment: line).first { location > $0.range.location && location <= NSMaxRange($0.range) }
    }

    /// 这一篇里所有引用（按出现的先后）。内容行开头的 [^1]: 不算。
    static func references(in text: String, segment: NSRange) -> [(label: String, range: NSRange)] {
        let ns = text as NSString
        return reference.matches(in: text, range: segment).compactMap { m in
            let line = ns.lineRange(for: m.range)
            if m.range.location == line.location, NSMaxRange(m.range) < ns.length, ns.character(at: NSMaxRange(m.range)) == 0x3A { return nil }
            return (ns.substring(with: m.range(at: 1)), m.range)
        }
    }

    /// 下一个没用过的编号：这一篇里数字编号最大的加一。
    public static func nextLabel(in text: String, segment: NSRange) -> String {
        let used = references(in: text, segment: segment).map(\.label) + notes(in: text, segment: segment).map(\.label)
        return String((used.compactMap { Int($0) }.max() ?? 0) + 1)
    }

    /// 某条脚注的内容（没写内容返回空）。
    public static func noteText(_ label: String, in text: String, segment: NSRange) -> String {
        guard let note = notes(in: text, segment: segment).first(where: { $0.label == label }) else { return "" }
        return (text as NSString).substring(with: note.text)
    }

    /// 弹框里的字放进一行：换行换成空格（一条脚注就是一行）。
    static func oneLine(_ s: String) -> String {
        s.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// 新的内容行加在哪：这一篇最后一行有字的后面；那行已经是脚注内容就紧接着，不然先空一行。
    static func appendPoint(_ text: String, segment: NSRange) -> (location: Int, prefix: String) {
        let ns = text as NSString
        var end = NSMaxRange(segment)
        while end > segment.location {
            let c = ns.character(at: end - 1)
            guard c == 0x0A || c == 0x0D || c == 0x20 || c == 0x09 else { break }
            end -= 1
        }
        guard end > segment.location else { return (segment.location, "") }
        let last = ns.lineRange(for: NSRange(location: end - 1, length: 0))
        let isNote = definition.firstMatch(in: text, range: NSRange(location: last.location, length: end - last.location)) != nil
        return (end, isNote ? "\n" : "\n\n")
    }

    /// 在光标处加一条脚注（引用 + 末尾的内容行），一次改完（一步撤销）。光标停在引用后面。
    public static func insert(label: String, note: String, text: String, at location: Int, segment: NSRange) -> TextEdit {
        let (at, prefix) = appendPoint(text, segment: segment)
        let ref = "[^\(label)]"
        let line = prefix + "[^\(label)]: " + oneLine(note)
        var edit = merge([(NSRange(location: location, length: 0), ref), (NSRange(location: max(at, location), length: 0), line)], in: text)
        edit.selection = NSRange(location: location + (ref as NSString).length, length: 0)
        return edit
    }

    /// 改一条脚注的内容；还没有内容行就加在这一篇末尾。光标留在 caret。
    public static func setNote(label: String, note: String, text: String, segment: NSRange, caret: Int) -> TextEdit {
        let body = oneLine(note)
        if let n = notes(in: text, segment: segment).first(where: { $0.label == label }) {
            return TextEdit(range: n.text, replacement: body, selection: NSRange(location: caret, length: 0))
        }
        let (at, prefix) = appendPoint(text, segment: segment)
        return TextEdit(range: NSRange(location: at, length: 0), replacement: prefix + "[^\(label)]: " + body,
                        selection: NSRange(location: caret, length: 0))
    }

    /// 删掉这处引用；这一篇里没有别处再引用它时，内容行也一起删。
    public static func remove(label: String, reference: NSRange, text: String, segment: NSRange) -> TextEdit {
        var parts: [(NSRange, String)] = [(reference, "")]
        let others = references(in: text, segment: segment).filter { $0.label == label && $0.range != reference }
        let all = notes(in: text, segment: segment)
        if others.isEmpty, let n = all.first(where: { $0.label == label }) {
            let ns = text as NSString
            // 连着它前面的换行一起删，不留空行；删的是最后一条脚注时，把和正文隔开的那个空行也删了
            var start = n.line.location > 0 ? n.line.location - 1 : n.line.location
            if all.count == 1 {
                while start > segment.location, ns.character(at: start - 1) == 0x0A { start -= 1 }
            }
            let end = n.line.location > 0 ? NSMaxRange(n.line) : min(ns.length, NSMaxRange(n.line) + 1)
            parts.append((NSRange(location: start, length: end - start), ""))
        }
        var edit = merge(parts, in: text)
        edit.selection = NSRange(location: reference.location, length: 0)
        return edit
    }

    /// 几处不重叠的改动合成一个 TextEdit（从最前一处到最后一处，中间原样）。selection 由调用的人设。
    static func merge(_ parts: [(NSRange, String)], in text: String) -> TextEdit {
        let ns = text as NSString
        let sorted = parts.sorted { $0.0.location < $1.0.location }
        let start = sorted.first!.0.location
        let end = sorted.map { NSMaxRange($0.0) }.max()!
        var replacement = ""
        var cursor = start
        for (r, s) in sorted {
            if r.location > cursor { replacement += ns.substring(with: NSRange(location: cursor, length: r.location - cursor)) }
            replacement += s
            cursor = max(cursor, NSMaxRange(r))
        }
        if end > cursor { replacement += ns.substring(with: NSRange(location: cursor, length: end - cursor)) }
        return TextEdit(range: NSRange(location: start, length: end - start), replacement: replacement, selection: NSRange(location: start, length: 0))
    }

    /// 导出时的编号：按正文里第一次出现的先后编 1、2、3（[^note] 这种名字也一样），没被引用的排在最后。
    public static func numbering(_ markdown: String) -> [String: Int] {
        let whole = NSRange(location: 0, length: (markdown as NSString).length)
        var result: [String: Int] = [:]
        for r in references(in: markdown, segment: whole) where result[r.label] == nil { result[r.label] = result.count + 1 }
        for n in notes(in: markdown, segment: whole) where result[n.label] == nil { result[n.label] = result.count + 1 }
        return result
    }
}

extension CompositeText {
    /// 某个位置所在那一篇的范围（不含分隔行）。不是连着显示的就是全文。
    public static func segmentRange(at location: Int, in text: String) -> NSRange {
        let ns = text as NSString
        var start = 0
        var end = ns.length
        for s in separatorRanges(in: text) {
            if NSMaxRange(s) <= location { start = NSMaxRange(s) } else if s.location >= location { end = s.location; break }
        }
        return NSRange(location: start, length: max(0, end - start))
    }
}
