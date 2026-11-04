import Foundation
import Testing
@testable import FolioKit

@Suite("文稿库操作")
struct LibraryStoreTests {
    let root: URL
    let store: LibraryStore

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("folio-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = LibraryStore(root: root)
    }

    func names(_ folder: URL) throws -> [String] {
        try LibraryScanner.contents(of: folder).sheets.map(\.lastPathComponent)
    }

    func manifest(_ folder: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: folder.appendingPathComponent(".folio.json"))
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    @Test func 新建文稿_空的叫无标题_排在最前() throws {
        try "旧".write(to: root.appendingPathComponent("旧.md"), atomically: true, encoding: .utf8)
        let a = try store.createSheet(in: root)
        let b = try store.createSheet(in: root)
        #expect(a.lastPathComponent == "无标题.md")
        #expect(b.lastPathComponent == "无标题 (2).md")
        #expect(try names(root) == ["无标题 (2).md", "无标题.md", "旧.md"])
    }

    @Test func 空白新文稿_直接删掉_顺序和附注里也去掉_有字的不删() throws {
        try "旧".write(to: root.appendingPathComponent("旧.md"), atomically: true, encoding: .utf8)
        let blank = try store.createSheet(in: root)
        try store.updateSheetMeta(blank) { $0["material"] = true }
        let spaces = try store.createSheet(in: root)
        try " \n\n  ".write(to: spaces, atomically: true, encoding: .utf8)
        let written = try store.createSheet(in: root)
        try "写了一个字".write(to: written, atomically: true, encoding: .utf8)

        #expect(try store.discardBlankSheet(blank))
        #expect(try store.discardBlankSheet(spaces))
        #expect(try !store.discardBlankSheet(written))
        #expect(!FileManager.default.fileExists(atPath: blank.path))
        #expect(FileManager.default.fileExists(atPath: written.path))
        #expect(try names(root) == [written.lastPathComponent, "旧.md"])
        let m = try manifest(root)
        #expect((m["order"] as? [String])?.contains(blank.lastPathComponent) == false)
        #expect((m["sheets"] as? [String: Any])?[blank.lastPathComponent] == nil)
        // 废纸篓里没有它们
        #expect(store.trashedItems().isEmpty)
    }

    @Test func 新建分组_排在分组最后() throws {
        _ = try store.createFolder(in: root, name: "第一卷")
        _ = try store.createFolder(in: root, name: "第二卷")
        #expect(try LibraryScanner.contents(of: root).folders.map(\.lastPathComponent) == ["第一卷", "第二卷"])
    }

    @Test func 分组重名自动加编号() throws {
        _ = try store.createFolder(in: root, name: "草稿")
        let second = try store.createFolder(in: root, name: "草稿")
        #expect(second.lastPathComponent == "草稿 (2)")
    }

    @Test func 重命名分组_位置不变_里面的文稿还在() throws {
        _ = try store.createFolder(in: root, name: "卷一")
        let b = try store.createFolder(in: root, name: "卷二")
        _ = try store.createFolder(in: root, name: "卷三")
        _ = try store.createSheet(in: b)
        let renamed = try store.renameFolder(b, to: "番外")
        #expect(try LibraryScanner.contents(of: root).folders.map(\.lastPathComponent) == ["卷一", "番外", "卷三"])
        #expect(try names(renamed) == ["无标题.md"])
    }

    @Test func 按标题重命名文稿_顺序位置不变() throws {
        let a = try store.createSheet(in: root)
        _ = try store.createSheet(in: root)
        let renamed = try store.renameSheetToTitle(a, title: "第一章 / 序")
        #expect(renamed.lastPathComponent == "第一章 ／ 序.md")
        #expect(try names(root) == ["无标题 (2).md", "第一章 ／ 序.md"])
    }

    @Test func 标题没变不改名() throws {
        let a = try store.createSheet(in: root)
        #expect(try store.renameSheetToTitle(a, title: "") == a)
    }

    @Test func 附注关键字跟着改名走() throws {
        let a = try store.createSheet(in: root)
        try store.updateSheetMeta(a) { $0["keywords"] = ["青石巷"] }
        let renamed = try store.renameSheetToTitle(a, title: "新名")
        let sheets = try manifest(root)["sheets"] as! [String: [String: Any]]
        #expect(sheets["新名.md"]?["keywords"] as? [String] == ["青石巷"])
        #expect(sheets["无标题.md"] == nil)
        #expect(renamed.lastPathComponent == "新名.md")
    }

    @Test func 拖动排序() throws {
        for t in ["c", "b", "a"] { try store.renameSheetToTitle(try store.createSheet(in: root), title: t) }
        #expect(try names(root) == ["a.md", "b.md", "c.md"])
        try store.moveSheet(root.appendingPathComponent("c.md"), to: root, at: 0)
        #expect(try names(root) == ["c.md", "a.md", "b.md"])
    }

    @Test func 复制文稿_紧跟在原文后面_内容和附注一样() throws {
        let a = try store.renameSheetToTitle(try store.createSheet(in: root, text: "甲\n正文"), title: "甲")
        _ = try store.renameSheetToTitle(try store.createSheet(in: root), title: "乙")
        try store.moveSheet(a, to: root, at: 0)  // 甲, 乙
        try store.updateSheetMeta(a) { $0["keywords"] = ["k"] }
        let copy = try store.duplicateSheet(a)
        #expect(try names(root) == ["甲.md", "甲 (2).md", "乙.md"])
        #expect(try String(contentsOf: copy, encoding: .utf8) == "甲\n正文")
        #expect(SheetMeta(store.sheetMeta(copy)).keywords == ["k"])
    }

    @Test func 整体写回顺序_分组不动() throws {
        _ = try store.createFolder(in: root, name: "卷")
        for t in ["a", "b", "c"] { try store.renameSheetToTitle(try store.createSheet(in: root), title: t) }
        try store.setSheetOrder(["b.md", "c.md", "a.md"], in: root)
        #expect(try names(root) == ["b.md", "c.md", "a.md"])
        #expect(try LibraryScanner.contents(of: root).folders.map(\.lastPathComponent) == ["卷"])
    }

    @Test func 移到别的分组_带着附注_插在指定位置() throws {
        let dest = try store.createFolder(in: root, name: "卷二")
        let a = try store.renameSheetToTitle(try store.createSheet(in: root), title: "甲")
        try store.updateSheetMeta(a) { $0["notes"] = ["记一笔"] }
        _ = try store.renameSheetToTitle(try store.createSheet(in: dest), title: "乙")
        let moved = try store.moveSheet(a, to: dest, at: 1)
        #expect(try names(dest) == ["乙.md", "甲.md"])
        #expect(try names(root).isEmpty)
        let sheets = try manifest(dest)["sheets"] as! [String: [String: Any]]
        #expect(sheets["甲.md"]?["notes"] as? [String] == ["记一笔"])
        #expect(moved.deletingLastPathComponent().lastPathComponent == "卷二")
    }

    @Test func 移过去重名自动加编号() throws {
        let dest = try store.createFolder(in: root, name: "卷二")
        let a = try store.createSheet(in: root)
        _ = try store.createSheet(in: dest)
        let moved = try store.moveSheet(a, to: dest, at: 0)
        #expect(moved.lastPathComponent == "无标题 (2).md")
    }

    @Test func 废纸篓_删了能原样恢复() throws {
        let sub = try store.createFolder(in: root, name: "卷一")
        let a = try store.renameSheetToTitle(try store.createSheet(in: sub), title: "甲")
        _ = try store.renameSheetToTitle(try store.createSheet(in: sub), title: "乙")
        try store.updateSheetMeta(a) { $0["keywords"] = ["k"] }
        try store.moveSheet(a, to: sub, at: 1)  // 乙, 甲

        try store.trash(a)
        #expect(try names(sub) == ["乙.md"])
        #expect(store.trashedItems().map(\.name) == ["甲.md"])

        let restored = try store.restore(store.trashedItems()[0])
        #expect(restored == a)
        #expect(try names(sub) == ["乙.md", "甲.md"])
        let sheets = try manifest(sub)["sheets"] as! [String: [String: Any]]
        #expect(sheets["甲.md"]?["keywords"] as? [String] == ["k"])
        #expect(store.trashedItems().isEmpty)
    }

    @Test func 存盘不改创建日期() throws {
        let a = try store.createSheet(in: root, text: "旧稿")
        let old = Date(timeIntervalSince1970: 1_500_000_000)
        try FileManager.default.setAttributes([.creationDate: old], ofItemAtPath: a.path)
        try CoordinatedText.write("改了一个字", to: a)
        #expect((try FileManager.default.attributesOfItem(atPath: a.path)[.creationDate] as? Date) == old)
        #expect(try String(contentsOf: a, encoding: .utf8) == "改了一个字")
    }

    @Test func folio_json坏了_改的时候报错不覆盖() throws {
        let a = try store.createSheet(in: root)
        let file = root.appendingPathComponent(".folio.json")
        try Data("{ 坏了".utf8).write(to: file)
        #expect(throws: (any Error).self) { try store.updateSheetMeta(a) { $0["favorite"] = true } }
        #expect(try String(contentsOf: file, encoding: .utf8) == "{ 坏了")
        // 没有这个文件：从空的开始
        try FileManager.default.removeItem(at: file)
        try store.updateSheetMeta(a) { $0["favorite"] = true }
        #expect(SheetMeta(store.sheetMeta(a)).favorite)
    }

    @Test func 废纸篓里单篇彻底删除_别的还在() throws {
        let a = try store.renameSheetToTitle(try store.createSheet(in: root), title: "甲")
        let b = try store.renameSheetToTitle(try store.createSheet(in: root), title: "乙")
        try store.trash(a)
        try store.trash(b)
        let items = store.trashedItems()
        try store.deleteFromTrash(items.first { $0.name == "甲.md" }!)
        #expect(store.trashedItems().map(\.name) == ["乙.md"])
        let slots = try FileManager.default.contentsOfDirectory(atPath: store.trashFolder.path).filter { $0 != "index.json" }
        #expect(slots.count == 1)
        #expect(try store.restore(store.trashedItems()[0]) == b)
    }

    @Test func 删分组也进废纸篓_整个能恢复() throws {
        let sub = try store.createFolder(in: root, name: "卷一")
        _ = try store.createSheet(in: sub)
        try store.trash(sub)
        #expect(try LibraryScanner.contents(of: root).folders.isEmpty)
        let restored = try store.restore(store.trashedItems()[0])
        #expect(try names(restored) == ["无标题.md"])
        #expect(try LibraryScanner.contents(of: root).folders.map(\.lastPathComponent) == ["卷一"])
    }

    @Test func 原来的分组没了_恢复到根() throws {
        let sub = try store.createFolder(in: root, name: "卷一")
        let a = try store.createSheet(in: sub)
        try store.trash(a)
        try FileManager.default.removeItem(at: sub)
        let restored = try store.restore(store.trashedItems()[0])
        #expect(restored.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL)
    }

    @Test func 废纸篓不出现在文稿库里() throws {
        try store.trash(try store.createSheet(in: root))
        #expect(try LibraryScanner.contents(of: root).folders.isEmpty)
    }

    @Test func 不认识的manifest字段原样保留() throws {
        let json = #"{"order": ["a.md"], "group": {"countingGoal": 3}, "glued": [["a.md", "b.md"]], "sheets": {}}"#
        try json.write(to: root.appendingPathComponent(".folio.json"), atomically: true, encoding: .utf8)
        try "a".write(to: root.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)
        _ = try store.createSheet(in: root)
        let m = try manifest(root)
        #expect((m["group"] as? [String: Any])?["countingGoal"] as? Int == 3)
        #expect(m["glued"] != nil)
    }
}
