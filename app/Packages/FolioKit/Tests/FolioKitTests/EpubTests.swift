import Foundation
import Testing
@testable import FolioKit

@Suite("导出电子书（.epub）")
struct EpubTests {
    @Test func 包的结构对_每个文件都是合法XML() throws {
        let dir = try ExportTestKit.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let image = dir.appendingPathComponent("a.png")
        try ExportTestKit.png.write(to: image)
        let md = ExportTestKit.sample + "\n\n![图](\(image.absoluteString))\n\n" + MarkdownExport.sheetBreakMarker + "\n\n# 第二章\n\n## 一节\n\n下一篇[^1]。"
        let file = dir.appendingPathComponent("t.epub")
        let cover = ExportImage(data: ExportTestKit.png, ext: "png", width: 2, height: 1)
        try EpubWriter(style: .book, title: "雨夜 & 书", author: "Anna", cover: cover).data(markdown: md).write(to: file)

        #expect(try ExportTestKit.run("/usr/bin/unzip", ["-tq", file.path]).output.contains("No errors"))
        let out = dir.appendingPathComponent("x")
        #expect(try ExportTestKit.malformedParts(file, into: out).isEmpty)
        // mimetype 第一个、不压缩（阅读器靠开头这几个字认格式）
        let raw = try Data(contentsOf: file)
        #expect(String(decoding: raw[30..<38], as: UTF8.self) == "mimetype")
        #expect(String(decoding: raw[38..<58], as: UTF8.self) == "application/epub+zip")

        let opf = try String(contentsOf: out.appendingPathComponent("OEBPS/content.opf"), encoding: .utf8)
        #expect(opf.contains("<dc:title>雨夜 &amp; 书</dc:title>"))
        #expect(opf.contains(#"properties="cover-image""#))
        #expect(opf.contains(#"<itemref idref="c2"/>"#))
        #expect(opf.contains(#"href="images/image1.png""#))
        // 每篇一章
        let c1 = try String(contentsOf: out.appendingPathComponent("OEBPS/chapter1.xhtml"), encoding: .utf8)
        let c2 = try String(contentsOf: out.appendingPathComponent("OEBPS/chapter2.xhtml"), encoding: .utf8)
        #expect(c1.contains(#"<h1 id="h0">第一章 雨夜</h1>"#))
        #expect(c1.contains(#"<img src="images/image1.png" alt="图" />"#))
        #expect(c2.contains(#"<h1 id="h1">第二章</h1>"#) && c2.contains(#"<h2 id="h2">一节</h2>"#))
        // 脚注放在引用它的那一章末尾，阅读器能弹出来
        #expect(c1.contains(##"<a epub:type="noteref" href="#fn1">1</a>"##) && c1.contains(#"<aside epub:type="footnote" id="fn1">"#))
        #expect(c2.contains(#"<aside epub:type="footnote" id="fn1">"#))
        // 目录：书稿样式列一级标题
        let nav = try String(contentsOf: out.appendingPathComponent("OEBPS/nav.xhtml"), encoding: .utf8)
        #expect(nav.contains(##"<a href="chapter1.xhtml#h0">第一章 雨夜</a>"##) && nav.contains(##"<a href="chapter2.xhtml#h1">第二章</a>"##))
        #expect(!nav.contains("一节"))
    }

    @Test func 一篇里按一级标题分章() {
        let doc = ExportDocument.parse("前言一段\n\n# 第一章\n\n正文\n\n## 小节\n\n# 第二章\n\n正文")
        let chapters = EpubWriter.chapters(doc, bookTitle: "书")
        #expect(chapters.map(\.title) == ["书", "第一章", "第二章"])
        #expect(chapters.map(\.headingStart) == [0, 0, 2])
    }

    @Test func 公式给了排版就放进包里() throws {
        let dir = try ExportTestKit.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var w = EpubWriter(style: .plain, title: "t")
        w.renderMath = { _, _ in ExportImage(data: ExportTestKit.png, ext: "png", width: 20, height: 10, descent: 2) }
        let file = dir.appendingPathComponent("t.epub")
        try w.data(markdown: "面积 $\\pi r^2$，又是 $\\pi r^2$").write(to: file)
        let out = dir.appendingPathComponent("x")
        #expect(try ExportTestKit.malformedParts(file, into: out).isEmpty)
        let c1 = try String(contentsOf: out.appendingPathComponent("OEBPS/chapter1.xhtml"), encoding: .utf8)
        #expect(c1.contains(#"class="math" src="images/image1.png""#))
        // 同一个公式只放一份
        #expect(!FileManager.default.fileExists(atPath: out.appendingPathComponent("OEBPS/images/image2.png").path))
    }
}

@Suite("PDF 里找标题在第几页")
struct PDFHeadingLocatorTests {
    @Test func 按顺序找_折行也认得() {
        let pages = ["第一章 雨夜\n正文正文", "正文\n第二章 很长很长的\n标题\n正文", "第一章 雨夜（正文里又提了一次）\n第三章"]
        let r = PDFHeadingLocator.locate(["第一章 雨夜", "第二章 很长很长的标题", "第三章"], in: pages)
        #expect(r.map { $0?.page } == [0, 1, 2])
        #expect(r[1]?.offset == 3)
    }

    @Test func PDF里抽出来的康熙部首字形也认得() {
        // PDF 文字层里「目」「雨」「一」常常是康熙部首 ⽬ ⾬ ⼀
        let r = PDFHeadingLocator.locate(["目录", "第一章　雨落长街"], in: ["\u{2F6C}录\n第\u{2F00}章 \u{2FAC}落\u{2EE7}街"])
        #expect(r.map { $0?.page } == [0, 0])
        #expect(r[1]?.offset == 3)
    }

    @Test func 同名标题按先后_找不到的跳过() {
        let pages = ["序\n正文", "序\n正文"]
        let r = PDFHeadingLocator.locate(["序", "没有这个", "序"], in: pages)
        #expect(r.map { $0?.page } == [0, nil, 1])
    }
}
