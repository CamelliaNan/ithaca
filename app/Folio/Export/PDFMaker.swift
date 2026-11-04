import CoreText
import FolioKit
import PDFKit

/// 按导出样式做 PDF：正文用 WebKit 排；有目录的话另排一份目录放在前面（页码要排完正文才知道，目录排两遍）；
/// 每页底下印页码；按标题加书签（预览的侧栏里能跳）；目录每一行点了跳到那一页。正文里的网址链接照样能点。
@MainActor
struct PDFMaker {
    var markdown: String
    var title: String
    var author: String
    var style: ExportStyle

    private var paper: CGSize { CGSize(width: style.paper.size.width, height: style.paper.size.height) }
    private var margin: CGFloat { CGFloat(style.margin * 72 / 25.4) }

    func make() async throws -> Data {
        var bodyStyle = style
        bodyStyle.tableOfContents = false
        let bodyHTML = ExportService.embedImages(MarkdownExport.htmlDocument(markdown, title: title, style: bodyStyle, media: .print))
        let bodyData = try await ExportService.pdf(fromHTML: bodyHTML, paper: paper, margin: margin)
        guard let body = PDFDocument(data: bodyData), body.pageCount > 0 else { return bodyData }

        let headings = ExportDocument.parse(markdown).headings
        let bodyStrings = (0..<body.pageCount).map { body.page(at: $0)?.string ?? "" }
        let located = PDFHeadingLocator.locate(headings.map(\.text), in: bodyStrings)

        // 目录：先排一遍看占几页，填上页码再排一遍（页码位置先留了两个数字宽，页数不会变）
        var toc: PDFDocument?
        let tocIndexes = headings.indices.filter { headings[$0].level <= style.tocDepth }
        if style.tableOfContents, !tocIndexes.isEmpty {
            let draft = try await renderTOC(pages: nil)
            let count = max(1, draft?.pageCount ?? 1)
            let numbers = tocIndexes.map { (located[$0]?.page ?? 0) + count + 1 }
            toc = try await renderTOC(pages: numbers)
        }
        let tocCount = toc?.pageCount ?? 0
        let pages = (0..<tocCount).compactMap { toc?.page(at: $0) } + (0..<body.pageCount).compactMap { body.page(at: $0) }
        guard let out = stamp(pages) else { return bodyData }

        // 书签：三级以内的标题，按级数套起来
        let root = PDFOutline()
        var stack: [(level: Int, item: PDFOutline)] = [(0, root)]
        for (k, h) in headings.enumerated() where h.level <= 3 {
            guard let at = located[k], let dest = destination(in: out, bodyPage: body.page(at: at.page), index: tocCount + at.page,
                                                               offset: at.offset, length: (h.text as NSString).length) else { continue }
            let item = PDFOutline()
            item.label = h.text
            item.destination = dest
            while stack.count > 1, stack[stack.count - 1].level >= h.level { stack.removeLast() }
            let parent = stack[stack.count - 1].item
            parent.insertChild(item, at: parent.numberOfChildren)
            stack.append((h.level, item))
        }
        if root.numberOfChildren > 0 { out.outlineRoot = root }

        // 目录每一行：点了跳到那一页
        if let toc {
            let tocStrings = (0..<toc.pageCount).map { toc.page(at: $0)?.string ?? "" }
            let rows = PDFHeadingLocator.locate(tocIndexes.map { headings[$0].text }, in: tocStrings)
            for (k, row) in rows.enumerated() {
                guard let row, let at = located[tocIndexes[k]], let tocPage = toc.page(at: row.page), let target = out.page(at: row.page),
                      let sel = tocPage.selection(for: NSRange(location: row.offset, length: (headings[tocIndexes[k]].text as NSString).length)),
                      let dest = destination(in: out, bodyPage: body.page(at: at.page), index: tocCount + at.page,
                                             offset: at.offset, length: (headings[tocIndexes[k]].text as NSString).length) else { continue }
                let line = sel.bounds(for: tocPage)
                let rect = CGRect(x: margin, y: line.minY - 2, width: paper.width - 2 * margin, height: line.height + 4)
                let link = PDFAnnotation(bounds: rect, forType: .link, withProperties: nil)
                link.destination = dest
                let border = PDFBorder()
                border.lineWidth = 0
                link.border = border
                target.addAnnotation(link)
            }
        }
        return out.dataRepresentation() ?? bodyData
    }

    /// 只排目录那几页。
    private func renderTOC(pages: [Int]?) async throws -> PDFDocument? {
        let html = MarkdownExport.tocDocument(markdown, title: title, style: style, pages: pages)
        return PDFDocument(data: try await ExportService.pdf(fromHTML: html, paper: paper, margin: margin))
    }

    /// 某个标题在合好的 PDF 里的位置（那一行的上边）。
    private func destination(in doc: PDFDocument, bodyPage: PDFPage?, index: Int, offset: Int, length: Int) -> PDFDestination? {
        guard let page = doc.page(at: index) else { return nil }
        var y = page.bounds(for: .mediaBox).maxY
        if let bodyPage, let sel = bodyPage.selection(for: NSRange(location: offset, length: max(1, length))) {
            y = min(y, sel.bounds(for: bodyPage).maxY + 12)
        }
        return PDFDestination(page: page, at: CGPoint(x: 0, y: y))
    }

    /// 把几页画进一份新的 PDF，底下印页码；原来的网址链接搬过去。
    private func stamp(_ pages: [PDFPage]) -> PDFDocument? {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: paper)
        var info: [CFString: Any] = [kCGPDFContextTitle: title, kCGPDFContextCreator: "Ithaca"]
        if !author.isEmpty { info[kCGPDFContextAuthor] = author }
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, info as CFDictionary) else { return nil }
        for (i, page) in pages.enumerated() {
            var media = page.bounds(for: .mediaBox)
            ctx.beginPage(mediaBox: &media)
            if let ref = page.pageRef { ctx.drawPDFPage(ref) }
            if style.pageNumbers { drawNumber(i + 1, in: ctx, box: media) }
            ctx.endPage()
        }
        ctx.closePDF()
        guard let out = PDFDocument(data: data as Data) else { return nil }
        // 页内跳转（脚注）原来指着旧文件的页，换成新文件里同一页
        func moved(_ dest: PDFDestination?) -> PDFDestination? {
            guard let dest, let old = dest.page, let i = pages.firstIndex(where: { $0 === old }), let page = out.page(at: i) else { return nil }
            return PDFDestination(page: page, at: dest.point)
        }
        for (i, page) in pages.enumerated() {
            guard let target = out.page(at: i) else { continue }
            for a in page.annotations where a.type == "Link" {
                let link = PDFAnnotation(bounds: a.bounds, forType: .link, withProperties: nil)
                if let goTo = a.action as? PDFActionGoTo {
                    guard let dest = moved(goTo.destination) else { continue }
                    link.destination = dest
                } else if let dest = a.destination, dest.page != nil {
                    guard let dest = moved(dest) else { continue }
                    link.destination = dest
                } else {
                    link.url = a.url
                    link.action = a.action
                }
                let border = PDFBorder()
                border.lineWidth = 0
                link.border = border
                target.addAnnotation(link)
            }
        }
        return out
    }

    private func drawNumber(_ n: Int, in ctx: CGContext, box: CGRect) {
        let font = CTFontCreateWithName((style.font == .serif ? "Times New Roman" : "Helvetica Neue") as CFString, 9, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.4, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\(n)", attributes: attrs))
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        ctx.saveGState()
        ctx.textPosition = CGPoint(x: box.midX - width / 2, y: box.minY + margin * 0.45)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}
