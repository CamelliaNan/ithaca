import Foundation

/// 换成弯引号（Ulysses §3.6 智能引号替换；做法：打字时不自动换，菜单里手动换）和
/// 补上结尾标记（Ulysses 的 Smart Tags：Mac 上按 Esc）。纯文字变换，算出一个 TextEdit 交给文字视图去改（能撤销）。
enum Typography {
    // MARK: - 弯引号

    /// 把 range 里的直引号换成弯引号：" → “ ”，' → ‘ ’，英文单词里的 ' 是撇号 ’。
    /// 双引号在一段里一开一合轮着算（中文里引号前后常常都是汉字，看前后的字认不准开合），从这一段开头数起，所以只换选区时开合也对。
    /// 代码（行内、代码块）、公式、批注、转义的 \"、链接和图片的地址部分不动。没有要换的返回 nil。
    static func curlyQuotes(_ text: String, in range: NSRange, keeping selection: NSRange) -> TextEdit? {
        let ns = text as NSString
        var replacements: [(location: Int, char: String)] = []
        var inCode = false
        var lineStart = 0
        while lineStart <= ns.length {
            var lineEnd = ns.range(of: "\n", range: NSRange(location: lineStart, length: ns.length - lineStart)).location
            if lineEnd == NSNotFound { lineEnd = ns.length }
            var contentEnd = lineEnd
            if contentEnd > lineStart, ns.character(at: contentEnd - 1) == 0x0D { contentEnd -= 1 }
            let lineRange = NSRange(location: lineStart, length: contentEnd - lineStart)
            let line = ns.substring(with: lineRange)
            let markup = MarkupParser.parse(line: line, inCodeBlock: inCode)
            if markup.block == .codeFence { inCode.toggle() }
            let overlaps = NSIntersectionRange(range, NSRange(location: lineStart, length: lineEnd - lineStart)).length > 0
                || (range.length == 0 && range.location >= lineStart && range.location <= lineEnd)
            if overlaps, ![.codeFence, .code, .comment].contains(markup.block) {
                for (offset, char) in curl(line: line, markup: markup) {
                    let location = lineStart + offset
                    if NSLocationInRange(location, range) { replacements.append((location, char)) }
                }
            }
            if lineEnd >= ns.length { break }
            lineStart = lineEnd + 1
        }
        guard let first = replacements.first, let last = replacements.last else { return nil }
        let span = NSRange(location: first.location, length: last.location + 1 - first.location)
        let out = NSMutableString(string: ns.substring(with: span))
        for r in replacements { out.replaceCharacters(in: NSRange(location: r.location - span.location, length: 1), with: r.char) }
        return TextEdit(range: span, replacement: out as String, selection: selection)
    }

    /// 一行里每个要换的直引号：(在这一行里的位置, 换成什么)
    private static func curl(line: String, markup: LineMarkup) -> [(Int, String)] {
        let ns = line as NSString
        var keep: [NSRange] = []
        for span in markup.inlines {
            switch span.kind {
            case .code, .math, .displayMath, .comment, .escape: keep.append(span.range)
            case .link, .image: if span.markup.count > 1 { keep.append(span.markup[1]) }   // ](地址 "标题")
            default: break
            }
        }
        var out: [(Int, String)] = []
        var doubles = 0, singles = 0
        for i in 0..<ns.length {
            let c = ns.character(at: i)
            guard c == 0x22 || c == 0x27, !keep.contains(where: { NSLocationInRange(i, $0) }) else { continue }
            if c == 0x22 {
                out.append((i, doubles % 2 == 0 ? "“" : "”"))
                doubles += 1
                continue
            }
            let before = i > 0 ? ns.character(at: i - 1) : nil
            let after = i + 1 < ns.length ? ns.character(at: i + 1) : nil
            // 撇号：don't、it's；单词结尾的 students' 前面没有开着的单引号也算
            if isLatinLetterOrDigit(before), isLatinLetterOrDigit(after) || singles % 2 == 0 {
                out.append((i, "’"))
                continue
            }
            out.append((i, singles % 2 == 0 ? "‘" : "’"))
            singles += 1
        }
        return out
    }

    private static func isLatinLetterOrDigit(_ c: unichar?) -> Bool {
        guard let c, let scalar = Unicode.Scalar(c) else { return false }
        return scalar.value < 0x250 && CharacterSet.alphanumerics.contains(scalar)
    }

    // MARK: - 补上结尾标记

    /// 光标前这一段里开了、到行尾也没合上的 ** * __ _ ~~ == `，按里外顺序补上，光标停在补上的后面。
    /// 开头标记后面得紧跟着字（光写了个 ** 不补）；单词中间的 _（snake_case）不算；代码里的不算；代码块、批注行里不补。没有返回 nil。
    static func closeMarkup(_ text: String, _ sel: NSRange) -> TextEdit? {
        guard sel.length == 0 else { return nil }
        let ns = text as NSString
        var lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        if lineRange.length > 0, ns.character(at: NSMaxRange(lineRange) - 1) == 0x0A { lineRange.length -= 1 }
        if lineRange.length > 0, ns.character(at: NSMaxRange(lineRange) - 1) == 0x0D { lineRange.length -= 1 }
        // 这一行在不在 ``` 代码块里：数前面的围栏
        var inCode = false
        for line in ns.substring(to: lineRange.location).components(separatedBy: "\n") where MarkupParser.parse(line: line, inCodeBlock: inCode).block == .codeFence {
            inCode.toggle()
        }
        let line = ns.substring(with: lineRange) as NSString
        let markup = MarkupParser.parse(line: line as String, inCodeBlock: inCode)
        guard ![.codeFence, .code, .comment].contains(markup.block) else { return nil }

        struct Opener { var token: String; var closed = false }
        var openers: [Opener] = []
        var stack: [Int] = []          // openers 的下标，最里面的在最后
        var atCursor: [Int]?
        let cursor = sel.location - lineRange.location
        var i = markup.marker.map(NSMaxRange) ?? 0

        func char(_ k: Int) -> unichar? { k >= 0 && k < line.length ? line.character(at: k) : nil }
        func isSpace(_ c: unichar?) -> Bool { c.map { $0 == 0x20 || $0 == 0x09 || $0 == 0x3000 } ?? true }
        func run(of c: unichar, from k: Int) -> Int { var n = 0; while char(k + n) == c { n += 1 }; return n }

        while i < line.length {
            if atCursor == nil, i >= cursor { atCursor = stack }
            let c = line.character(at: i)
            // 开着的行内代码：只认同样长的一串 ` 合上
            if let top = stack.last, openers[top].token.first == "`" {
                if c == 0x60 {
                    let n = run(of: c, from: i)
                    if n == openers[top].token.count { openers[top].closed = true; stack.removeLast() }
                    i += n
                } else {
                    i += 1
                }
                continue
            }
            if c == 0x5C { i += 2; continue }   // \ 转义
            var token: String?
            if c == 0x60 {
                token = String(repeating: "`", count: run(of: c, from: i))
            } else if let next = char(i + 1), next == c, [0x2A, 0x5F, 0x7E, 0x3D].contains(c) {   // ** __ ~~ ==
                token = String(repeating: Character(Unicode.Scalar(c)!), count: 2)
            } else if c == 0x2A || c == 0x5F {   // * _
                token = String(Character(Unicode.Scalar(c)!))
            }
            guard let token else { i += 1; continue }
            let width = token.utf16.count
            if let k = stack.lastIndex(where: { openers[$0].token == token }), !isSpace(char(i - 1)) {
                // 合上（中间没合上的也一起丢掉）
                for j in stack[k...] { openers[j].closed = true }
                stack.removeSubrange(k...)
            } else if !isSpace(char(i + width)) && !(token.first == "_" && isLatinLetterOrDigit(char(i - 1))) {
                openers.append(Opener(token: token))
                stack.append(openers.count - 1)
            }
            i += width
        }
        let open = (atCursor ?? stack).filter { !openers[$0].closed }
        guard !open.isEmpty else { return nil }
        let closing = open.reversed().map { openers[$0].token }.joined()
        let length = (closing as NSString).length
        return TextEdit(range: sel, replacement: closing, selection: NSRange(location: sel.location + length, length: 0))
    }
}
