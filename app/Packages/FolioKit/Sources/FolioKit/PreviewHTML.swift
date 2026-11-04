import Foundation
import UniformTypeIdentifiers

/// Quick Look 预览（Ulysses §8.3）：「文件」App、访达、Spotlight 里看 Folio 的文稿时，按导出样式「简洁」排成网页。
/// 图片内嵌进去（TextBundle / TextPack 里的一定有；单独的 .md 旁边 assets/ 里的，读得到才有——预览扩展不一定能读旁边的文件）。
public enum PreviewHTML {
    public static func html(for url: URL) throws -> String {
        guard var sheet = try Importer.readDirectly(url) else { throw CocoaError(.fileReadUnsupportedScheme) }
        for image in sheet.images {
            sheet.text = sheet.text.replacingOccurrences(of: image.token, with: dataURI(image.data, ext: image.ext))
        }
        var md = sheet.text
        if Importer.kind(of: url) == .text {
            md = embedLocalImages(MarkdownExport.absolutizeImages(md, base: url.deletingLastPathComponent()))
        }
        var style = ExportStyle.plain
        style.tableOfContents = false
        let title = url.deletingPathExtension().lastPathComponent
        let html = MarkdownExport.htmlDocument(md, title: title, style: style, media: .screen)
        return html.replacingOccurrences(of: "</head>", with: darkCSS + "</head>")
    }

    /// 深色模式下也是深底浅字（导出的网页只有浅色）
    static let darkCSS = """
    <style>
    @media (prefers-color-scheme: dark) {
      html, body { background: #1e1e1f !important; color: #e4e4e6 !important; }
      a { color: #7ab8ff !important; }
      blockquote { color: #b5b5b8 !important; border-color: #4a4a4d !important; }
      code, pre { background: #2c2c2e !important; color: #e4e4e6 !important; }
      th, td { border-color: #4a4a4d !important; }
      hr { border-color: #4a4a4d !important; }
    }
    </style>
    """

    static func dataURI(_ data: Data, ext: String) -> String {
        let type = UTType(filenameExtension: ext)?.preferredMIMEType ?? "image/png"
        return "data:\(type);base64,\(data.base64EncodedString())"
    }

    /// file:// 的图片读得到就换成内嵌的
    static func embedLocalImages(_ md: String) -> String {
        let ns = md as NSString
        var out = md
        for m in MarkdownExport.imageLink.matches(in: md, range: NSRange(location: 0, length: ns.length)).reversed() {
            let src = ns.substring(with: m.range(at: 2))
            guard src.hasPrefix("file://"), let url = URL(string: src), let data = try? Data(contentsOf: url) else { continue }
            out = (out as NSString).replacingCharacters(in: m.range(at: 2), with: dataURI(data, ext: url.pathExtension))
        }
        return out
    }
}
