import Foundation
import Testing
import CoreGraphics
import CoreText
@testable import FolioKit

@Suite("网页") struct HTMLPagesTests {
    @Test func 标题用title_摘要是正文_去掉样式脚本() {
        let html = """
        <!doctype html><html><head><meta charset="utf-8"><title>第二季度 &amp; 复盘</title>
        <style>body{color:red}</style><script>var x = "<p>不算</p>";</script></head>
        <body><h1>第二季度 &amp; 复盘</h1><p>这一季我们做了三件事。</p><!-- 注释 --><p>第一件：上线。</p></body></html>
        """
        let p = HTMLPages.preview(of: html, fallbackTitle: "文件名")
        #expect(p.title == "第二季度 & 复盘")
        #expect(p.excerpt == "这一季我们做了三件事。 第一件：上线。")
    }

    @Test func 截在半个标签里_那半截不进摘要() {
        let cut = #"<body><h1>生态</h1><p>这是第一段正文</p><figure><img src="data:image/png;base64,iVBORw0KGgoAAAA"#
        #expect(HTMLPages.preview(of: cut, fallbackTitle: "f").excerpt == "这是第一段正文")
    }

    @Test func 没有title用h1_都没有用文件名() {
        #expect(HTMLPages.preview(of: "<body><h1>大标题</h1>正文</body>", fallbackTitle: "f").title == "大标题")
        #expect(HTMLPages.preview(of: "<body><p>只有正文</p></body>", fallbackTitle: "报告").title == "报告")
    }

    @Test func 组里的网页_只看这一层_按名字排() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("子"), withIntermediateDirectories: true)
        for name in ["b.html", "a.HTM", "c.md", "子/d.html"] {
            try Data("<p>x</p>".utf8).write(to: dir.appendingPathComponent(name))
        }
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(HTMLPages.entries(inFolder: dir).map(\.url.lastPathComponent) == ["a.HTM", "b.html"])
        #expect(HTMLPages.isPage(dir.appendingPathComponent("x.htm")))
        #expect(!HTMLPages.isPage(dir.appendingPathComponent("x.md")))
    }

    @Test func 同名的两版互相认得() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for name in ["汇报.md", "汇报.html", "单独.md", "只有网页.htm"] {
            try Data("x".utf8).write(to: dir.appendingPathComponent(name))
        }
        #expect(HTMLPages.twin(of: dir.appendingPathComponent("汇报.md"))?.lastPathComponent == "汇报.html")
        #expect(HTMLPages.twin(of: dir.appendingPathComponent("汇报.html"))?.lastPathComponent == "汇报.md")
        #expect(HTMLPages.twin(of: dir.appendingPathComponent("单独.md")) == nil)
        #expect(HTMLPages.twin(of: dir.appendingPathComponent("只有网页.htm")) == nil)
    }

    @Test func 组里的网页和PDF一起列出来_按名字排() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for name in ["b.html", "a.PDF", "c.md", "d.txt"] {
            try Data("x".utf8).write(to: dir.appendingPathComponent(name))
        }
        #expect(ViewOnlyFiles.entries(inFolder: dir).map(\.url.lastPathComponent) == ["a.PDF", "b.html"])
        #expect(HTMLPages.entries(inFolder: dir).map(\.url.lastPathComponent) == ["b.html"])
        #expect(ViewOnlyFiles.kind(of: dir.appendingPathComponent("x.pdf")) == .pdf)
        #expect(ViewOnlyFiles.kind(of: dir.appendingPathComponent("x.md")) == nil)
    }

    @Test func PDF的标题用文件名_摘要是页数和第一页的字() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-季度汇报.pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        for line in ["Quarterly review: three things 奔 图 文 景", "Page two"] {
            context.beginPDFPage(nil)
            let attributed = NSAttributedString(string: line, attributes: [.init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 18, nil)])
            context.textPosition = CGPoint(x: 72, y: 760)
            CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
            context.endPDFPage()
        }
        context.closePDF()
        let preview = PDFFiles.preview(of: url)
        #expect(preview.title.hasSuffix("季度汇报"))
        #expect(preview.excerpt == "2 页 · Quarterly review: three things 奔图文景")
    }
}
