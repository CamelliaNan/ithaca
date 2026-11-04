import Foundation

/// 打字机「聚焦高亮」要亮着的那一段：当前句 / 当前段（当前行要看排版，在编辑器里算）。
public enum FocusRange {
    /// 光标所在的这一行（= 一段，不含换行）。
    public static func paragraph(in text: String, at location: Int) -> NSRange {
        let ns = text as NSString
        guard ns.length > 0 else { return NSRange(location: 0, length: 0) }
        var r = ns.paragraphRange(for: NSRange(location: min(location, ns.length), length: 0))
        if location == ns.length, r.length == 0, location > 0 {
            r = ns.paragraphRange(for: NSRange(location: location - 1, length: 0))
        }
        while r.length > 0, [0x0A, 0x0D].contains(ns.character(at: NSMaxRange(r) - 1)) { r.length -= 1 }
        return r
    }

    static let sentenceEnd = try! NSRegularExpression(pattern: #"[。！？!?…]+[」』”"）)]*|\.(?=\s|$)"#)

    /// 光标所在的句子（句末标点算进这一句），不跨段。
    public static func sentence(in text: String, at location: Int) -> NSRange {
        let para = paragraph(in: text, at: location)
        let ns = text as NSString
        var start = para.location
        for m in sentenceEnd.matches(in: text, range: para) {
            let end = NSMaxRange(m.range)
            if location < end || end == NSMaxRange(para) {
                // 去掉句首空白
                var s = start
                while s < end, ns.character(at: s) == 0x20 { s += 1 }
                return NSRange(location: s, length: end - s)
            }
            start = end
        }
        var s = start
        while s < NSMaxRange(para), ns.character(at: s) == 0x20 { s += 1 }
        return NSRange(location: s, length: NSMaxRange(para) - s)
    }
}
