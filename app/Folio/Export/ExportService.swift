import FolioKit
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum ExportFormat: String, CaseIterable, Identifiable, Codable {
    case pdf, docx, epub, html, richText, markdown, textBundle, textPack, plainText
    var id: String { rawValue }

    var title: String {
        switch self {
        case .pdf: "PDF"
        case .docx: "Word（DOCX）"
        case .epub: "电子书（ePub）"
        case .html: "网页（HTML）"
        case .richText: "富文本（RTF）"
        case .markdown: "Markdown"
        case .textBundle: "TextBundle（带图片）"
        case .textPack: "TextPack（带图片，压缩）"
        case .plainText: "纯文本"
        }
    }

    var contentType: UTType {
        switch self {
        case .pdf: .pdf
        case .docx: UTType("org.openxmlformats.wordprocessingml.document") ?? UTType(filenameExtension: "docx") ?? .data
        case .epub: .epub
        case .html: .html
        case .richText: .rtf
        case .markdown: UTType(filenameExtension: "md") ?? .plainText
        case .textBundle: Importer.textBundleType
        case .textPack: Importer.textPackType
        case .plainText: .plainText
        }
    }

    /// 按导出样式排版的格式（另外几种只是文字）
    var usesStyle: Bool { [.pdf, .docx, .epub, .html].contains(self) }
}

enum CopyFormat: CaseIterable, Identifiable {
    case markdown, html, plainText, richText
    var id: Self { self }

    var title: String {
        switch self {
        case .markdown: "Markdown"
        case .html: "HTML"
        case .plainText: "纯文本"
        case .richText: "富文本（贴进 Word / Pages）"
        }
    }
}

/// 要存出去的文件（给 fileExporter 用）。
struct ExportFile: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    /// 不列全的话手机上存出来的文件没有扩展名（实测「全部」而不是「全部.pdf」）
    static var writableContentTypes: [UTType] { ExportFormat.allCases.map(\.contentType) + [.zip, .data] }
    var data: Data
    var contentType: UTType
    var name: String
    /// 存成一个文件夹（TextBundle）：相对路径 → 内容；有它就不用 data
    var files: [String: Data]?

    /// 带扩展名的文件名，给存文件面板当默认名。
    var filename: String {
        guard let ext = contentType.preferredFilenameExtension else { return name }
        return name + "." + ext
    }

    init(data: Data, contentType: UTType, name: String, files: [String: Data]? = nil) {
        self.data = data
        self.contentType = contentType
        self.name = name
        self.files = files
    }

    init(configuration: ReadConfiguration) throws { throw CocoaError(.featureUnsupported) }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        guard let files else { return FileWrapper(regularFileWithContents: data) }
        return Self.folder(files)
    }

    /// 相对路径（assets/a.png）→ 一层层的文件夹
    static func folder(_ files: [String: Data]) -> FileWrapper {
        var top: [String: Data] = [:]
        var subs: [String: [String: Data]] = [:]
        for (path, data) in files {
            let parts = path.split(separator: "/", maxSplits: 1).map(String.init)
            if parts.count == 2 { subs[parts[0], default: [:]][parts[1]] = data } else { top[path] = data }
        }
        var children = top.mapValues { FileWrapper(regularFileWithContents: $0) }
        for (name, inner) in subs { children[name] = folder(inner) }
        return FileWrapper(directoryWithFileWrappers: children)
    }

    /// 写到磁盘（调试导出用）
    func write(to url: URL) throws {
        if let files {
            try? FileManager.default.removeItem(at: url)
            try Self.folder(files).write(to: url, options: .atomic, originalContentsURL: nil)
        } else {
            try data.write(to: url)
        }
    }
}

/// 导出 / 复制：几篇按顺序合成一份（素材排除），转成要的格式。
@MainActor
enum ExportService {
    /// 有文稿读不出来（比如还没从 iCloud 下载下来）。宁可整个不导，也不悄悄少一篇。
    struct UnreadableSheets: LocalizedError {
        var names: [String]
        var errorDescription: String? {
            "这几篇读不出来：\(names.joined(separator: "、"))。可能还没从 iCloud 下载完，等一下再试。"
        }
    }

    /// 合成后的 Markdown（图片路径已换成绝对路径）。
    static func combinedMarkdown(_ urls: [URL], library: LibraryCore, separator: String = "----") throws -> String {
        var sheets: [(text: String, material: Bool)] = []
        var unreadable: [String] = []
        for url in urls {
            guard let text = try? CoordinatedText.read(url) else {
                unreadable.append(url.deletingPathExtension().lastPathComponent)
                continue
            }
            let abs = MarkdownExport.absolutizeImages(text, base: url.deletingLastPathComponent())
            sheets.append((abs, library.isManaged(url) && library.meta(for: url).material && urls.count > 1))
        }
        if !unreadable.isEmpty { throw UnreadableSheets(names: unreadable) }
        return MarkdownExport.combine(sheets, separator: separator)
    }

    static func copy(_ format: CopyFormat, urls: [URL], library: LibraryCore) throws {
        copy(format, markdown: try combinedMarkdown(urls, library: library))
    }

    /// 把一段 Markdown（图片已是绝对路径）按这种方式放到剪贴板。
    static func copy(_ format: CopyFormat, markdown md: String) {
        let html = embedImages(MarkdownExport.htmlBody(md))
        let plain = MarkdownExport.plainText(md)
        #if os(macOS)
        let pb = NSPasteboard.general
        pb.clearContents()
        switch format {
        case .markdown: pb.setString(md, forType: .string)
        case .html: pb.setString(html, forType: .string)
        case .plainText: pb.setString(plain, forType: .string)
        case .richText:
            pb.declareTypes([.rtf, .html, .string], owner: nil)
            if let rtf = rtfData(fromHTML: html) { pb.setData(rtf, forType: .rtf) }
            pb.setString(html, forType: .html)
            pb.setString(plain, forType: .string)
        }
        #else
        let pb = UIPasteboard.general
        switch format {
        case .markdown: pb.string = md
        case .html: pb.string = html
        case .plainText: pb.string = plain
        case .richText:
            var item: [String: Any] = [UTType.html.identifier: html, UTType.plainText.identifier: plain]
            if let rtf = rtfData(fromHTML: html) { item[UTType.rtf.identifier] = rtf }
            pb.setItems([item])
        }
        #endif
    }

    /// 导出成一个文件。多篇按顺序合成一份（素材排除）；排版的格式篇与篇之间按样式分页 / 画线 / 空行。
    static func file(_ format: ExportFormat, urls: [URL], title: String, style: ExportStyle, author: String = "",
                     library: LibraryCore) async throws -> ExportFile {
        let separator = format.usesStyle || format == .richText ? MarkdownExport.sheetBreakMarker : "----"
        let md = try combinedMarkdown(urls, library: library, separator: separator)
        let name = title.isEmpty ? "导出" : title
        if format == .textBundle {
            return ExportFile(data: Data(), contentType: format.contentType, name: name,
                              files: TextBundleWriter.files(markdown: md.replacingOccurrences(of: MarkdownExport.sheetBreakMarker, with: "----")))
        }
        return ExportFile(data: try await data(format, markdown: md, title: name, style: style, author: author), contentType: format.contentType, name: name)
    }

    static func data(_ format: ExportFormat, markdown md: String, title: String, style: ExportStyle, author: String) async throws -> Data {
        switch format {
        case .markdown:
            return Data(md.replacingOccurrences(of: MarkdownExport.sheetBreakMarker, with: "----").utf8)
        case .plainText:
            return Data(MarkdownExport.plainText(md).utf8)
        case .textBundle, .textPack:
            // 一个文件放不下文件夹：TextBundle 这里也给压缩的（存成文件夹走 file(…) 的 files）
            return TextBundleWriter.textPack(markdown: md.replacingOccurrences(of: MarkdownExport.sheetBreakMarker, with: "----"), name: title)
        case .html:
            return Data(embedImages(MarkdownExport.htmlDocument(md, title: title, style: style, media: .screen)).utf8)
        case .richText:
            return rtfData(fromHTML: embedImages(MarkdownExport.htmlDocument(md, title: title, style: style, media: .screen))) ?? Data()
        case .docx:
            return DocxWriter(style: style, title: title, author: author,
                              renderMath: { MathCache.exportImage(latex: $0, display: $1, fontSize: style.fontSize) })
                .data(markdown: md)
        case .epub:
            return EpubWriter(style: style, title: title, author: author,
                              renderMath: { MathCache.exportImage(latex: $0, display: $1, fontSize: 16) },
                              identifier: bookIdentifier(title))
                .data(markdown: md)
        case .pdf:
            return try await PDFMaker(markdown: md, title: title, author: author, style: style).make()
        }
    }

    /// 同一个标题的书每次导出用同一个编号（阅读器认得是同一本的新版本）。
    static func bookIdentifier(_ title: String) -> String {
        let hash = title.utf8.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1)) &* 1099511628211 }
        return "urn:folio:\(String(hash, radix: 16))"
    }

    // MARK: - 图片嵌进去

    private static let fileImage = try! NSRegularExpression(pattern: #"src="(file://[^"]+)""#)

    /// 本地图片直接嵌进 HTML（单独一份 HTML / PDF 才看得到图）。
    static func embedImages(_ html: String) -> String {
        let ns = html as NSString
        var out = html
        for m in fileImage.matches(in: html, range: NSRange(location: 0, length: ns.length)).reversed() {
            let src = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: "&amp;", with: "&")
            guard let url = URL(string: src), let data = try? Data(contentsOf: url) else { continue }
            let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "image/png"
            // 转富文本 / PDF 时 CSS 的 max-width 不管用，宽图直接写死宽度，不然出页面被裁
            var size = ""
            if let w = imageWidth(data), w > maxImageWidth { size = #" width="\#(Int(maxImageWidth))""# }
            out = (out as NSString).replacingCharacters(in: m.range, with: #"src="data:\#(type);base64,\#(data.base64EncodedString())"\#(size)"#)
        }
        return out
    }

    /// A4 减去两边页边距的正文宽度（点）。
    static let maxImageWidth: CGFloat = 595 - 56 * 2

    static func imageWidth(_ data: Data) -> CGFloat? {
        #if os(macOS)
        guard let rep = NSBitmapImageRep(data: data) else { return NSImage(data: data)?.size.width }
        return CGFloat(rep.pixelsWide) / max(1, CGFloat(rep.pixelsWide) / max(1, rep.size.width))
        #else
        return UIImage(data: data)?.size.width
        #endif
    }

    // MARK: - 富文本 / PDF

    static func rtfData(fromHTML html: String) -> Data? {
        guard let attr = try? NSAttributedString(data: Data(html.utf8), options: [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue,
        ], documentAttributes: nil) else { return nil }
        return try? attr.data(from: NSRange(location: 0, length: attr.length),
                              documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    }

    /// 分页的 PDF。都用 WebKit 排（表格、表情、列表、引用线都对）：Mac 用 WKWebView 打印，手机用打印渲染器。
    static func pdf(fromHTML html: String, paper: CGSize = CGSize(width: 595, height: 842), margin: CGFloat = 56) async throws -> Data {
        let page = CGRect(origin: .zero, size: paper)
        #if os(macOS)
        let printer = WebPDFPrinter()
        return try await printer.pdf(html: html, paper: page.size, margin: margin)
        #else
        let formatter = UIMarkupTextPrintFormatter(markupText: html)
        let renderer = UIPrintPageRenderer()
        renderer.addPrintFormatter(formatter, startingAtPageAt: 0)
        renderer.setValue(page, forKey: "paperRect")
        renderer.setValue(page.insetBy(dx: margin, dy: margin), forKey: "printableRect")
        return UIGraphicsPDFRenderer(bounds: page).pdfData { ctx in
            for i in 0..<max(renderer.numberOfPages, 1) {
                ctx.beginPage()
                renderer.drawPage(at: i, in: ctx.pdfContextBounds)
            }
        }
        #endif
    }
}

#if os(macOS)
import WebKit

/// Mac：离屏的 WKWebView 载入 HTML，载完用系统打印存成 PDF（分页、CSS 都对）。
@MainActor
final class WebPDFPrinter: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var window: NSWindow?
    private var loaded: CheckedContinuation<Void, Error>?

    func pdf(html: String, paper: CGSize, margin: CGFloat) async throws -> Data {
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: paper.width, height: paper.height))
        web.navigationDelegate = self
        // 打印要求视图在窗口里：放进一个不显示的窗口
        let win = NSWindow(contentRect: web.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = web
        webView = web
        window = win
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            loaded = c
            web.loadHTMLString(html, baseURL: nil)
            // 万一网页进程起不来，别一直等
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                self?.loaded?.resume(throwing: CocoaError(.fileReadUnknown))
                self?.loaded = nil
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("folio-\(UUID().uuidString).pdf")
        let info = NSPrintInfo()
        info.paperSize = paper
        info.topMargin = margin; info.bottomMargin = margin; info.leftMargin = margin; info.rightMargin = margin
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        let op = web.printOperation(with: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        op.view?.frame = web.bounds
        // 不能用 op.run()：它同步占住主线程，WKWebView 打印要和网页进程来回通信，会死锁（实测卡死）
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            printed = c
            op.runModal(for: win, delegate: self, didRun: #selector(printOperationDidRun(_:success:contextInfo:)), contextInfo: nil)
        }
        defer {
            try? FileManager.default.removeItem(at: url)
            webView = nil
            window = nil
        }
        return try Data(contentsOf: url)
    }

    private var printed: CheckedContinuation<Void, Error>?

    /// 打印完在打印操作自己的线程上回调（实测），切回主线程再继续。
    @objc nonisolated func printOperationDidRun(_ op: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        Task { @MainActor in
            if success { self.printed?.resume() } else { self.printed?.resume(throwing: CocoaError(.fileWriteUnknown)) }
            self.printed = nil
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated {
            loaded?.resume()
            loaded = nil
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated {
            loaded?.resume(throwing: error)
            loaded = nil
        }
    }
}
#endif
