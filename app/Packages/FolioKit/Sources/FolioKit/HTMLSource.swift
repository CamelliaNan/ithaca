import Foundation

/// 网页源码（「改源码、旁边看效果」，Mac）：认出哪些是标签、哪些是字；样式、脚本、塞在文件里的图片
/// 折成一格；网页上点的那句话对回源码里的位置。只读、不改写——存回去的就是用户改了的那几个字，别的一个字不动。
/// 位置一律用 UTF-16（和文字视图的 NSRange 一样）。
public enum HTMLSource {

    // MARK: - 变淡的那些

    public enum Kind: Equatable, Sendable {
        /// `<p class="x">`、`</p>`、`<!doctype html>`
        case tag
        /// `<!-- … -->`
        case comment
        /// `<style>` / `<script>` 里面的代码
        case code
    }

    public struct Span: Equatable, Sendable {
        public var range: NSRange
        public var kind: Kind
    }

    /// 标签、注释、样式 / 脚本里的代码（编辑器里画淡）。别的都是字（亮着）
    public static func spans(in text: String) -> [Span] {
        var out: [Span] = []
        scan(Array(text.utf16)) { token in
            switch token {
            case let .tag(r, _, _): out.append(Span(range: r, kind: .tag))
            case let .comment(r): out.append(Span(range: r, kind: .comment))
            case let .raw(r, _): if r.length > 0 { out.append(Span(range: r, kind: .code)) }
            case .text: break
            }
        }
        return out
    }

    // MARK: - 折起来的

    public struct Fold: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case style, script, data, svg }
        /// 在源码里的范围（样式 / 脚本 / 图形：标签里面的全部；data：从 `data:` 到结尾）
        public var range: NSRange
        public var kind: Kind
        /// 格子上的字：「样式 · 109 行」「图片 · 1.8 MB」
        public var label: String
        /// data 的类型（`image/png`）；样式、脚本是 nil
        public var mime: String?
    }

    /// 要折成一格的：样式、脚本、内嵌的矢量图形（够长的）；标签里塞着的 data:（图片、字体……够大的）。按位置排好
    public static func folds(in source: String, minCode: Int = 200, minData: Int = 1024) -> [Fold] {
        let u = Array(source.utf16)
        var out: [Fold] = []
        // 正在一段 <svg> 里：从哪开始、套了几层（图形里的东西跟着整段折，不另折）
        var svgStart = -1
        var svgDepth = 0
        scan(u) { token in
            switch token {
            case let .raw(r, name):
                guard svgDepth == 0, r.length >= minCode, name == "style" || name == "script" else { return }
                let isStyle = name == "style"
                let lines = nonEmptyLines(u, r)
                let size = lines >= 3 ? "\(lines) 行" : sizeText(utf8Count(u, r))
                out.append(Fold(range: r, kind: isStyle ? .style : .script, label: "\(isStyle ? "样式" : "脚本") · \(size)", mime: nil))
            case let .tag(r, name, closing):
                if name == "svg" {
                    let selfClosing = r.length >= 2 && u[NSMaxRange(r) - 2] == slash
                    if !closing, !selfClosing {
                        if svgDepth == 0 { svgStart = NSMaxRange(r) }
                        svgDepth += 1
                        return
                    }
                    if closing, svgDepth > 0 {
                        svgDepth -= 1
                        if svgDepth == 0, r.location - svgStart >= minCode {
                            let content = NSRange(location: svgStart, length: r.location - svgStart)
                            out.append(Fold(range: content, kind: .svg, label: "图形 · \(sizeText(utf8Count(u, content)))", mime: nil))
                        }
                        return
                    }
                }
                if svgDepth == 0 { out += dataURIs(u, in: r, min: minData) }
            default: break
            }
        }
        return out
    }

    /// 源码里的位置 → 折起来以后（每一格只占一个字）的位置。落在某一格里面就是那一格
    /// - Parameter folds: 每一格在折后文字里的位置和它代表的源码长度，按位置排好
    public static func displayOffset(forSource s: Int, folds: [(display: Int, length: Int)]) -> Int {
        var delta = 0
        for f in folds {
            let start = f.display + delta
            if s < start { break }
            if s < start + f.length { return f.display }
            delta += f.length - 1
        }
        return s - delta
    }

    // MARK: - 网页上点了一句 → 源码里的位置

    /// 网页上点到的地方：那一段字（DOM 里的一个文字节点）、点在第几个字、同样内容的段在它前面有几段
    public struct Pick: Equatable, Sendable {
        public var text: String
        public var offset: Int
        public var occurrence: Int
        public init(text: String, offset: Int, occurrence: Int) {
            self.text = text
            self.offset = offset
            self.occurrence = occurrence
        }
    }

    /// 对上了：点的那一处在源码里的位置，和它所在的那一段字的范围（UTF-16）
    public struct Located: Equatable, Sendable {
        public var offset: Int
        public var segment: NSRange
    }

    /// 网页上点的那一处在源码里的位置。对不上（脚本后来加的字）就是 nil
    public static func locate(_ pick: Pick, in source: String) -> Located? {
        let u = Array(source.utf16)
        let segments = textSegments(u)
        let target = Array(pick.text.utf16)
        func at(_ s: TextSegment, _ local: Int) -> Located {
            let first = s.offsets.first ?? 0
            return Located(offset: s.offsets[min(max(local, 0), s.offsets.count - 1)],
                           segment: NSRange(location: first, length: (s.offsets.last ?? first) - first))
        }
        // 一模一样的那一段（同样内容的有几段，按网页上数的第几段）
        let exact = segments.filter { $0.decoded == target }
        if !exact.isEmpty {
            return at(exact.indices.contains(pick.occurrence) ? exact[pick.occurrence] : exact[0], pick.offset)
        }
        // 去掉头尾空白再比（<pre> 后面第一个换行网页里没有）
        let trimmedTarget = trim(target)
        guard !trimmedTarget.isEmpty else { return nil }
        let loose = segments.filter { trim($0.decoded) == trimmedTarget }
        if !loose.isEmpty {
            let s = loose.indices.contains(pick.occurrence) ? loose[pick.occurrence] : loose[0]
            return at(s, pick.offset - leading(target) + leading(s.decoded))
        }
        // 网页上那段是源码里某一段的一部分（脚本拆过）
        if trimmedTarget.count >= 4 {
            for s in segments {
                if let i = firstIndex(of: trimmedTarget, in: s.decoded) {
                    return at(s, i + pick.offset - leading(target))
                }
            }
        }
        return nil
    }

    // MARK: - 扫描

    enum Token {
        /// 标签：范围、标签名（小写；`!doctype`、`/p` 这种不算名字，是空的）、是不是结束标签
        case tag(NSRange, String, Bool)
        case comment(NSRange)
        /// 样式、脚本里面（不认标签，原样）
        case raw(NSRange, String)
        case text(NSRange)
    }

    private static let lt: UInt16 = 60, gt: UInt16 = 62, slash: UInt16 = 47, bang: UInt16 = 33, question: UInt16 = 63
    private static let dquote: UInt16 = 34, squote: UInt16 = 39, equals: UInt16 = 61, dash: UInt16 = 45, amp: UInt16 = 38, semi: UInt16 = 59
    private static let cr: UInt16 = 13, lf: UInt16 = 10

    private static func isLetter(_ c: UInt16) -> Bool { (65...90).contains(c) || (97...122).contains(c) }
    private static func isSpace(_ c: UInt16) -> Bool { c == 32 || c == 9 || c == 10 || c == 12 || c == 13 }
    private static func lower(_ c: UInt16) -> UInt16 { (65...90).contains(c) ? c + 32 : c }

    /// 照浏览器的大致读法扫一遍：标签、注释、样式 / 脚本里的原样内容、字
    static func scan(_ u: [UInt16], _ emit: (Token) -> Void) {
        let n = u.count
        var i = 0
        var textStart = 0
        func flushText(_ end: Int) {
            if end > textStart { emit(.text(NSRange(location: textStart, length: end - textStart))) }
        }
        while i < n {
            guard u[i] == lt, i + 1 < n else { i += 1; continue }
            let next = u[i + 1]
            if next == bang, i + 3 < n, u[i + 2] == dash, u[i + 3] == dash {
                // 注释
                flushText(i)
                var j = i + 4
                while j + 2 < n, !(u[j] == dash && u[j + 1] == dash && u[j + 2] == gt) { j += 1 }
                let end = j + 2 < n ? j + 3 : n
                emit(.comment(NSRange(location: i, length: end - i)))
                i = end; textStart = i
            } else if next == bang || next == question {
                // <!doctype …>、<?xml …?>
                flushText(i)
                var j = i + 2
                while j < n, u[j] != gt { j += 1 }
                let end = min(j + 1, n)
                emit(.tag(NSRange(location: i, length: end - i), "", false))
                i = end; textStart = i
            } else if isLetter(next) || (next == slash && i + 2 < n && isLetter(u[i + 2])) {
                flushText(i)
                let closing = next == slash
                var j = i + (closing ? 2 : 1)
                var name: [UInt16] = []
                while j < n, !isSpace(u[j]), u[j] != gt, u[j] != slash { name.append(lower(u[j])); j += 1 }
                // 属性：等号后面的引号里有「>」也不算结束
                var lastNonSpace: UInt16 = 0
                while j < n, u[j] != gt {
                    let c = u[j]
                    if (c == dquote || c == squote) && lastNonSpace == equals {
                        var k = j + 1
                        while k < n, u[k] != c { k += 1 }
                        j = min(k + 1, n)
                        lastNonSpace = c
                        continue
                    }
                    if !isSpace(c) { lastNonSpace = c }
                    j += 1
                }
                let end = min(j + 1, n)
                let tagName = String(decoding: name, as: UTF16.self)
                emit(.tag(NSRange(location: i, length: end - i), tagName, closing))
                i = end; textStart = i
                // 样式、脚本里面原样；标题、文本框里面是字（不认标签）
                if !closing, ["style", "script", "title", "textarea"].contains(tagName),
                   !(end >= 2 && u[end - 2] == slash) {
                    let close = closingTag(u, from: i, name: name)
                    if tagName == "style" || tagName == "script" {
                        emit(.raw(NSRange(location: i, length: close - i), tagName))
                    } else if close > i {
                        emit(.text(NSRange(location: i, length: close - i)))
                    }
                    i = close; textStart = i
                }
            } else {
                i += 1
            }
        }
        flushText(n)
    }

    /// `</name` 从哪开始（不分大小写，后面跟空白、/ 或 >）；没有就是结尾
    private static func closingTag(_ u: [UInt16], from start: Int, name: [UInt16]) -> Int {
        let n = u.count
        var j = start
        while j + 1 + name.count < n {
            if u[j] == lt, u[j + 1] == slash {
                var match = true
                for (k, c) in name.enumerated() where lower(u[j + 2 + k]) != c { match = false; break }
                if match {
                    let after = j + 2 + name.count
                    if after >= n || isSpace(u[after]) || u[after] == gt || u[after] == slash { return j }
                }
            }
            j += 1
        }
        return n
    }

    // MARK: - 字（解开 &amp; 这种，记下每个字在源码里的位置）

    struct TextSegment {
        /// 网页里看到的那一段（&amp; 解开、\r\n 变 \n）
        var decoded: [UInt16]
        /// decoded 每个字在源码里的位置，最后多一个：段尾
        var offsets: [Int]
    }

    static func textSegments(_ u: [UInt16]) -> [TextSegment] {
        var out: [TextSegment] = []
        scan(u) { token in
            guard case let .text(r) = token else { return }
            var decoded: [UInt16] = []
            var offsets: [Int] = []
            var i = r.location
            let end = NSMaxRange(r)
            while i < end {
                let c = u[i]
                if c == amp, let (value, length) = entity(u, at: i, end: end) {
                    for unit in value { decoded.append(unit); offsets.append(i) }
                    i += length
                } else if c == cr {
                    decoded.append(lf); offsets.append(i)
                    i += (i + 1 < end && u[i + 1] == lf) ? 2 : 1
                } else {
                    decoded.append(c); offsets.append(i)
                    i += 1
                }
            }
            offsets.append(end)
            out.append(TextSegment(decoded: decoded, offsets: offsets))
        }
        return out
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
        "middot": "·", "mdash": "—", "ndash": "–", "hellip": "…", "bull": "•",
        "ldquo": "“", "rdquo": "”", "lsquo": "‘", "rsquo": "’", "laquo": "«", "raquo": "»",
        "copy": "©", "reg": "®", "trade": "™", "times": "×", "divide": "÷", "plusmn": "±", "deg": "°",
        "rarr": "→", "larr": "←", "uarr": "↑", "darr": "↓", "harr": "↔", "rArr": "⇒",
        "yen": "¥", "euro": "€", "pound": "£", "cent": "¢", "sect": "§", "para": "¶",
        "ensp": "\u{2002}", "emsp": "\u{2003}", "thinsp": "\u{2009}", "zwj": "\u{200D}", "zwnj": "\u{200C}",
        "check": "✓", "star": "☆",
    ]

    /// `&名字;` / `&#123;` / `&#x1F;`：解开后的字和占了源码几个字。认不出就 nil（原样当字）
    private static func entity(_ u: [UInt16], at i: Int, end: Int) -> ([UInt16], Int)? {
        var j = i + 1
        while j < end, j - i <= 32, u[j] != semi, u[j] != amp, !isSpace(u[j]), u[j] != lt { j += 1 }
        guard j < end, u[j] == semi, j > i + 1 else { return nil }
        let body = String(decoding: u[(i + 1)..<j], as: UTF16.self)
        let length = j - i + 1
        if body.hasPrefix("#") {
            let digits = body.dropFirst()
            let value = digits.lowercased().hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits, radix: 10)
            guard let value, let scalar = Unicode.Scalar(value) else { return nil }
            return (Array(String(Character(scalar)).utf16), length)
        }
        guard let s = named[body] else { return nil }
        return (Array(s.utf16), length)
    }

    // MARK: - 小工具

    private static func dataURIs(_ u: [UInt16], in tag: NSRange, min: Int) -> [Fold] {
        let marker: [UInt16] = Array("data:".utf16)
        var out: [Fold] = []
        var j = tag.location
        let end = NSMaxRange(tag)
        while j + marker.count < end {
            var hit = true
            for k in 0..<marker.count where lower(u[j + k]) != marker[k] { hit = false; break }
            guard hit else { j += 1; continue }
            // 往后走到引号、括号、空白、> 为止
            var k = j + marker.count
            var comma = -1
            while k < end {
                let c = u[k]
                if c == dquote || c == squote || c == gt || c == 41 /* ) */ || isSpace(c) { break }
                if c == 44 /* , */, comma < 0 { comma = k }
                k += 1
            }
            let length = k - j
            if length >= min, comma > 0 {
                let header = String(decoding: u[(j + marker.count)..<comma], as: UTF16.self)
                let parts = header.split(separator: ";").map(String.init)
                let mime = parts.first.flatMap { $0.contains("/") ? $0.lowercased() : nil }
                let base64 = parts.contains { $0.lowercased() == "base64" }
                let payload = k - comma - 1
                let bytes = base64 ? payload * 3 / 4 : payload
                out.append(Fold(range: NSRange(location: j, length: length), kind: .data,
                                label: "\(kindName(mime)) · \(sizeText(bytes))", mime: mime))
            }
            j = k
        }
        return out
    }

    private static func kindName(_ mime: String?) -> String {
        guard let mime else { return "数据" }
        if mime.hasPrefix("image/") { return "图片" }
        if mime.hasPrefix("font/") || mime.contains("font") { return "字体" }
        if mime.hasPrefix("audio/") { return "音频" }
        if mime.hasPrefix("video/") { return "视频" }
        return "数据"
    }

    /// 1.8 MB / 320 KB / 12 KB / 3.4 KB / 512 字节
    static func sizeText(_ bytes: Int) -> String {
        let kb = Double(bytes) / 1024
        if kb < 1 { return "\(bytes) 字节" }
        if kb < 10 { return String(format: "%.1f KB", kb) }
        if kb < 1024 { return "\(Int(kb.rounded())) KB" }
        return String(format: "%.1f MB", kb / 1024)
    }

    private static func nonEmptyLines(_ u: [UInt16], _ r: NSRange) -> Int {
        var lines = 0
        var hasContent = false
        for i in r.location..<NSMaxRange(r) {
            let c = u[i]
            if c == lf || c == cr {
                if hasContent { lines += 1 }
                hasContent = false
            } else if !isSpace(c) {
                hasContent = true
            }
        }
        return lines + (hasContent ? 1 : 0)
    }

    private static func utf8Count(_ u: [UInt16], _ r: NSRange) -> Int {
        String(decoding: u[r.location..<NSMaxRange(r)], as: UTF16.self).utf8.count
    }

    private static func trim(_ s: [UInt16]) -> [UInt16] {
        var a = s[...]
        while let f = a.first, isSpace(f) || f == 0xA0 { a = a.dropFirst() }
        while let l = a.last, isSpace(l) || l == 0xA0 { a = a.dropLast() }
        return Array(a)
    }

    private static func leading(_ s: [UInt16]) -> Int {
        var k = 0
        while k < s.count, isSpace(s[k]) || s[k] == 0xA0 { k += 1 }
        return k
    }

    private static func firstIndex(of needle: [UInt16], in hay: [UInt16]) -> Int? {
        guard !needle.isEmpty, needle.count <= hay.count else { return nil }
        for i in 0...(hay.count - needle.count) where hay[i] == needle[0] {
            if Array(hay[i..<(i + needle.count)]) == needle { return i }
        }
        return nil
    }
}
