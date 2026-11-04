import Foundation
import UniformTypeIdentifiers

/// 导进来的一篇（还没存进文稿库）：正文（Markdown）、图片（正文里先用占位记号，存的时候换成 assets/ 里的路径）、关键词、日期。
public struct ImportedSheet: Equatable, Sendable {
    public struct Image: Equatable, Sendable {
        public var token: String
        public var data: Data
        public var ext: String

        public init(token: String, data: Data, ext: String) {
            self.token = token
            self.data = data
            self.ext = ext
        }

        /// 结尾带「-end」：不然换第 1 张时会把第 10–19 张的记号也换掉一截
        static func token(_ n: Int) -> String { "folio-import-image-\(n)-end" }
    }

    public var text: String
    public var images: [Image]
    public var keywords: [String] = []
    public var created: Date?
    public var modified: Date?

    public init(text: String, images: [Image] = [], keywords: [String] = [], created: Date? = nil, modified: Date? = nil) {
        self.text = text
        self.images = images
        self.keywords = keywords
        self.created = created
        self.modified = modified
    }
}

/// 导入（Ulysses §8.4）：.md / .txt、Word（.docx）、网页（.html）、RTF、TextBundle / TextPack。
/// 原文件不动，只读。网页里的网络图片不下载（不替用户往外发请求），只留字和链接。
public enum Importer {
    public enum Kind: Sendable {
        case text, docx, html, rtf, textBundle, textPack
    }

    public static let textBundleType = UTType("org.textbundle.package") ?? UTType(filenameExtension: "textbundle", conformingTo: .package) ?? .package
    public static let textPackType = UTType("org.textbundle.textpack") ?? UTType(filenameExtension: "textpack", conformingTo: .data) ?? .data
    public static let markdownType = UTType("net.daringfireball.markdown") ?? UTType(filenameExtension: "md") ?? .plainText
    public static let docxType = UTType("org.openxmlformats.wordprocessingml.document") ?? UTType(filenameExtension: "docx") ?? .data

    /// 文件选择器里能选的
    public static var contentTypes: [UTType] {
        [.plainText, markdownType, docxType, .html, .rtf, textBundleType, textPackType]
    }

    public static func kind(of url: URL) -> Kind? {
        switch url.pathExtension.lowercased() {
        case "md", "markdown", "mdown", "mkd", "txt", "text": .text
        case "docx": .docx
        case "html", "htm", "xhtml": .html
        case "rtf": .rtf
        case "textbundle": .textBundle
        case "textpack": .textPack
        default: nil
        }
    }

    /// 读一个文件。网页、RTF 要在主线程转（系统用 WebKit / 文本系统），会自己跳过去。
    public static func read(_ url: URL) async throws -> ImportedSheet {
        guard let kind = kind(of: url) else { throw CocoaError(.fileReadUnsupportedScheme) }
        var sheet: ImportedSheet
        switch kind {
        case .text:
            sheet = ImportedSheet(text: decode(try CoordinatedText.data(url)))
        case .docx:
            sheet = try DocxReader.read(try CoordinatedText.data(url))
        case .html:
            let html = decode(try CoordinatedText.data(url))
            sheet = await MainActor.run { ImportedSheet(text: markdown(html: html)) }
        case .rtf:
            let data = try CoordinatedText.data(url)
            sheet = await MainActor.run {
                ImportedSheet(text: tidyLists(RichTextConverter.attributed(rtf: data).map(RichTextConverter.markdown(from:)) ?? ""))
            }
        case .textBundle:
            sheet = try textBundle(at: url)
        case .textPack:
            sheet = try textPack(try CoordinatedText.data(url))
        }
        // 日期：文件里没有就用原文件的
        let v = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        if sheet.created == nil { sheet.created = v?.creationDate }
        if sheet.modified == nil { sheet.modified = v?.contentModificationDate }
        return sheet
    }

    /// 不用主线程就读得了的几种（Quick Look 预览用）：.md / .txt、Word、TextBundle、TextPack。别的返回 nil。
    public static func readDirectly(_ url: URL) throws -> ImportedSheet? {
        switch kind(of: url) {
        case .text: ImportedSheet(text: decode(try CoordinatedText.data(url)))
        case .docx: try DocxReader.read(try CoordinatedText.data(url))
        case .textBundle: try textBundle(at: url)
        case .textPack: try textPack(try CoordinatedText.data(url))
        default: nil
        }
    }

    // MARK: - 纯文本

    /// 文字的编码：UTF-8（含 BOM）、UTF-16（有 BOM）、GB18030（Windows 上的中文文件常是这个），都不是就按 Mac Roman。
    public static func decode(_ data: Data) -> String {
        if data.starts(with: [0xEF, 0xBB, 0xBF]), let s = String(data: data.dropFirst(3), encoding: .utf8) { return normalize(s) }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let s = String(data: data, encoding: .utf16) { return normalize(s) }
        if let s = String(data: data, encoding: .utf8) { return normalize(s) }
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let s = String(data: data, encoding: gb) { return normalize(s) }
        return normalize(String(decoding: data, as: UTF8.self))
    }

    /// Windows 的换行换成 \n
    static func normalize(_ s: String) -> String {
        s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    // MARK: - 网页

    /// 网页 → Markdown：先转成带格式的字再转（和「粘贴为：从网页源码转换」同一条路）。
    /// 正文开头不是标题时，把 <title> 放在最前面当标题（开头已经有标题的不加，免得两个大标题）。
    @MainActor
    public static func markdown(html: String) -> String {
        var text = tidyLists(RichTextConverter.attributed(html: html).map(RichTextConverter.markdown(from:)) ?? "")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.hasPrefix("#"), let title = htmlTitle(html), !title.isEmpty {
            let first = SheetPreview(text: text).title
            if first != title { text = "# \(title)\n" + text }
        }
        return text
    }

    /// 列表前面的 Tab 缩进换成两个空格一级（和编辑器里 ⇥ 缩进一样）
    static func tidyLists(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let tabs = line.prefix { $0 == "\t" }.count
            guard tabs > 0 else { return String(line) }
            let rest = line.dropFirst(tabs)
            guard rest.hasPrefix("- ") || rest.hasPrefix("* ") || rest.hasPrefix("+ ") || rest.range(of: #"^\d+[.)] "#, options: .regularExpression) != nil else { return String(line) }
            return String(repeating: "  ", count: tabs) + rest
        }.joined(separator: "\n")
    }

    static func htmlTitle(_ html: String) -> String? {
        guard let open = html.range(of: "<title", options: .caseInsensitive),
              let gt = html.range(of: ">", range: open.upperBound..<html.endIndex),
              let close = html.range(of: "</title>", options: .caseInsensitive, range: gt.upperBound..<html.endIndex) else { return nil }
        let raw = String(html[gt.upperBound..<close.lowerBound])
        let decoded = raw.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
        return ShareComposer.cleanTitle(decoded)
    }

    // MARK: - TextBundle / TextPack

    /// TextBundle：一个文件夹，里面 text.md（或 text.markdown / text.txt）和 assets/。正文里指向 assets/ 的图片换成占位记号。
    static func textBundle(at url: URL) throws -> ImportedSheet {
        let items = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
        guard let textURL = items.first(where: { $0.deletingPathExtension().lastPathComponent.lowercased() == "text" && kind(of: $0) == .text }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let text = decode(try CoordinatedText.data(textURL))
        return withAssets(text) { path in
            let file = url.appendingPathComponent(path)
            return file.standardizedFileURL.path.hasPrefix(url.standardizedFileURL.path + "/") ? try? CoordinatedText.data(file) : nil
        }
    }

    /// TextPack：压缩过的 TextBundle（里面可能还套着一层 xxx.textbundle/）
    static func textPack(_ data: Data) throws -> ImportedSheet {
        let entries = try ZipReader.entries(data)
        let texts = entries.filter { e in
            let name = (e.path as NSString).lastPathComponent.lowercased()
            return !e.isDirectory && (name == "text.md" || name == "text.markdown" || name == "text.txt") && !e.path.contains("__MACOSX")
        }
        guard let main = texts.min(by: { $0.path.count < $1.path.count }) else { throw CocoaError(.fileReadCorruptFile) }
        let base = (main.path as NSString).deletingLastPathComponent
        var files: [String: Data] = [:]
        for e in entries where !e.isDirectory { files[e.path] = e.data }
        return withAssets(decode(main.data)) { path in files[base.isEmpty ? path : base + "/" + path] }
    }

    /// 正文里 `](assets/…)` 的图片 / 文件：读得到的换成占位记号，记进 images
    static func withAssets(_ text: String, data: (String) -> Data?) -> ImportedSheet {
        let pattern = try! NSRegularExpression(pattern: #"\]\((assets/[^)\s]+)\)"#)
        let ns = text as NSString
        var images: [ImportedSheet.Image] = []
        var tokens: [String: String] = [:]
        var result = ""
        var last = 0
        for m in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let r = m.range(at: 1)
            result += ns.substring(with: NSRange(location: last, length: r.location - last))
            let path = ns.substring(with: r)
            let decoded = path.removingPercentEncoding ?? path
            if let token = tokens[path] {
                result += token
            } else if let d = data(decoded) ?? data(path) {
                let token = ImportedSheet.Image.token(images.count + 1)
                images.append(.init(token: token, data: d, ext: (decoded as NSString).pathExtension))
                tokens[path] = token
                result += token
            } else {
                result += path
            }
            last = NSMaxRange(r)
        }
        result += ns.substring(from: last)
        return ImportedSheet(text: result, images: images)
    }
}

extension LibraryStore {
    /// 把导进来的一篇存进 folder：文件名跟着第一行走（第一行空着就用原文件名），图片存进旁边的 assets/，关键词记进 .folio.json，
    /// 创建 / 修改日期和原文件一样（Ulysses 也保留）。
    @discardableResult
    public func importSheet(_ sheet: ImportedSheet, into folder: URL, name: String) throws -> URL {
        var url = try createSheet(in: folder, text: sheet.text)
        let title = SheetPreview(text: sheet.text).title
        url = try renameSheetToTitle(url, title: title.isEmpty ? name : title)
        if !sheet.images.isEmpty {
            var text = sheet.text
            for image in sheet.images {
                let path = try ImageAssets.save(image.data, ext: image.ext, besides: url)
                text = text.replacingOccurrences(of: image.token, with: path)
            }
            try CoordinatedText.write(text, to: url)
        }
        if !sheet.keywords.isEmpty { try addKeywords(sheet.keywords, to: [url]) }
        var dates: [FileAttributeKey: Any] = [:]
        if let c = sheet.created { dates[.creationDate] = c }
        if let m = sheet.modified { dates[.modificationDate] = m }
        if !dates.isEmpty { try? FileManager.default.setAttributes(dates, ofItemAtPath: url.path) }
        return url
    }
}
