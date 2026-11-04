import Foundation
import Testing
@testable import FolioKit

@Suite("关键词管理")
struct KeywordTests {
    let root: URL
    let store: LibraryStore
    let a: URL, b: URL, c: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("folio-kw-\(UUID().uuidString)")
        let sub = root.appendingPathComponent("小说/第一卷", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        a = root.appendingPathComponent("随手记.md")
        b = sub.appendingPathComponent("一.md")
        c = sub.appendingPathComponent("二.md")
        for u in [a, b, c] { try "正文".write(to: u, atomically: true, encoding: .utf8) }
        try #"{"sheets":{"随手记.md":{"keywords":["灵感","待改"]}}}"#
            .write(to: root.appendingPathComponent(".folio.json"), atomically: true, encoding: .utf8)
        try #"{"order":["二.md","一.md"],"sheets":{"一.md":{"keywords":["初稿","待改"],"favorite":true},"二.md":{"keywords":["初稿"]}}}"#
            .write(to: sub.appendingPathComponent(".folio.json"), atomically: true, encoding: .utf8)
        store = LibraryStore(root: root)
    }

    func keywords(_ url: URL) -> [String] { SheetMeta(store.sheetMeta(url)).keywords }

    @Test func 全库每个关键词用了几篇() {
        #expect(store.keywordUsage() == ["灵感": 1, "待改": 2, "初稿": 2])
    }

    @Test func 改名_全库一起改_别的附注不动() throws {
        let n = try store.renameKeyword("待改", to: "要修改")
        #expect(n == 2)
        #expect(keywords(a) == ["灵感", "要修改"])
        #expect(keywords(b) == ["初稿", "要修改"])
        #expect(SheetMeta(store.sheetMeta(b)).favorite)
        #expect(store.keywordUsage()["待改"] == nil)
    }

    @Test func 改成已有的名字就是合并_不重复() throws {
        _ = try store.renameKeyword("待改", to: "初稿")
        #expect(keywords(b) == ["初稿"])
        #expect(keywords(a) == ["灵感", "初稿"])
        #expect(store.keywordUsage() == ["灵感": 1, "初稿": 3])
    }

    @Test func 删除_从所有文稿上去掉() throws {
        #expect(try store.deleteKeyword("初稿") == 2)
        #expect(keywords(b) == ["待改"])
        #expect(keywords(c) == [])
        #expect(store.keywordUsage()["初稿"] == nil)
    }

    @Test func 颜色存在文稿库根_改名跟着走_删除一起清() throws {
        try store.setKeywordColor(.red, for: "待改")
        try store.setKeywordColor(.blue, for: "初稿")
        #expect(store.keywordColors() == ["待改": .red, "初稿": .blue])
        _ = try store.renameKeyword("待改", to: "要修改")
        #expect(store.keywordColors()["要修改"] == .red)
        #expect(store.keywordColors()["待改"] == nil)
        _ = try store.deleteKeyword("初稿")
        #expect(store.keywordColors()["初稿"] == nil)
        try store.setKeywordColor(nil, for: "要修改")
        #expect(store.keywordColors().isEmpty)
    }

    @Test func 合并时保留目标原来的颜色() throws {
        try store.setKeywordColor(.red, for: "待改")
        try store.setKeywordColor(.blue, for: "初稿")
        _ = try store.renameKeyword("待改", to: "初稿")
        #expect(store.keywordColors() == ["初稿": .blue])
    }

    @Test func 改名时过滤器条件里的也跟着改() throws {
        let f = SheetFilter(name: "待改的", conditions: [.keywords(.any, ["待改", "初稿"])])
        try store.saveFilter(f, in: root)
        _ = try store.renameKeyword("待改", to: "初稿")
        #expect(store.filters(in: root).first?.conditions == [.keywords(.any, ["初稿"])])
    }

    @Test func 多篇一起加和去() throws {
        try store.addKeywords(["第一卷", "初稿"], to: [b, c])
        #expect(keywords(b) == ["初稿", "待改", "第一卷"])
        #expect(keywords(c) == ["初稿", "第一卷"])
        try store.removeKeywords(["初稿"], from: [a, b, c])
        #expect(keywords(b) == ["待改", "第一卷"])
        #expect(keywords(c) == ["第一卷"])
        #expect(keywords(a) == ["灵感", "待改"])
    }

    @Test func 去光了就不留空数组() throws {
        try store.removeKeywords(["初稿"], from: [c])
        #expect(store.sheetMeta(c)["keywords"] == nil)
    }
}
