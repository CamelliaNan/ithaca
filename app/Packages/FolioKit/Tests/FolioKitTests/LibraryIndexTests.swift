import Foundation
import Testing
@testable import FolioKit

@Suite("文稿索引")
struct LibraryIndexTests {
    let root: URL
    let store: LibraryStore

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("folio-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = LibraryStore(root: root)
    }

    func touch(_ url: URL, daysAgo: Double) throws {
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-daysAgo * 86400)], ofItemAtPath: url.path)
    }

    @Test func 附注解析_关键字_附注_收藏_素材_目标() {
        let m = SheetMeta([
            "keywords": ["青石巷", "林远山"], "notes": ["记一笔"], "favorite": true, "material": true,
            "goal": ["targetResult": "2000", "counterIdentifier": "words", "goalType": "at_least"],
        ])
        #expect(m.keywords == ["青石巷", "林远山"])
        #expect(m.notes == ["记一笔"])
        #expect(m.favorite && m.material)
        #expect(m.goal == SheetGoal(target: 2000, metric: .words, kind: .atLeast))
    }

    @Test func 没有附注就是默认值() {
        let m = SheetMeta([:])
        #expect(m.keywords.isEmpty && !m.favorite && !m.material && m.goal == nil)
    }

    @Test func 整库索引带上附注() throws {
        let sub = try store.createFolder(in: root, name: "卷一")
        let a = try store.createSheet(in: sub)
        try store.updateSheetMeta(a) { $0["favorite"] = true }
        _ = try store.createSheet(in: root)
        let entries = LibraryIndex.entries(in: root)
        #expect(entries.count == 2)
        #expect(entries.filter(\.meta.favorite).map(\.url) == [a])
    }

    @Test func 一个文件夹的文稿_按显示顺序_带附注() throws {
        for t in ["乙", "甲"] { try store.renameSheetToTitle(try store.createSheet(in: root), title: t) }
        try store.updateSheetMeta(root.appendingPathComponent("乙.md")) { $0["material"] = true }
        let entries = LibraryIndex.entries(inFolder: root)
        #expect(entries.map(\.url.lastPathComponent) == ["甲.md", "乙.md"])
        #expect(entries.map(\.meta.material) == [false, true])
    }

    @Test func 收藏_近七天() throws {
        let a = try store.createSheet(in: root)
        let b = try store.createSheet(in: root)
        try store.updateSheetMeta(b) { $0["favorite"] = true }
        try touch(a, daysAgo: 10)
        let entries = LibraryIndex.entries(in: root)
        #expect(LibraryIndex.recent(entries, days: 7).map(\.url.lastPathComponent) == [b.lastPathComponent])
        #expect(LibraryIndex.favorites(entries).map(\.url.lastPathComponent) == [b.lastPathComponent])
    }

    @Test func 组的排序方式_默认手动() throws {
        #expect(LibraryStore(root: root).sortMode(of: root) == SortMode(by: .manual, descending: false))
    }

    @Test func 组的排序方式_按标题_倒序() throws {
        for t in ["乙", "甲", "丙"] { try store.renameSheetToTitle(try store.createSheet(in: root), title: t) }
        try store.setSortMode(SortMode(by: .title, descending: false), of: root)
        #expect(try LibraryScanner.contents(of: root).sheets.map(\.lastPathComponent) == ["丙.md", "甲.md", "乙.md"])
        try store.setSortMode(SortMode(by: .title, descending: true), of: root)
        #expect(try LibraryScanner.contents(of: root).sheets.map(\.lastPathComponent) == ["乙.md", "甲.md", "丙.md"])
    }

    @Test func 组的排序方式_按修改日期新的在前() throws {
        let a = try store.renameSheetToTitle(try store.createSheet(in: root), title: "a")
        let b = try store.renameSheetToTitle(try store.createSheet(in: root), title: "b")
        try touch(b, daysAgo: 2)
        try touch(a, daysAgo: 1)
        try store.setSortMode(SortMode(by: .modified, descending: false), of: root)
        #expect(try LibraryScanner.contents(of: root).sheets.map(\.lastPathComponent) == ["a.md", "b.md"])
    }

    @Test func 手动排序时才能拖() throws {
        #expect(SortMode(by: .manual, descending: false).allowsReordering)
        #expect(!SortMode(by: .title, descending: false).allowsReordering)
    }

    @Test func 收件箱_没有就建在根上_排在最前() throws {
        _ = try store.createFolder(in: root, name: "小说")
        let inbox = try store.inbox()
        #expect(inbox.lastPathComponent == "收件箱")
        #expect(try LibraryScanner.contents(of: root).folders.map(\.lastPathComponent) == ["收件箱", "小说"])
        #expect(try store.inbox() == inbox)
    }
}
