import Foundation
import Testing
@testable import FolioKit

@Suite("几篇连着显示")
struct CompositeTextTests {
    @Test func 拼起来再拆开_一字不差() {
        let parts = ["# 一\n正文\n", "# 二\n", "没有换行结尾", ""]
        let joined = CompositeText.join(parts)
        #expect(CompositeText.split(joined) == parts)
    }

    @Test func 分隔行自成一行() {
        let joined = CompositeText.join(["甲", "乙\n"])
        let lines = joined.components(separatedBy: "\n")
        #expect(lines.contains(CompositeText.separatorLine))
    }

    @Test func 每篇从哪开始() {
        let joined = CompositeText.join(["ab", "cde", "f"])
        let starts = CompositeText.segmentStarts(in: joined)
        let ns = joined as NSString
        #expect(starts.count == 3)
        #expect(starts[0] == 0)
        #expect(ns.substring(with: NSRange(location: starts[1], length: 3)) == "cde")
        #expect(ns.substring(from: starts[2]) == "f")
        #expect(CompositeText.segmentIndex(at: starts[1] + 1, starts: starts) == 1)
        #expect(CompositeText.segmentIndex(at: starts[1], starts: starts) == 1)
        #expect(CompositeText.segmentIndex(at: 0, starts: starts) == 0)
    }

    @Test func 改字不能碰到分隔行() {
        let joined = CompositeText.join(["ab", "cd"])
        let starts = CompositeText.segmentStarts(in: joined)
        let endOfFirst = 2
        #expect(CompositeText.canEdit(NSRange(location: 1, length: 1), in: joined))          // 第一篇里删一个字
        #expect(CompositeText.canEdit(NSRange(location: endOfFirst, length: 0), in: joined)) // 第一篇末尾打字
        #expect(CompositeText.canEdit(NSRange(location: starts[1], length: 0), in: joined))  // 第二篇开头打字
        #expect(!CompositeText.canEdit(NSRange(location: starts[1] - 1, length: 1), in: joined)) // 第二篇开头往回删
        #expect(!CompositeText.canEdit(NSRange(location: endOfFirst, length: 1), in: joined))    // 第一篇末尾往后删
        #expect(!CompositeText.canEdit(NSRange(location: 1, length: starts[1]), in: joined))     // 选中跨两篇
        #expect(!CompositeText.canEdit(NSRange(location: endOfFirst + 2, length: 0), in: joined)) // 分隔行中间
    }

    @Test func 统计时分隔行当空行() {
        let joined = CompositeText.join(["甲乙", "丙"])
        #expect(TextStatistics(markdown: CompositeText.plain(joined)).words == 3)
    }

    @Test func 只有一篇时就是原文() {
        #expect(CompositeText.join(["只有一篇\n"]) == "只有一篇\n")
        #expect(CompositeText.split("只有一篇\n") == ["只有一篇\n"])
    }
}

@Suite("黏合 / 合并 / 拆分")
struct GlueTests {
    let root: URL
    let folder: URL
    let store: LibraryStore

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("folio-glue-\(UUID().uuidString)")
        folder = root.appendingPathComponent("小说", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in [("一", "# 一\n第一章\n"), ("二", "# 二\n第二章\n"), ("三", "# 三\n第三章\n"), ("四", "# 四\n第四章\n")] {
            try text.write(to: folder.appendingPathComponent("\(name).md"), atomically: true, encoding: .utf8)
        }
        try #"{"order":["一.md","二.md","三.md","四.md"],"sheets":{"一.md":{"keywords":["初稿"]},"三.md":{"keywords":["待改"],"notes":["这章要重写"]}}}"#
            .write(to: folder.appendingPathComponent(".folio.json"), atomically: true, encoding: .utf8)
        store = LibraryStore(root: root)
    }

    func url(_ name: String) -> URL { folder.appendingPathComponent("\(name).md") }
    func order() throws -> [String] { try LibraryScanner.contents(of: folder).sheets.map { $0.deletingPathExtension().lastPathComponent } }
    func text(_ u: URL) throws -> String { try String(contentsOf: u, encoding: .utf8) }

    @Test func 黏在一起_排到一块() throws {
        try store.glue([url("一"), url("三")])
        #expect(store.glueClusters(in: folder) == [["一.md", "三.md"]])
        #expect(try order() == ["一", "三", "二", "四"])
        #expect(store.cluster(containing: url("三"))?.map(\.lastPathComponent) == ["一.md", "三.md"])
        #expect(store.cluster(containing: url("二")) == nil)
    }

    @Test func 和已经黏着的再黏_合成一串() throws {
        try store.glue([url("一"), url("二")])
        try store.glue([url("二"), url("三")])
        #expect(store.glueClusters(in: folder) == [["一.md", "二.md", "三.md"]])
    }

    @Test func 按标题排的组黏合后改成手动排序() throws {
        try store.setSortMode(SortMode(by: .title, descending: true), of: folder)
        try store.glue([url("一"), url("二")])
        #expect(store.sortMode(of: folder) == .manual)
    }

    @Test func 取消黏合_剩下连着的还黏着() throws {
        try store.glue([url("一"), url("二"), url("三"), url("四")])
        try store.unglue([url("四")])
        #expect(store.glueClusters(in: folder) == [["一.md", "二.md", "三.md"]])
        try store.unglue([url("二")])
        #expect(store.glueClusters(in: folder).isEmpty)   // 一、三 中间隔着二，各剩一篇
    }

    @Test func 拖动时整串一起走() throws {
        try store.glue([url("二"), url("三")])
        // 把「二」拖到最后：三跟着
        try store.setSheetOrder(["一.md", "四.md", "二.md", "三.md"].filter { _ in true }, in: folder)
        #expect(try order() == ["一", "四", "二", "三"])
        // 只把「三」拖到最前：二跟过去，串里的先后不变
        try store.setSheetOrder(["三.md", "一.md", "四.md", "二.md"], in: folder)
        #expect(try order() == ["二", "三", "一", "四"])
    }

    @Test func 改名时串里的名字跟着改() throws {
        try store.glue([url("一"), url("二")])
        let renamed = try store.renameSheetToTitle(url("二"), title: "第二章 相遇")
        #expect(store.glueClusters(in: folder) == [["一.md", renamed.lastPathComponent]])
    }

    @Test func 移走或扔进废纸篓就从串里拿掉() throws {
        try store.glue([url("一"), url("二"), url("三")])
        try store.trash(url("三"))
        #expect(store.glueClusters(in: folder) == [["一.md", "二.md"]])
        let other = root.appendingPathComponent("别处", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        _ = try store.moveSheet(url("二"), to: other, at: 0)
        #expect(store.glueClusters(in: folder).isEmpty)
    }

    @Test func 合并_正文接起来_关键词附注合在一起_其他的进废纸篓() throws {
        let merged = try store.merge([url("一"), url("三")])
        #expect(merged == url("一"))
        #expect(try text(merged) == "# 一\n第一章\n\n# 三\n第三章\n")
        let meta = SheetMeta(store.sheetMeta(merged))
        #expect(meta.keywords == ["初稿", "待改"])
        #expect(meta.notes == ["这章要重写"])
        #expect(!FileManager.default.fileExists(atPath: url("三").path))
        #expect(store.trashedItems().map(\.name) == ["三.md"])
        #expect(try order() == ["一", "二", "四"])
    }

    @Test func 拆分_后半截成新的一篇_排在后面_和原来的黏着() throws {
        let original = try text(url("二"))
        let at = (original as NSString).range(of: "第二章").location + 2   // 「第二」|「章」
        let new = try #require(try store.split(url("二"), at: at))
        #expect(try text(url("二")) == "# 二\n第二\n")
        #expect(try text(new) == "章\n")
        #expect(new.lastPathComponent == "章.md")
        #expect(try order() == ["一", "二", "章", "三", "四"])
        #expect(store.glueClusters(in: folder) == [["二.md", "章.md"]])
    }

    @Test func 在行首拆_换行留在前一篇() throws {
        let original = try text(url("三"))
        let at = (original as NSString).range(of: "第三章").location
        let new = try #require(try store.split(url("三"), at: at))
        #expect(try text(url("三")) == "# 三\n")
        #expect(try text(new) == "第三章\n")
    }

    @Test func 光标在标题井号后面_从这一行开头拆() throws {
        try "# 二\n第二章\n## 下半\n后半段\n".write(to: url("二"), atomically: true, encoding: .utf8)
        let at = ("# 二\n第二章\n## 下半\n后半段\n" as NSString).range(of: "下半").location
        let new = try #require(try store.split(url("二"), at: at))
        #expect(try text(url("二")) == "# 二\n第二章\n")
        #expect(try text(new) == "## 下半\n后半段\n")
        #expect(new.lastPathComponent == "下半.md")
    }

    @Test func 在开头或末尾拆_什么也不做() throws {
        let before = try text(url("二"))
        #expect(try store.split(url("二"), at: 0) == nil)
        #expect(try store.split(url("二"), at: (before as NSString).length) == nil)
        #expect(try store.split(url("二"), at: (before as NSString).length - 1) == nil)   // 只剩个换行
        #expect(try text(url("二")) == before)
        #expect(try order() == ["一", "二", "三", "四"])
        #expect(store.glueClusters(in: folder).isEmpty)
    }

    @Test func 黏着的串里拆_新的插在串里() throws {
        try store.glue([url("一"), url("二")])
        let new = try #require(try store.split(url("一"), at: 4))
        #expect(store.glueClusters(in: folder) == [["一.md", new.lastPathComponent, "二.md"]])
    }
}
