import Foundation
import Testing
@testable import FolioKit

/// 导出测试共用：跑系统工具、解开 zip。
enum ExportTestKit {
    static func run(_ tool: String, _ args: [String]) throws -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    static func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("folio-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 解开，返回每个 XML 部件里 xmllint 报的错（应该一个都没有）。
    static func malformedParts(_ zip: URL, into dir: URL) throws -> [String] {
        _ = try run("/usr/bin/ditto", ["-x", "-k", zip.path, dir.path])
        let parts = FileManager.default.enumerator(atPath: dir.path)?.compactMap { $0 as? String } ?? []
        var bad: [String] = []
        for part in parts where [".xml", ".rels", ".opf", ".xhtml", ".ncx"].contains(where: part.hasSuffix) {
            let r = try run("/usr/bin/xmllint", ["--noout", dir.appendingPathComponent(part).path])
            if r.status != 0 { bad.append("\(part): \(r.output)") }
        }
        return bad
    }

    /// 一张 2×1 的 PNG（红、蓝两个点）。
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAAEElEQVR4nGP4z8DAwMDAAAAQAAH/r5rNswAAAABJRU5ErkJggg==")!

    static let sample = """
    # 第一章 雨夜

    第五日入夜，**魔都**下了一场*极细*的雨。`代码`、~~删掉~~、==高亮==，还有[链接](https://example.com)和脚注[^1]。

    > 她说：明天见。
    > 再见。

    - 第一项
      - 第二层
    - 第二项

    3. 从三开始
    4. 接着四

    | 名字 | 数量 |
    | :--- | ---: |
    | 苹果<br>青的 | 3 |

    ```swift
    let a = 1 < 2
    ```

    ----

    $$E=mc^2$$

    引用了没写内容的[^9]，控制字符\u{0B}不该出现，表情😀和𠀀。

    [^1]: 这是脚注的内容。
    """
}

@Suite("导出 Word（.docx）")
struct DocxTests {
    @Test func 生成的文件Word读得了_每个部件都是合法XML() throws {
        let dir = try ExportTestKit.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let image = dir.appendingPathComponent("图.png")
        try ExportTestKit.png.write(to: image)
        let md = ExportTestKit.sample + "\n\n![一张图](\(image.absoluteString))\n\n" + MarkdownExport.sheetBreakMarker + "\n\n# 第二章\n\n下一篇。"
        let file = dir.appendingPathComponent("t.docx")
        try DocxWriter(style: .book, title: "测试 & 书", author: "Anna").data(markdown: md).write(to: file)

        #expect(try ExportTestKit.run("/usr/bin/unzip", ["-tq", file.path]).output.contains("No errors"))
        #expect(try ExportTestKit.malformedParts(file, into: dir.appendingPathComponent("x")).isEmpty)

        // 系统的 Word 读取器（TextEdit 用的同一套）读得出字
        let text = try ExportTestKit.run("/usr/bin/textutil", ["-convert", "txt", "-stdout", file.path])
        #expect(text.status == 0)
        for word in ["第一章 雨夜", "魔都", "她说：明天见。", "第二层", "从三开始", "苹果", "青的", "let a = 1 < 2", "＊　＊　＊", "第二章", "表情😀和𠀀"] {
            #expect(text.output.contains(word), "读出来的字里没有「\(word)」")
        }
        #expect(!text.output.contains("\u{0B}"))
    }

    @Test func 结构对_标题脚注列表表格图片() throws {
        let dir = try ExportTestKit.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let image = dir.appendingPathComponent("a.png")
        try ExportTestKit.png.write(to: image)
        let md = ExportTestKit.sample + "\n\n![图](\(image.absoluteString))"
        let file = dir.appendingPathComponent("t.docx")
        try DocxWriter(style: .plain, title: "t").data(markdown: md).write(to: file)
        let out = dir.appendingPathComponent("x")
        _ = try ExportTestKit.run("/usr/bin/ditto", ["-x", "-k", file.path, out.path])
        let doc = try String(contentsOf: out.appendingPathComponent("word/document.xml"), encoding: .utf8)
        #expect(doc.contains(#"<w:pStyle w:val="Heading1"/>"#))
        #expect(doc.contains(#"<w:footnoteReference w:id="1"/>"#))
        // 没写内容的脚注引用不能写成 Word 脚注
        #expect(!doc.contains(#"w:footnoteReference w:id="2""#))
        #expect(doc.contains(#"<w:ilvl w:val="1"/>"#))                 // 第二层列表
        #expect(doc.contains("<w:tbl>") && doc.contains("<w:tblHeader/>"))
        #expect(doc.contains(#"<w:jc w:val="right"/>"#))               // 第二列靠右
        #expect(doc.contains("<w:drawing>"))
        #expect(doc.contains("<w:hyperlink r:id="))
        #expect(doc.contains("<w:b/>") && doc.contains("<w:i/>") && doc.contains("<w:strike/>") && doc.contains(#"<w:highlight w:val="yellow"/>"#))
        let notes = try String(contentsOf: out.appendingPathComponent("word/footnotes.xml"), encoding: .utf8)
        #expect(notes.contains("这是脚注的内容。"))
        let numbering = try String(contentsOf: out.appendingPathComponent("word/numbering.xml"), encoding: .utf8)
        #expect(numbering.contains(#"<w:startOverride w:val="3"/>"#))  // 有序列表从三开始
        #expect(FileManager.default.fileExists(atPath: out.appendingPathComponent("word/media/image1.png").path))
        let rels = try String(contentsOf: out.appendingPathComponent("word/_rels/document.xml.rels"), encoding: .utf8)
        #expect(rels.contains(#"Target="https://example.com" TargetMode="External""#))
        #expect(rels.contains("rIdFooter"))                              // 简洁样式有页码
    }

    @Test func 样式管纸张和目录() throws {
        let dir = try ExportTestKit.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("t.docx")
        try DocxWriter(style: .book, title: "t").data(markdown: "# 一\n\n正文\n\n# 二\n\n正文").write(to: file)
        let out = dir.appendingPathComponent("x")
        _ = try ExportTestKit.run("/usr/bin/ditto", ["-x", "-k", file.path, out.path])
        let doc = try String(contentsOf: out.appendingPathComponent("word/document.xml"), encoding: .utf8)
        #expect(doc.contains(#"<w:pgSz w:w="8391" w:h="11906"/>"#))   // A5
        #expect(doc.contains(#"TOC \o "1-1""#))
        let settings = try String(contentsOf: out.appendingPathComponent("word/settings.xml"), encoding: .utf8)
        #expect(settings.contains("updateFields"))
        let styles = try String(contentsOf: out.appendingPathComponent("word/styles.xml"), encoding: .utf8)
        #expect(styles.contains(#"w:eastAsia="Songti SC""#))
        #expect(styles.contains(#"w:firstLineChars="200""#))             // 书稿段首空两字
    }

    @Test func 公式_给了排版就嵌成图_没给留原文() throws {
        let dir = try ExportTestKit.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let plain = dir.appendingPathComponent("a.docx"), drawn = dir.appendingPathComponent("b.docx")
        try DocxWriter(style: .plain, title: "t").data(markdown: "面积 $\\pi r^2$").write(to: plain)
        var w = DocxWriter(style: .plain, title: "t")
        w.renderMath = { _, _ in ExportImage(data: ExportTestKit.png, ext: "png", width: 20, height: 10, descent: 2) }
        try w.data(markdown: "面积 $\\pi r^2$").write(to: drawn)
        #expect(try ExportTestKit.run("/usr/bin/textutil", ["-convert", "txt", "-stdout", plain.path]).output.contains("$\\pi r^2$"))
        let out = dir.appendingPathComponent("x")
        _ = try ExportTestKit.run("/usr/bin/ditto", ["-x", "-k", drawn.path, out.path])
        let doc = try String(contentsOf: out.appendingPathComponent("word/document.xml"), encoding: .utf8)
        #expect(doc.contains("<w:drawing>") && doc.contains(#"<w:position w:val="-4"/>"#))
    }
}
