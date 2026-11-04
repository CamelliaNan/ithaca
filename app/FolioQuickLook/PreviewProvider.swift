import FolioKit
#if os(macOS)
import QuickLookUI
#else
import QuickLook
#endif
import UniformTypeIdentifiers

/// Quick Look 预览（Ulysses §8.3）：「文件」App、访达、Spotlight 里预览 Folio 的文稿（.md、TextBundle、TextPack），按导出样式「简洁」排好。
/// 手机「文件」App 里单独的 .md 系统还是用它自己的纯文本预览（模拟器实测），TextBundle / TextPack 用这个。
final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let url = request.fileURL
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let html = try PreviewHTML.html(for: url)
        return QLPreviewReply(dataOfContentType: .html, contentSize: CGSize(width: 800, height: 1000)) { _ in
            Data(html.utf8)
        }
    }
}
