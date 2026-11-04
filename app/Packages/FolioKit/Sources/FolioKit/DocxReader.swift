import Foundation

/// 导入 Word（.docx，Ulysses §8.4「保留格式和表格」）：自己解开 zip、读 XML，手机上也能用（系统的 DOCX 读取只有 Mac 有）。
/// 认得：标题层级（样式名 heading N / 标题 N、大纲级别）、Title、引用、代码样式、列表（项目符号 / 编号、几级缩进）、
/// 粗体、斜体、删除线、高亮、等宽字（行内代码）、链接（外部链接、HYPERLINK 域）、脚注、图片、表格、分隔行（＊＊＊）、
/// 文档属性里的关键词和创建 / 修改日期。目录（TOC 样式的段落）、页眉页脚、批注、修订里删掉的字不要。
public enum DocxReader {
    public enum Failure: Error, Equatable {
        case notDocx
    }

    public static func read(_ data: Data) throws -> ImportedSheet {
        let entries = try ZipReader.entries(data)
        var files: [String: Data] = [:]
        for e in entries where !e.isDirectory { files[e.path] = e.data }
        guard let documentData = files["word/document.xml"], let document = XMLNode.parse(documentData) else { throw Failure.notDocx }

        var reader = Reader()
        reader.styles = Styles(files["word/styles.xml"].flatMap(XMLNode.parse))
        reader.numbering = Numbering(files["word/numbering.xml"].flatMap(XMLNode.parse))
        reader.rels = relationships(files["word/_rels/document.xml.rels"].flatMap(XMLNode.parse))
        reader.files = files
        if let footnotes = files["word/footnotes.xml"].flatMap(XMLNode.parse) {
            for note in footnotes.all("w:footnote") {
                guard let id = note["w:id"], note["w:type"] == nil || note["w:type"] == "normal" else { continue }
                reader.footnoteBodies[id] = note
            }
        }
        let footnoteRels = relationships(files["word/_rels/footnotes.xml.rels"].flatMap(XMLNode.parse))

        let body = document.first("w:body") ?? document
        reader.bodySize = bodySize(body)
        reader.blocks(body.children)
        var text = reader.output()

        // 脚注：按出现的先后编号，内容接在末尾
        if !reader.footnoteOrder.isEmpty {
            var notes: [String] = []
            for (n, id) in reader.footnoteOrder.enumerated() {
                guard let node = reader.footnoteBodies[id] else { continue }
                var sub = Reader()
                sub.styles = reader.styles
                sub.numbering = reader.numbering
                sub.rels = footnoteRels
                sub.files = files
                sub.imageOffset = reader.images.count
                sub.blocks(node.children)
                reader.images += sub.images
                let body = sub.lines.map(\.text).filter { !$0.isEmpty }.joined(separator: " ")
                notes.append("[^\(n + 1)]: \(body)")
            }
            if !notes.isEmpty { text += "\n\n" + notes.joined(separator: "\n") }
        }

        var sheet = ImportedSheet(text: text, images: reader.images)
        if let core = files["docProps/core.xml"].flatMap(XMLNode.parse) {
            let keywords = core.first("cp:keywords")?.text ?? ""
            sheet.keywords = keywords.split(whereSeparator: { ",;，；、".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            sheet.created = core.first("dcterms:created").flatMap { ISO8601DateFormatter().date(from: $0.text.trimmingCharacters(in: .whitespaces)) }
            sheet.modified = core.first("dcterms:modified").flatMap { ISO8601DateFormatter().date(from: $0.text.trimmingCharacters(in: .whitespaces)) }
        }
        return sheet
    }

    /// 正文字号（半磅）：字数最多的那个字号。没写字号的按 Word 默认的 11 磅
    static func bodySize(_ body: XMLNode) -> Double {
        var counts: [Double: Int] = [:]
        for r in body.all("w:r") {
            let n = r.all("w:t").reduce(0) { $0 + $1.text.count }
            guard n > 0 else { continue }
            counts[runSize(r) ?? 22, default: 0] += n
        }
        return counts.max { $0.value < $1.value }?.key ?? 22
    }

    static func runSize(_ r: XMLNode) -> Double? {
        r.children.first { $0.name == "w:rPr" }?.children.first { $0.name == "w:sz" }?["w:val"].flatMap(Double.init)
    }

    static func relationships(_ node: XMLNode?) -> [String: (target: String, external: Bool)] {
        var rels: [String: (String, Bool)] = [:]
        for r in node?.all("Relationship") ?? [] {
            guard let id = r["Id"], let target = r["Target"] else { continue }
            rels[id] = (target, r["TargetMode"] == "External")
        }
        return rels
    }

    // MARK: - 样式、编号

    struct Styles {
        struct Style {
            var name: String
            var basedOn: String?
            var outline: Int?
            var numID: String?
        }
        var byID: [String: Style] = [:]
        var defaultParagraph: String?

        init(_ node: XMLNode?) {
            for s in node?.all("w:style") ?? [] {
                guard let id = s["w:styleId"] else { continue }
                let ppr = s.first("w:pPr")
                byID[id] = Style(name: s.first("w:name")?["w:val"] ?? id,
                                 basedOn: s.first("w:basedOn")?["w:val"],
                                 outline: ppr?.first("w:outlineLvl")?["w:val"].flatMap(Int.init),
                                 numID: ppr?.first("w:numPr")?.first("w:numId")?["w:val"])
                if s["w:type"] == "paragraph", s["w:default"] == "1" { defaultParagraph = id }
            }
        }

        /// 顺着 basedOn 往上找，第一个给出答案的
        func lookup<T>(_ id: String?, _ f: (String, Style) -> T?) -> T? {
            var current = id
            var seen: Set<String> = []
            while let c = current, !seen.contains(c) {
                seen.insert(c)
                guard let s = byID[c] else { return nil }
                if let v = f(c, s) { return v }
                current = s.basedOn
            }
            return nil
        }

        func name(_ id: String?) -> String {
            (id.flatMap { byID[$0]?.name } ?? id ?? "").lowercased()
        }

        func headingLevel(_ id: String?) -> Int? {
            lookup(id) { styleID, s in
                let n = s.name.lowercased()
                if n == "title" { return 1 }
                for prefix in ["heading ", "标题 ", "標題 ", "heading"] where n.hasPrefix(prefix) {
                    if let level = Int(n.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)), (1...9).contains(level) { return min(level, 6) }
                }
                if let o = s.outline, o < 9 { return min(o + 1, 6) }
                return nil
            }
        }

        func isTOC(_ id: String?) -> Bool {
            let n = name(id)
            return n.hasPrefix("toc") || n.hasPrefix("目录") || n.hasPrefix("目錄")
        }

        func isQuote(_ id: String?) -> Bool {
            lookup(id) { _, s in
                let n = s.name.lowercased()
                return n.contains("quote") || n.contains("引用") || n == "block text" ? true : nil
            } ?? false
        }

        func isCode(_ id: String?) -> Bool {
            lookup(id) { _, s in
                let n = s.name.lowercased()
                return n.contains("code") || n.contains("代码") || n == "html preformatted" || n == "plain text" ? true : nil
            } ?? false
        }

        func numID(_ id: String?) -> String? {
            lookup(id) { _, s in s.numID }
        }
    }

    struct Numbering {
        /// numId → 每一级是不是编号（不是就是项目符号）
        var ordered: [String: [Int: Bool]] = [:]

        init(_ node: XMLNode?) {
            guard let node else { return }
            var abstract: [String: [Int: Bool]] = [:]
            for a in node.all("w:abstractNum") {
                guard let id = a["w:abstractNumId"] else { continue }
                var levels: [Int: Bool] = [:]
                for l in a.all("w:lvl") {
                    guard let ilvl = l["w:ilvl"].flatMap(Int.init) else { continue }
                    let fmt = l.first("w:numFmt")?["w:val"] ?? "bullet"
                    levels[ilvl] = fmt != "bullet" && fmt != "none"
                }
                abstract[id] = levels
            }
            for n in node.all("w:num") {
                guard let id = n["w:numId"], let a = n.first("w:abstractNumId")?["w:val"] else { continue }
                ordered[id] = abstract[a] ?? [:]
            }
        }

        func isOrdered(_ numID: String, level: Int) -> Bool { ordered[numID]?[level] ?? false }
    }

    // MARK: - 转换

    struct Line {
        enum Kind: Equatable { case text, code, table }
        var kind: Kind
        var text: String
    }

    /// 一段里的一小块字，带格式
    struct Piece: Equatable {
        var text: String
        var bold = false
        var italic = false
        var strike = false
        var highlight = false
        var code = false
        var link: String?
        /// 已经是 Markdown 了（脚注引用、图片），不加格式、不转义
        var raw = false

        func sameStyle(_ o: Piece) -> Bool {
            bold == o.bold && italic == o.italic && strike == o.strike && highlight == o.highlight && code == o.code && link == o.link && raw == o.raw
        }
    }

    struct Reader {
        var styles = Styles(nil)
        var numbering = Numbering(nil)
        var rels: [String: (target: String, external: Bool)] = [:]
        var files: [String: Data] = [:]
        var footnoteBodies: [String: XMLNode] = [:]
        var footnoteOrder: [String] = []
        var images: [ImportedSheet.Image] = []
        var imageOffset = 0
        var lines: [Line] = []
        /// 正文字号（半磅）：没用标题样式、直接把字放大加粗的标题按它比（textutil、一些网页转的文件这样）
        var bodySize: Double = 22
        /// 编号列表每一级数到几了（numId → 级 → 数）
        var counters: [String: [Int: Int]] = [:]

        mutating func blocks(_ nodes: [XMLNode]) {
            for node in nodes {
                switch node.name {
                case "w:p": paragraph(node)
                case "w:tbl": table(node)
                case "w:sdt": blocks(node.first("w:sdtContent")?.children ?? [])
                case "w:customXml", "w:smartTag", "w:ins": blocks(node.children)
                default: break
                }
            }
        }

        mutating func paragraph(_ p: XMLNode) {
            let ppr = p.first("w:pPr")
            let styleID = ppr?.first("w:pStyle")?["w:val"] ?? styles.defaultParagraph
            if styles.isTOC(styleID) { return }
            let parts = pieces(p.children)
            var text = render(parts)
            let plain = text.trimmingCharacters(in: .whitespaces)
            let visible = parts.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            // 代码样式，或者整段都是等宽字：代码块
            if styles.isCode(styleID) || (!visible.isEmpty && visible.allSatisfy { $0.code && !$0.raw }) {
                lines.append(Line(kind: .code, text: plainText(p.children)))
                return
            }
            // ＊＊＊、***、* * *：分隔行
            if !plain.isEmpty, plain.allSatisfy({ "*＊-—_ 　".contains($0) }), plain.filter({ "*＊".contains($0) }).count >= 3 {
                lines.append(Line(kind: .text, text: "***"))
                return
            }
            let outline = ppr?.first("w:outlineLvl")?["w:val"].flatMap(Int.init)
            if let level = styles.headingLevel(styleID) ?? outline.flatMap({ $0 < 9 ? min($0 + 1, 6) : nil }) ?? directHeading(p, visible) {
                if plain.isEmpty { return }
                lines.append(Line(kind: .text, text: String(repeating: "#", count: level) + " " + strippedBold(plain)))
                return
            }
            let numPr = ppr?.first("w:numPr")
            if let numID = numPr?.first("w:numId")?["w:val"] ?? styles.numID(styleID), numID != "0" {
                let level = min(max(numPr?.first("w:ilvl")?["w:val"].flatMap(Int.init) ?? 0, 0), 8)
                let indent = String(repeating: "  ", count: max(0, level))
                if numbering.isOrdered(numID, level: level) {
                    var levels = counters[numID] ?? [:]
                    let n = (levels[level] ?? 0) + 1
                    levels[level] = n
                    for deeper in levels.keys where deeper > level { levels[deeper] = nil }
                    counters[numID] = levels
                    lines.append(Line(kind: .text, text: indent + "\(n). " + plain))
                } else {
                    lines.append(Line(kind: .text, text: indent + "- " + plain))
                }
                return
            }
            // 手打的列表符号（「•⇥苹果」「1⇥第一」）：几级看左缩进
            if let m = RichTextConverter.listMarker.firstMatch(in: plain, range: NSRange(location: 0, length: (plain as NSString).length)) {
                let marker = (plain as NSString).substring(with: m.range).trimmingCharacters(in: .whitespaces)
                let rest = (plain as NSString).substring(from: NSMaxRange(m.range))
                var left = ppr?.first("w:ind").flatMap { $0["w:left"] ?? $0["w:start"] }.flatMap(Double.init) ?? 0
                if !left.isFinite { left = 0 }
                let indent = String(repeating: "  ", count: min(8, max(0, Int((min(max(left, 0), 20_000) / 720).rounded()) - 1)))
                if let n = Int(marker.trimmingCharacters(in: CharacterSet(charactersIn: ".)"))) {
                    lines.append(Line(kind: .text, text: indent + "\(n). " + rest))
                } else if "•◦▪▫●○■□‣⁃-–".contains(marker) {
                    lines.append(Line(kind: .text, text: indent + "- " + rest))
                } else {
                    lines.append(Line(kind: .text, text: indent + marker + " " + rest))
                }
                return
            }
            if styles.isQuote(styleID) {
                text = "> " + plain
                lines.append(Line(kind: .text, text: text))
                return
            }
            lines.append(Line(kind: .text, text: text.trimmingCharacters(in: .whitespaces)))
        }

        /// 没用标题样式、整段加粗且比正文大的：按大多少算几级（和粘贴富文本时一样：1.7 倍、1.35 倍、1.12 倍）
        func directHeading(_ p: XMLNode, _ visible: [Piece]) -> Int? {
            guard !visible.isEmpty, visible.allSatisfy({ $0.bold && !$0.raw }) else { return nil }
            let text = visible.map(\.text).joined()
            guard text.count <= 120 else { return nil }
            let size = p.all("w:r").compactMap(DocxReader.runSize).max() ?? bodySize
            let ratio = size / max(1, bodySize)
            if ratio >= 1.7 { return 1 }
            if ratio >= 1.35 { return 2 }
            if ratio >= 1.12 { return 3 }
            return nil
        }

        /// 标题本来就是粗体，不用再包 **
        func strippedBold(_ s: String) -> String {
            guard s.hasPrefix("**"), s.hasSuffix("**"), s.count > 4 else { return s }
            let inner = s.dropFirst(2).dropLast(2)
            return inner.contains("**") ? s : String(inner)
        }

        mutating func table(_ tbl: XMLNode) {
            var rows: [[String]] = []
            for tr in tbl.children where tr.name == "w:tr" {
                var row: [String] = []
                for tc in tr.children where tc.name == "w:tc" {
                    var cell = Reader()
                    cell.styles = styles
                    cell.numbering = numbering
                    cell.rels = rels
                    cell.files = files
                    cell.footnoteBodies = footnoteBodies
                    cell.footnoteOrder = footnoteOrder
                    cell.imageOffset = imageOffset + images.count
                    cell.blocks(tc.children)
                    images += cell.images
                    footnoteOrder = cell.footnoteOrder
                    let text = cell.lines.map(\.text).filter { !$0.isEmpty }.joined(separator: "<br>")
                    row.append(text.replacingOccurrences(of: "|", with: "\\|"))
                }
                if !row.isEmpty { rows.append(row) }
            }
            guard let width = rows.map(\.count).max(), width > 0 else { return }
            // 表头整格都是粗体的（Word 里常这样排，Folio 导出也是）：Markdown 的表头本来就粗，去掉 **
            rows[0] = rows[0].map { strippedBold($0) }
            var out: [String] = []
            for (i, row) in rows.enumerated() {
                let cells = row + Array(repeating: "", count: width - row.count)
                out.append("| " + cells.joined(separator: " | ") + " |")
                if i == 0 { out.append("|" + Array(repeating: " --- |", count: width).joined()) }
            }
            lines.append(Line(kind: .table, text: out.joined(separator: "\n")))
        }

        /// 一段里的字（不带格式），代码块用
        func plainText(_ nodes: [XMLNode]) -> String {
            var s = ""
            for n in nodes {
                switch n.name {
                case "w:t": s += n.text
                case "w:tab": s += "\t"
                case "w:br", "w:cr": s += "\n"
                case "w:del", "w:instrText", "w:pPr", "w:rPr": break
                default: s += plainText(n.children)
                }
            }
            return s
        }

        mutating func pieces(_ nodes: [XMLNode], link: String? = nil) -> [Piece] {
            var out: [Piece] = []
            var fieldLink: String?
            var inInstr = false
            var instr = ""
            for n in nodes {
                switch n.name {
                case "w:r":
                    // 域（HYPERLINK 等）：begin … 指令 … separate … 显示的字 … end
                    if let fld = n.first("w:fldChar")?["w:fldCharType"] {
                        switch fld {
                        case "begin": inInstr = true; instr = ""
                        case "separate":
                            inInstr = false
                            fieldLink = Self.hyperlinkTarget(instr)
                        case "end": inInstr = false; fieldLink = nil
                        default: break
                        }
                        continue
                    }
                    if inInstr {
                        instr += n.all("w:instrText").map(\.text).joined()
                        continue
                    }
                    out += run(n, link: link ?? fieldLink)
                case "w:hyperlink":
                    var target: String?
                    if let id = n["r:id"], let r = rels[id], r.external { target = r.target }
                    out += pieces(n.children, link: target ?? link)
                case "w:ins", "w:smartTag", "w:customXml", "w:sdt", "w:sdtContent", "w:fldSimple":
                    var target = link
                    if n.name == "w:fldSimple", let i = n["w:instr"], let t = Self.hyperlinkTarget(i) { target = t }
                    out += pieces(n.children, link: target)
                default:
                    break
                }
            }
            return out
        }

        static func hyperlinkTarget(_ instr: String) -> String? {
            let t = instr.trimmingCharacters(in: .whitespaces)
            guard t.uppercased().hasPrefix("HYPERLINK") else { return nil }
            guard let first = t.firstIndex(of: "\""), let last = t.lastIndex(of: "\""), first < last else { return nil }
            let url = String(t[t.index(after: first)..<last])
            return url.isEmpty ? nil : url
        }

        mutating func run(_ r: XMLNode, link: String?) -> [Piece] {
            let rpr = r.first("w:rPr")
            func on(_ name: String) -> Bool {
                guard let e = rpr?.first(name) else { return false }
                let v = e["w:val"]?.lowercased()
                return v == nil || (v != "false" && v != "0" && v != "none")
            }
            let rStyle = (rpr?.first("w:rStyle")?["w:val"]).map { styles.name($0) } ?? ""
            let font = (rpr?.first("w:rFonts")?["w:ascii"] ?? rpr?.first("w:rFonts")?["w:hAnsi"] ?? "").lowercased()
            let mono = ["menlo", "courier", "consolas", "monaco", "sf mono", "source code", "fira code", "jetbrains mono"].contains { font.contains($0) }
            var base = Piece(text: "", bold: on("w:b"), italic: on("w:i"), strike: on("w:strike") || on("w:dstrike"),
                             highlight: on("w:highlight") || (rpr?.first("w:shd")?["w:fill"].map { !["auto", "ffffff", ""].contains($0.lowercased()) } ?? false && !mono),
                             code: mono || rStyle.contains("code") || rStyle.contains("代码"), link: link)
            if rStyle.contains("strong") { base.bold = true }
            if rStyle.contains("emphasis") { base.italic = true }
            var out: [Piece] = []
            func add(_ s: String) {
                var p = base
                p.text = s
                out.append(p)
            }
            for c in r.children {
                switch c.name {
                case "w:t": add(c.text)
                case "w:tab": add("\t")
                case "w:br", "w:cr":
                    if c["w:type"] == "page" || c["w:type"] == "column" { continue }
                    add("\n")
                case "w:noBreakHyphen": add("-")
                case "w:sym": add(c["w:char"].flatMap { UInt32($0, radix: 16) }.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? "")
                case "w:footnoteReference":
                    guard let id = c["w:id"] else { continue }
                    if !footnoteOrder.contains(id) { footnoteOrder.append(id) }
                    let n = (footnoteOrder.firstIndex(of: id) ?? 0) + 1
                    out.append(Piece(text: "[^\(n)]", raw: true))
                case "w:drawing", "w:pict", "mc:AlternateContent", "w:object":
                    for blip in c.all("a:blip") + c.all("v:imagedata") {
                        guard let id = blip["r:embed"] ?? blip["r:id"], let target = rels[id]?.target else { continue }
                        let path = target.hasPrefix("/") ? String(target.dropFirst()) : "word/" + target
                        guard let data = files[path] else { continue }
                        let token = ImportedSheet.Image.token(imageOffset + images.count + 1)
                        images.append(ImportedSheet.Image(token: token, data: data, ext: (path as NSString).pathExtension))
                        out.append(Piece(text: "![](\(token))", raw: true))
                        break
                    }
                default:
                    break
                }
            }
            return out
        }

        /// 一段的小块拼成 Markdown：相邻同格式的并起来；标记里不留头尾空白（`** 字**` 不算粗体）
        func render(_ pieces: [Piece]) -> String {
            var merged: [Piece] = []
            for p in pieces where !p.text.isEmpty {
                if let last = merged.last, last.sameStyle(p), !p.raw {
                    merged[merged.count - 1].text += p.text
                } else {
                    merged.append(p)
                }
            }
            var s = ""
            for p in merged {
                if p.raw { s += p.text; continue }
                let core = p.text.trimmingCharacters(in: .whitespaces)
                guard !core.isEmpty else { s += p.text; continue }
                let lead = p.text.prefix { $0 == " " || $0 == "\t" || $0 == "　" }
                let trail = String(p.text.reversed().prefix { $0 == " " || $0 == "\t" || $0 == "　" }.reversed())
                var t = p.code ? "`\(core)`" : core
                if !p.code {
                    if p.highlight { t = "==\(t)==" }
                    if p.strike { t = "~~\(t)~~" }
                    if p.italic { t = "*\(t)*" }
                    if p.bold { t = "**\(t)**" }
                }
                if let link = p.link { t = "[\(t)](\(link.replacingOccurrences(of: " ", with: "%20")))" }
                s += lead + t + trail
            }
            return s
        }

        /// 拼成整篇：一段一行；代码块连着的几段包进 ```；表格、代码块前后空一行
        func output() -> String {
            var out: [String] = []
            var i = 0
            func blankBefore() { if let last = out.last, !last.isEmpty { out.append("") } }
            while i < lines.count {
                let line = lines[i]
                switch line.kind {
                case .code:
                    var code: [String] = []
                    while i < lines.count, lines[i].kind == .code {
                        code.append(lines[i].text)
                        i += 1
                    }
                    blankBefore()
                    out.append("```")
                    out.append(contentsOf: code)
                    out.append("```")
                    out.append("")
                    continue
                case .table:
                    blankBefore()
                    out.append(line.text)
                    out.append("")
                case .text:
                    // 空段落最多留一个空行
                    if line.text.isEmpty {
                        if let last = out.last, !last.isEmpty { out.append("") }
                    } else {
                        out.append(line.text)
                    }
                }
                i += 1
            }
            while out.first?.isEmpty == true { out.removeFirst() }
            while out.last?.isEmpty == true { out.removeLast() }
            return out.joined(separator: "\n")
        }
    }
}

// MARK: - 很小的 XML 树（XMLParser 读成节点，名字带前缀，如 w:p）

final class XMLNode {
    let name: String
    let attributes: [String: String]
    var children: [XMLNode] = []
    private var chunks: [String] = []
    var text: String { chunks.joined() }

    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    subscript(_ key: String) -> String? { attributes[key] }

    func first(_ name: String) -> XMLNode? {
        for c in children {
            if c.name == name { return c }
            if let hit = c.first(name) { return hit }
        }
        return nil
    }

    func all(_ name: String) -> [XMLNode] {
        var out: [XMLNode] = []
        for c in children {
            if c.name == name { out.append(c) }
            out += c.all(name)
        }
        return out
    }

    static func parse(_ data: Data) -> XMLNode? {
        let delegate = Builder()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        guard parser.parse() else { return nil }
        return delegate.root
    }

    private final class Builder: NSObject, XMLParserDelegate {
        var root: XMLNode?
        var stack: [XMLNode] = []

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            let node = XMLNode(name: name, attributes: attributes)
            if let parent = stack.last { parent.children.append(node) } else { root = node }
            stack.append(node)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            stack.removeLast()
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            stack.last?.chunks.append(string)
        }

        func parser(_ parser: XMLParser, foundCDATA data: Data) {
            stack.last?.chunks.append(String(decoding: data, as: UTF8.self))
        }
    }
}
