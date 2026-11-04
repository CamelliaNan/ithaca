import Foundation

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// 一个公式排出来的样子（App 用 SwiftMath 排好、缓存，按 key 取图来画）。
public final class FolioMathInfo: NSObject, @unchecked Sendable {
    public enum Placement: Sendable {
        /// 句子里的 $…$：原文缩到看不见，第一个字后面留出公式的宽度，画在那里。
        case inline
        /// 单独一行的 $$…$$：这一行原文看不见，行高等于公式高，居中画。
        case block
        /// 正在改的单独一行公式：原文照常，下面留空画预览。
        case below
    }

    public let key: String
    public let width: CGFloat
    public let ascent: CGFloat
    public let descent: CGFloat
    public let placement: Placement

    public init(key: String, width: CGFloat, ascent: CGFloat, descent: CGFloat, placement: Placement = .inline) {
        self.key = key
        self.width = width
        self.ascent = ascent
        self.descent = descent
        self.placement = placement
    }

    public var height: CGFloat { ascent + descent }

    func placed(_ p: Placement) -> FolioMathInfo {
        FolioMathInfo(key: key, width: width, ascent: ascent, descent: descent, placement: p)
    }

    override public func isEqual(_ object: Any?) -> Bool {
        guard let o = object as? FolioMathInfo else { return false }
        return key == o.key && placement == o.placement
    }

    override public var hash: Int { key.hashValue }
}

extension NSAttributedString.Key {
    /// 这一段字是画出来的公式（FolioMathInfo）。
    public static let folioMath = NSAttributedString.Key("folio.math")
}

extension MarkdownStyler {
    static let mathGap: CGFloat = 8

    /// 选区碰到这段范围没有（光标紧挨在两头也算在里面）。表格、公式都按这个决定显示成文字还是画出来。
    public static func selection(_ sel: NSRange, touches r: NSRange) -> Bool {
        sel.location <= NSMaxRange(r) && NSMaxRange(sel) >= r.location
    }

    /// 公式的 LaTeX（去掉两头的 $）。
    static func latex(of span: InlineSpan, in line: NSString) -> String {
        let open = span.markup[0], close = span.markup[1]
        return line.substring(with: NSRange(location: NSMaxRange(open), length: close.location - NSMaxRange(open)))
    }

    /// 这一行是不是只有一个 $$…$$（单独成一块，居中）。
    static func isBlockMath(_ span: InlineSpan, line: NSString) -> Bool {
        span.kind == .displayMath && line.substring(with: span.range) == line.trimmingCharacters(in: .whitespaces)
    }

    func styleMath(_ text: NSMutableAttributedString, paragraph para: NSRange, line: NSRange, markup: LineMarkup) {
        let spans = markup.inlines.filter { $0.kind == .math || $0.kind == .displayMath }
        guard !spans.isEmpty, let renderer = mathRenderer, markup.block != .code, markup.block != .codeFence else { return }
        let ns = (text.string as NSString).substring(with: line) as NSString
        let tiny = PlatformFont.systemFont(ofSize: 0.1)
        var tallest: CGFloat = 0
        for span in spans {
            let r = NSRange(location: line.location + span.range.location, length: span.range.length)
            let block = Self.isBlockMath(span, line: ns)
            guard let info = renderer(Self.latex(of: span, in: ns), block) else { continue }
            let editing = isEditing?(r) ?? false
            let style = (text.attribute(.paragraphStyle, at: para.location, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
                ?? NSMutableParagraphStyle()
            if block && editing {
                // 改着的时候：原文照常，下面画预览
                style.paragraphSpacing += info.height + Self.mathGap * 2
                text.addAttributes([.paragraphStyle: style.copy() as! NSParagraphStyle, .folioMath: info.placed(.below)], range: para)
            } else if block {
                // 整行换成公式：字看不见、行高等于公式高
                let height = info.height + Self.mathGap * 2
                style.minimumLineHeight = height
                style.maximumLineHeight = height
                style.lineHeightMultiple = 0
                style.lineBreakMode = .byClipping
                text.addAttributes([
                    .font: tiny, .foregroundColor: PlatformColor.clear,
                    .paragraphStyle: style.copy() as! NSParagraphStyle, .folioMath: info.placed(.block),
                ], range: para)
            } else if !editing {
                // 句子里的：字看不见，第一个字后面留出公式的宽
                text.addAttributes([.font: tiny, .foregroundColor: PlatformColor.clear, .folioMath: info.placed(.inline)], range: r)
                text.addAttribute(.kern, value: info.width, range: NSRange(location: r.location, length: 1))
                tallest = max(tallest, info.height)
            }
        }
        // 句子里有高的公式（分数之类）：这一段的行高至少放得下它
        if tallest > 0, let style = (text.attribute(.paragraphStyle, at: para.location, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle {
            let font = theme.bodyFont
            let natural = (font.ascender - font.descender + font.leading) * max(1, style.lineHeightMultiple)
            if tallest + 4 > natural {
                style.minimumLineHeight = tallest + 4
                text.addAttribute(.paragraphStyle, value: style.copy() as! NSParagraphStyle, range: para)
            }
        }
    }

    /// 光标挪了：它离开、进去的那几段里有公式、而且碰没碰到公式变了，就重排那几段。重排了返回 true。
    @discardableResult
    public func refreshMath(_ text: NSMutableAttributedString, from old: NSRange, to new: NSRange) -> Bool {
        guard mathRenderer != nil else { return false }
        let ns = text.string as NSString
        var paras: [NSRange] = []
        for sel in [old, new] {
            let p = ns.paragraphRange(for: NSRange(location: min(sel.location, ns.length), length: 0))
            if !paras.contains(p) { paras.append(p) }
        }
        var changed = false
        text.beginEditing()
        defer { text.endEditing() }
        for p in paras where p.length > 0 {
            let line = ns.substring(with: p)
            guard line.contains("$") else { continue }
            let spans = MarkupParser.parse(line: line.trimmingCharacters(in: .newlines)).inlines.filter { $0.kind == .math || $0.kind == .displayMath }
            let flips = spans.contains { span in
                let r = NSRange(location: p.location + span.range.location, length: span.range.length)
                return Self.selection(old, touches: r) != Self.selection(new, touches: r)
            }
            guard flips else { continue }
            restyle(text, editedRange: p, batched: false)
            changed = true
        }
        return changed
    }
}

/// 插公式：选中了字就把它包成 $…$；空行上插一块 $$…$$；句子里插 $…$。光标放在中间。
public enum MathEditor {
    public static func insert(text: String, selection sel: NSRange) -> TextEdit {
        let ns = text as NSString
        if sel.length > 0, !ns.substring(with: sel).contains("\n") {
            let inner = ns.substring(with: sel)
            return TextEdit(range: sel, replacement: "$" + inner + "$", selection: NSRange(location: sel.location + 1, length: sel.length))
        }
        let line = MarkdownTable.lineRange(ns, at: sel.location)
        let empty = ns.substring(with: line).trimmingCharacters(in: .whitespaces).isEmpty
        let delimiter = empty ? "$$" : "$"
        return TextEdit(range: sel, replacement: delimiter + delimiter, selection: NSRange(location: sel.location + (delimiter as NSString).length, length: 0))
    }
}
