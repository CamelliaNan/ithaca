import Foundation
import Testing
@testable import FolioKit

@Suite("导入")
struct ImportTests {
    let root: URL
    let store: LibraryStore

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("folio-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = LibraryStore(root: root)
    }

    @Test func Word_自己导出的读回来_格式都在() throws {
        let md = """
        # 第一章

        **粗体**和*斜体*，~~删掉~~，==高亮==，`code`，[链接](https://example.com/a?b=1&c=2)。

        ## 小节

        - 一
          - 一点一
        - 二

        1. 甲
        2. 乙

        > 引用的一段

        ```
        let a = 1
        let b = 2
        ```

        | 名字 | 数 |
        | --- | --- |
        | 甲 | 1 |

        有脚注的一句[^1]。

        ***

        ![](pic.png)

        [^1]: 脚注的内容
        """
        let docx = DocxWriter(style: .book, title: "测试", loadImage: { _ in
            ExportImage(data: ExportTestKit.png, ext: "png", width: 2, height: 1)
        }).data(markdown: md)
        let sheet = try DocxReader.read(docx)
        let lines = sheet.text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(lines.first == "# 第一章")
        #expect(lines.contains("**粗体**和*斜体*，~~删掉~~，==高亮==，`code`，[链接](https://example.com/a?b=1&c=2)。"))
        #expect(lines.contains("## 小节"))
        #expect(lines.contains("- 一"))
        #expect(lines.contains("  - 一点一"))
        #expect(lines.contains("1. 甲"))
        #expect(lines.contains("2. 乙"))
        #expect(lines.contains("> 引用的一段"))
        #expect(sheet.text.contains("```\nlet a = 1\nlet b = 2\n```"))
        #expect(sheet.text.contains("| 名字 | 数 |\n| --- | --- |\n| 甲 | 1 |"))
        #expect(lines.contains("有脚注的一句[^1]。"))
        #expect(lines.contains("[^1]: 脚注的内容"))
        #expect(lines.contains("***"))
        #expect(sheet.images.count == 1)
        #expect(sheet.images.first?.data == ExportTestKit.png)
        #expect(lines.contains("![](\(sheet.images[0].token))"))
        // 目录、页码之类不进正文
        #expect(!sheet.text.contains("目录"))
    }

    @Test func Word_样式名是中文_大纲级别_空段落() throws {
        let document = """
        <?xml version="1.0" encoding="UTF-8"?><w:document xmlns:w="w" xmlns:r="r"><w:body>
        <w:p><w:pPr><w:pStyle w:val="a1"/></w:pPr><w:r><w:t>标题一</w:t></w:r></w:p>
        <w:p><w:pPr><w:outlineLvl w:val="1"/></w:pPr><w:r><w:rPr><w:b/></w:rPr><w:t>大纲二级</w:t></w:r></w:p>
        <w:p/><w:p/><w:p/>
        <w:p><w:r><w:t xml:space="preserve">正文 </w:t></w:r><w:r><w:rPr><w:b/></w:rPr><w:t xml:space="preserve">粗 </w:t></w:r><w:r><w:t>接着</w:t></w:r></w:p>
        <w:p><w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText> HYPERLINK "https://folio.app" </w:instrText></w:r><w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:t>域链接</w:t></w:r><w:r><w:fldChar w:fldCharType="end"/></w:r></w:p>
        <w:p><w:r><w:t>留下</w:t></w:r><w:del><w:r><w:delText>删掉的</w:delText></w:r></w:del></w:p>
        </w:body></w:document>
        """
        let styles = """
        <?xml version="1.0" encoding="UTF-8"?><w:styles xmlns:w="w"><w:style w:type="paragraph" w:styleId="a1"><w:name w:val="标题 1"/></w:style></w:styles>
        """
        var zip = ZipWriter()
        zip.add("word/document.xml", document)
        zip.add("word/styles.xml", styles)
        zip.add("docProps/core.xml", """
        <?xml version="1.0"?><cp:coreProperties xmlns:cp="cp" xmlns:dc="dc" xmlns:dcterms="dcterms"><cp:keywords>小说, 草稿；第二稿</cp:keywords><dcterms:created>2020-05-01T08:00:00Z</dcterms:created></cp:coreProperties>
        """)
        let sheet = try DocxReader.read(zip.archive())
        #expect(sheet.text == "# 标题一\n## 大纲二级\n\n正文 **粗** 接着\n[域链接](https://folio.app)\n留下")
        #expect(sheet.keywords == ["小说", "草稿", "第二稿"])
        #expect(sheet.created == ISO8601DateFormatter().date(from: "2020-05-01T08:00:00Z"))
    }

    @Test func Word_直接排版的_大号粗体是标题_手打的列表_等宽字是代码() throws {
        func r(_ text: String, size: Int = 24, bold: Bool = false, font: String = "Times") -> String {
            "<w:r><w:rPr><w:rFonts w:ascii=\"\(font)\"/>\(bold ? "<w:b/>" : "")<w:sz w:val=\"\(size)\"/></w:rPr><w:t xml:space=\"preserve\">\(text)</w:t></w:r>"
        }
        let tab = "<w:r><w:tab/></w:r>"
        let body = [
            "<w:p>\(r("大标题", size: 48, bold: true))</w:p>",
            "<w:p>\(r("小一点", size: 30, bold: true))</w:p>",
            "<w:p>\(r("正文一段很长很长的字。")) \(r("加粗", bold: true))</w:p>",
            "<w:p>\(r("同样大小的整段粗体", bold: true))</w:p>",
            "<w:p><w:pPr><w:ind w:left=\"720\"/></w:pPr>\(tab)\(r("•"))\(tab)\(r("苹果"))</w:p>",
            "<w:p><w:pPr><w:ind w:left=\"1440\"/></w:pPr>\(tab)\(r("◦"))\(tab)\(r("小苹果"))</w:p>",
            "<w:p><w:pPr><w:ind w:left=\"720\"/></w:pPr>\(tab)\(r("1."))\(tab)\(r("第一"))</w:p>",
            "<w:p>\(r("2020 年不是列表"))</w:p>",
            "<w:p>\(r("let a = 1", font: "Menlo"))</w:p>",
        ].joined()
        var zip = ZipWriter()
        zip.add("word/document.xml", "<?xml version=\"1.0\"?><w:document xmlns:w=\"w\"><w:body>\(body)</w:body></w:document>")
        let sheet = try DocxReader.read(zip.archive())
        #expect(sheet.text == "# 大标题\n### 小一点\n正文一段很长很长的字。**加粗**\n**同样大小的整段粗体**\n- 苹果\n  - 小苹果\n1. 第一\n2020 年不是列表\n\n```\nlet a = 1\n```")
    }

    @Test func 不是Word_报错() {
        var zip = ZipWriter()
        zip.add("a.txt", "x")
        #expect(throws: DocxReader.Failure.notDocx) { try DocxReader.read(zip.archive()) }
    }

    @Test func 文字编码_UTF8_GB18030_UTF16_Windows换行() {
        #expect(Importer.decode(Data("你好\r\n世界".utf8)) == "你好\n世界")
        #expect(Importer.decode(Data([0xEF, 0xBB, 0xBF]) + Data("带 BOM".utf8)) == "带 BOM")
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        #expect(Importer.decode("中文的 Windows 文件".data(using: gb)!) == "中文的 Windows 文件")
        #expect(Importer.decode("十六位".data(using: .utf16)!) == "十六位")
    }

    @Test func TextBundle_和_TextPack_图片跟着来() async throws {
        let bundle = root.appendingPathComponent("外面/一篇.textbundle", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try "# 带图\n\n![](assets/图%201.png) 和 ![](assets/没有.png)".write(to: bundle.appendingPathComponent("text.md"), atomically: true, encoding: .utf8)
        try ExportTestKit.png.write(to: bundle.appendingPathComponent("assets/图 1.png"))
        let a = try await Importer.read(bundle)
        #expect(a.images.count == 1)
        #expect(a.text == "# 带图\n\n![](\(a.images[0].token)) 和 ![](assets/没有.png)")

        var zip = ZipWriter()
        zip.add("一篇.textbundle/text.markdown", "第一行\n![](assets/a.png)")
        zip.add("一篇.textbundle/assets/a.png", ExportTestKit.png)
        zip.add("一篇.textbundle/info.json", "{}")
        let pack = root.appendingPathComponent("外面/一篇.textpack")
        try zip.archive().write(to: pack)
        let b = try await Importer.read(pack)
        #expect(b.text == "第一行\n![](\(b.images[0].token))")
        #expect(b.images.first?.data == ExportTestKit.png)
    }

    @MainActor
    @Test func 网页_标题放最前_格式转过来() {
        let md = Importer.markdown(html: "<html><head><title>一篇 &amp; 网页</title></head><body><p>正文里有<b>粗体</b>和<a href=\"https://example.com\">链接</a></p></body></html>")
        #expect(md.hasPrefix("# 一篇 & 网页\n"))
        #expect(md.contains("**粗体**"))
        #expect(md.contains("[链接](https://example.com/)"))
    }

    @Test func 导出TextPack_图片进assets_再导回来一样() async throws {
        let pic = root.appendingPathComponent("图 1.png")
        try ExportTestKit.png.write(to: pic)
        let md = "# 往返\n\n![](\(pic.absoluteString)) 又一次 ![](\(pic.absoluteString)) 网上的 ![](https://example.com/a.png)"
        let files = TextBundleWriter.files(markdown: md)
        #expect(Set(files.keys) == ["text.md", "info.json", "assets/图-1.png"])
        #expect(String(decoding: files["text.md"]!, as: UTF8.self) == "# 往返\n\n![](assets/图-1.png) 又一次 ![](assets/图-1.png) 网上的 ![](https://example.com/a.png)")
        let pack = root.appendingPathComponent("往返.textpack")
        try TextBundleWriter.textPack(markdown: md, name: "往返").write(to: pack)
        let back = try await Importer.read(pack)
        #expect(back.images.count == 1)
        #expect(back.images.first?.data == ExportTestKit.png)
        #expect(back.text == "# 往返\n\n![](\(back.images[0].token)) 又一次 ![](\(back.images[0].token)) 网上的 ![](https://example.com/a.png)")
    }

    @Test func 预览网页_图片内嵌_有深色样式() throws {
        let folder = root.appendingPathComponent("预览", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try ExportTestKit.png.write(to: folder.appendingPathComponent("assets/a.png"))
        let md = folder.appendingPathComponent("一篇.md")
        try "# 一篇\n\n**粗体** ![](assets/a.png)".write(to: md, atomically: true, encoding: .utf8)
        let html = try PreviewHTML.html(for: md)
        #expect(html.contains("<strong>粗体</strong>"))
        #expect(html.contains("data:image/png;base64,\(ExportTestKit.png.base64EncodedString())"))
        #expect(html.contains("prefers-color-scheme: dark"))
        let pack = folder.appendingPathComponent("包.textpack")
        try TextBundleWriter.textPack(markdown: "# 包\n\n![](\(folder.appendingPathComponent("assets/a.png").absoluteString))", name: "包").write(to: pack)
        #expect(try PreviewHTML.html(for: pack).contains("data:image/png;base64,"))
        #expect(throws: (any Error).self) { try PreviewHTML.html(for: folder.appendingPathComponent("x.pdf")) }
    }

    @Test func 十几张图片_每张都链对() throws {
        var md = "# 很多图\n"
        var zip = ZipWriter()
        for i in 1...12 {
            md += "![](assets/p\(i).png)\n"
            zip.add("x.textbundle/assets/p\(i).png", Data([UInt8(i)]))
        }
        zip.add("x.textbundle/text.md", md)
        let sheet = try Importer.textPack(zip.archive())
        #expect(sheet.images.count == 12)
        let inbox = try store.inbox()
        let url = try store.importSheet(sheet, into: inbox, name: "很多图")
        let text = try String(contentsOf: url, encoding: .utf8)
        let paths = text.split(separator: "\n").dropFirst().map { String($0.dropFirst(4).dropLast()) }
        #expect(paths.count == 12)
        for (i, path) in paths.enumerated() {
            #expect(try Data(contentsOf: inbox.appendingPathComponent(path)) == Data([UInt8(i + 1)]))
        }
    }

    @Test func 网页转过来的列表_Tab缩进换成两个空格() {
        #expect(Importer.tidyLists("- 一\n\t- 二\n\t\t1. 三\n\t不是列表") == "- 一\n  - 二\n    1. 三\n\t不是列表")
    }

    @Test func 存进文稿库_文件名_图片_关键词_日期() throws {
        let inbox = try store.inbox()
        let created = Date(timeIntervalSince1970: 1_500_000_000)
        let modified = Date(timeIntervalSince1970: 1_600_000_000)
        let token = ImportedSheet.Image.token(1)
        let sheet = ImportedSheet(text: "# 导进来的\n\n![](\(token))", images: [.init(token: token, data: ExportTestKit.png, ext: "png")],
                                  keywords: ["导入"], created: created, modified: modified)
        let url = try store.importSheet(sheet, into: inbox, name: "原文件")
        #expect(url.lastPathComponent == "导进来的.md")
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.hasPrefix("# 导进来的\n\n![](assets/图片-"))
        let path = String(text.split(separator: "(").last!.dropLast())
        #expect(try Data(contentsOf: inbox.appendingPathComponent(path)) == ExportTestKit.png)
        #expect(SheetMeta(store.sheetMeta(url)).keywords == ["导入"])
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attrs[.modificationDate] as? Date) == modified)
        #expect((attrs[.creationDate] as? Date) == created)

        // 第一行空着：用原文件名
        let blank = try store.importSheet(ImportedSheet(text: ""), into: inbox, name: "原文件")
        #expect(blank.lastPathComponent == "原文件.md")
    }
}
