import Foundation
import PDFKit

/// PDF（把工作文件夹当文件管理时 PDF 要看得到）：只看，和网页一样接在组里文稿的后面
public enum PDFFiles {
    public static func isPDF(_ url: URL) -> Bool { url.pathExtension.lowercased() == "pdf" }

    /// 列表里那一行：标题用文件名（PDF 里记的标题常是「Microsoft Word - xxx.docx」这种），
    /// 摘要是「12 页 · 」加第一页开头的字（第一页没字就往后找两页）
    public static func preview(of url: URL) -> SheetPreview {
        let title = url.deletingPathExtension().lastPathComponent
        guard let document = PDFDocument(url: url) else { return SheetPreview(title: title, excerpt: "") }
        if document.isLocked { return SheetPreview(title: title, excerpt: "\(document.pageCount) 页 · 有密码") }
        var text = ""
        for i in 0..<min(document.pageCount, 3) {
            text = (document.page(at: i)?.string ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !text.isEmpty { break }
        }
        // 有的 PDF 抽出来汉字之间夹着空格（「奔 图 文 景」）：去掉
        text = text.replacingOccurrences(of: #"(?<=\p{Han}) (?=\p{Han})"#, with: "", options: .regularExpression)
        let excerpt = "\(document.pageCount) 页" + (text.isEmpty ? "" : " · " + text)
        return SheetPreview(title: title, excerpt: String(excerpt.prefix(SheetPreview.excerptLimit)))
    }
}
