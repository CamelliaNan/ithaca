import Foundation
import Testing
@testable import FolioKit

@Suite("文稿库")
struct LibraryTests {
    /// 建一个临时文件夹，按 [相对路径: 内容] 写文件；内容为 nil 表示建文件夹。
    func makeFolder(_ files: [String: String?]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        for (path, content) in files {
            let url = root.appendingPathComponent(path)
            if let content {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try content.write(to: url, atomically: true, encoding: .utf8)
            } else {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            }
        }
        return root
    }

    @Test func 按folio_json里的顺序排() throws {
        let root = try makeFolder([
            "序幕.md": "a", "第一章.md": "b", "第二章.md": "c", "番外/": nil,
            ".folio.json": #"{"order": ["序幕.md", "番外/", "第一章.md", "第二章.md"], "sheets": {}}"#,
        ])
        let c = try LibraryScanner.contents(of: root)
        #expect(c.sheets.map(\.lastPathComponent) == ["序幕.md", "第一章.md", "第二章.md"])
        #expect(c.folders.map(\.lastPathComponent) == ["番外"])
    }

    @Test func 没写进顺序的新文稿排在后面_新的在前() throws {
        let root = try makeFolder(["旧.md": "a", "新.md": "b", "排好的.md": "c", ".folio.json": #"{"order": ["排好的.md"]}"#])
        let old = root.appendingPathComponent("旧.md")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: old.path)
        let c = try LibraryScanner.contents(of: root)
        #expect(c.sheets.map(\.lastPathComponent) == ["排好的.md", "新.md", "旧.md"])
    }

    @Test func 没有folio_json也能读_assets和隐藏文件不出现() throws {
        let root = try makeFolder(["a.md": "x", "assets/": nil, ".DS_Store": "", "笔记.txt": "y", "子/": nil])
        let c = try LibraryScanner.contents(of: root)
        #expect(c.sheets.map(\.lastPathComponent) == ["a.md"])
        #expect(c.folders.map(\.lastPathComponent) == ["子"])
    }

    @Test func 顺序里写了但文件已经没了_跳过() throws {
        let root = try makeFolder(["在.md": "x", ".folio.json": #"{"order": ["不在.md", "在.md"]}"#])
        #expect(try LibraryScanner.contents(of: root).sheets.map(\.lastPathComponent) == ["在.md"])
    }

    @Test func 全部_整库平铺_新改的在前_不含废纸篓和图片() throws {
        let root = try makeFolder([
            "a.md": "a", "卷/b.md": "b", "卷/子/c.md": "c", "卷/assets/x.md": "x", ".folio-trash/1/d.md": "d",
        ])
        let fm = FileManager.default
        for (i, p) in ["a.md", "卷/b.md", "卷/子/c.md"].enumerated() {
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(i) * 100)], ofItemAtPath: root.appendingPathComponent(p).path)
        }
        #expect(LibraryScanner.allSheets(in: root).map(\.lastPathComponent) == ["c.md", "b.md", "a.md"])
    }

    @Test func 标题取第一行有字的_去掉标记() {
        #expect(SheetPreview(text: "\n## **触发**场景\n正文").title == "触发场景")
        #expect(SheetPreview(text: "").title == "")
        #expect(SheetPreview(text: "> 引用开头").title == "引用开头")
    }

    @Test func 摘要是标题后面的几行_合成一段() {
        let p = SheetPreview(text: "标题\n\n第一段。\n第二段**加粗**。\n第三段")
        #expect(p.excerpt == "第一段。 第二段加粗。 第三段")
    }

    @Test func 摘要里去掉转义的反斜杠() {
        #expect(SheetPreview(text: "标题\n\\[19:03:01] 我：现在").excerpt == "[19:03:01] 我：现在")
    }

    @Test func 摘要里表格去掉竖线和分隔行() {
        #expect(SheetPreview(text: "标题\n| 分类 | 项目 |\n| :--- | --- |\n| 甲 | 乙 |").excerpt == "分类 项目 甲 乙")
    }

    @Test func 摘要不超过限定长度() {
        let p = SheetPreview(text: "标题\n" + String(repeating: "字", count: 500))
        #expect(p.excerpt.count <= 140)
    }
}
