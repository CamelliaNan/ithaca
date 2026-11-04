import Foundation

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// 别处复制来的带格式的字（网页、Word、Pages、邮件）转成 Markdown：「粘贴为 › 从富文本转换」用。
/// 认：标题（比正文大一截的加粗段落）、加粗、斜体、删除线、链接、行内代码（等宽字体）、列表（有序 / 无序、几层）。
/// 一段一行（和 Folio 一样）；其余样子（颜色、字体、大小）不要。
public enum RichTextConverter {
    public static func markdown(from attr: NSAttributedString) -> String {
        let ns = attr.string as NSString
        guard ns.length > 0 else { return "" }
        let body = bodySize(attr)
        var lines: [String] = []
        var ordinals: [Int: Int] = [:]   // 有序列表每层数到几了
        var location = 0
        while location < ns.length {
            var end = 0, contentsEnd = 0
            ns.getParagraphStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            let range = NSRange(location: location, length: contentsEnd - location)
            location = end
            lines.append(line(attr, range, body: body, ordinals: &ordinals))
        }
        // 去掉开头结尾的空行，连着的空行留一行
        var out: [String] = []
        for l in lines {
            if l.isEmpty, out.last?.isEmpty ?? true { continue }
            out.append(l)
        }
        while out.last?.isEmpty == true { out.removeLast() }
        return out.joined(separator: "\n")
    }

    /// 正文字号：字数最多的那个字号。
    static func bodySize(_ attr: NSAttributedString) -> CGFloat {
        var counts: [CGFloat: Int] = [:]
        attr.enumerateAttribute(.font, in: NSRange(location: 0, length: attr.length)) { value, r, _ in
            if let f = value as? PlatformFont { counts[f.pointSize.rounded(), default: 0] += r.length }
        }
        return counts.max { $0.value < $1.value }?.key ?? 12
    }

    /// 列表符号（网页 / 富文本转过来时编号和圆点是写在字里的）。
    static let listMarker = try! NSRegularExpression(pattern: #"^\t?(?:[•◦▪▫●○■□‣⁃\-–]|\d{1,3}[.)]?|[a-zA-Z][.)]?|[ivxlcIVXLC]{1,6}[.)]?)\t"#)

    static func line(_ attr: NSAttributedString, _ range: NSRange, body: CGFloat, ordinals: inout [Int: Int]) -> String {
        guard range.length > 0 else { ordinals = [:]; return "" }
        let style = attr.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
        var range = range
        var prefix = ""
        #if canImport(AppKit)
        let lists = style?.textLists ?? []
        #else
        let lists = style?.textLists ?? []
        #endif
        if let list = lists.last {
            let level = lists.count - 1
            let text = attr.string as NSString
            if let m = listMarker.firstMatch(in: text.substring(with: range), range: NSRange(location: 0, length: range.length)) {
                range = NSRange(location: range.location + m.range.length, length: range.length - m.range.length)
            }
            let indent = String(repeating: "\t", count: level)
            if isOrdered(list) {
                let n = (ordinals[level] ?? 0) + 1
                ordinals[level] = n
                ordinals = ordinals.filter { $0.key <= level }
                prefix = "\(indent)\(n). "
            } else {
                ordinals = ordinals.filter { $0.key < level }
                prefix = "\(indent)- "
            }
        } else {
            ordinals = [:]
        }
        // 标题：整段加粗、比正文大一截
        if prefix.isEmpty, let level = headingLevel(attr, range, body: body) {
            let text = (attr.string as NSString).substring(with: range).trimmingCharacters(in: .whitespaces)
            return String(repeating: "#", count: level) + " " + text
        }
        return prefix + inline(attr, range)
    }

    static func isOrdered(_ list: NSTextList) -> Bool {
        let f = list.markerFormat.rawValue
        return f.contains("decimal") || f.contains("alpha") || f.contains("roman") || f.contains("{decimal}")
    }

    static func headingLevel(_ attr: NSAttributedString, _ range: NSRange, body: CGFloat) -> Int? {
        var size: CGFloat = 0
        var allBold = true
        var hasText = false
        attr.enumerateAttribute(.font, in: range) { value, r, _ in
            let text = (attr.string as NSString).substring(with: r)
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            hasText = true
            guard let f = value as? PlatformFont else { allBold = false; return }
            size = max(size, f.pointSize)
            if !f.isBold { allBold = false }
        }
        guard hasText, allBold, range.length <= 120 else { return nil }
        let ratio = size / max(1, body)
        if ratio >= 1.7 { return 1 }
        if ratio >= 1.35 { return 2 }
        if ratio >= 1.12 { return 3 }
        return nil
    }

    private struct Style: Equatable {
        var bold = false, italic = false, strike = false, code = false
        var link: String?
    }

    /// 一段里的字：同样子的连成一段，套上标记（标记贴着字，前后的空格挪到外面）。
    static func inline(_ attr: NSAttributedString, _ range: NSRange) -> String {
        var pieces: [(String, Style)] = []
        attr.enumerateAttributes(in: range) { attrs, r, _ in
            var s = Style()
            if let f = attrs[.font] as? PlatformFont {
                s.bold = f.isBold
                s.italic = isItalic(f)
                s.code = f.isMonospaced
            }
            if let strike = attrs[.strikethroughStyle] as? Int, strike != 0 { s.strike = true }
            if let url = attrs[.link] as? URL { s.link = url.absoluteString } else if let url = attrs[.link] as? String { s.link = url }
            var text = (attr.string as NSString).substring(with: r)
            text = text.replacingOccurrences(of: "\u{FFFC}", with: "")   // 附件（图片）不要
            text = text.replacingOccurrences(of: "\u{2028}", with: " ")
            guard !text.isEmpty else { return }
            if let last = pieces.last, last.1 == s {
                pieces[pieces.count - 1].0 += text
            } else {
                pieces.append((text, s))
            }
        }
        var out = ""
        var k = 0
        while k < pieces.count {
            // 同一个链接的几段合在一起
            let link = pieces[k].1.link
            var j = k
            var inner = ""
            while j < pieces.count, pieces[j].1.link == link {
                inner += wrap(pieces[j].0, pieces[j].1)
                j += 1
            }
            if let link, !inner.trimmingCharacters(in: .whitespaces).isEmpty {
                let lead = String(inner.prefix { $0 == " " }), trail = String(inner.reversed().prefix { $0 == " " })
                let core = inner.trimmingCharacters(in: .whitespaces)
                out += lead + "[\(core)](\(link))" + trail
            } else {
                out += inner
            }
            k = j
        }
        return out
    }

    private static func wrap(_ text: String, _ s: Style) -> String {
        let core = text.trimmingCharacters(in: .whitespaces)
        guard !core.isEmpty else { return text }
        let lead = String(text.prefix { $0 == " " || $0 == "\t" })
        let trail = String(text.reversed().prefix { $0 == " " || $0 == "\t" }.reversed())
        var t = core
        if s.code {
            t = "`\(t)`"
        } else {
            if s.italic { t = "*\(t)*" }
            if s.bold { t = "**\(t)**" }
            if s.strike { t = "~~\(t)~~" }
        }
        return lead + t + trail
    }

    private static func isItalic(_ f: PlatformFont) -> Bool {
        #if canImport(AppKit)
        return f.fontDescriptor.symbolicTraits.contains(.italic)
        #else
        return f.fontDescriptor.symbolicTraits.contains(.traitItalic)
        #endif
    }

    // MARK: - 网页源码

    /// 剪贴板里的字像不像网页源码（「从 Markdown / HTML 转换」时决定要不要按网页转）。
    public static func looksLikeHTML(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("<"), t.hasSuffix(">") else { return false }
        return t.range(of: #"</?(p|div|span|h[1-6]|ul|ol|li|strong|em|b|i|a|br|html|body|table)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// 网页源码 → 带格式的字（要在主线程：系统用 WebKit 解析）。
    @MainActor
    public static func attributed(html: String) -> NSAttributedString? {
        try? NSAttributedString(data: Data(html.utf8), options: [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue,
        ], documentAttributes: nil)
    }

    @MainActor
    public static func attributed(rtf: Data) -> NSAttributedString? {
        try? NSAttributedString(data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
    }
}

extension MarkupEditor {
    /// 粘贴成代码块：前后各一行 ```，单独成块（前后补换行）。
    public static func codeBlock(_ text: String, in full: String, at location: Int) -> String {
        let ns = full as NSString
        let before = location > 0 && ns.character(at: location - 1) != 10 ? "\n" : ""
        let after = location < ns.length && ns.character(at: location) != 10 ? "\n" : ""
        let body = text.hasSuffix("\n") ? String(text.dropLast()) : text
        return before + "```\n" + body + "\n```" + after
    }
}
