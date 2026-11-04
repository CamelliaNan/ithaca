import Foundation
import Testing
@testable import FolioKit

/// 改名、移动、组改名、合并、恢复之后，链接和图片跟着改对。
@Suite("链接跟着改")
struct LinkMaintenanceTests {
    let root: URL
    let store: LibraryStore

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("folio-links-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = LibraryStore(root: root)
    }

    func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    func sheet(_ folder: URL, _ name: String, _ text: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func read(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    func modified(_ url: URL) throws -> Date { try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate! }

    func setModified(_ url: URL, _ date: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    @Test func 改名_链到它的跟着改_那篇的修改时间不变() throws {
        let novel = try folder("小说")
        let b = try sheet(novel, "第二章.md", "# 第二章\n")
        let a = try sheet(novel, "第一章.md", "下接[第二章](第二章.md#打斗)。\n")
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try setModified(a, old)

        let renamed = try store.renameSheetToTitle(b, title: "第二章 重逢")
        #expect(renamed.lastPathComponent == "第二章 重逢.md")
        #expect(try read(a) == "下接[第二章](第二章%20重逢.md#打斗)。\n")
        #expect(try modified(a) == old)
    }

    @Test func 移到别的组_别处的链接和它自己的链接都重算() throws {
        let one = try folder("第一卷"), two = try folder("第二卷"), lore = try folder("设定")
        let person = try sheet(lore, "人物.md", "# 人物\n")
        let b = try sheet(one, "第二章.md", "见[人物](../设定/人物.md)和[第一章](第一章.md)\n")
        let a = try sheet(one, "第一章.md", "[下一章](第二章.md)\n")
        _ = person

        let moved = try store.moveSheet(b, to: two, at: 0)
        #expect(try read(a) == "[下一章](../第二卷/第二章.md)\n")
        #expect(try read(moved) == "见[人物](../设定/人物.md)和[第一章](../第一卷/第一章.md)\n")
    }

    @Test func 组改名_外面链进来的改_里面互相链的不动() throws {
        let vol = try folder("第一卷")
        let c1 = try sheet(vol, "第一章.md", "[二](第二章.md)\n")
        try sheet(vol, "第二章.md", "x\n")
        let outside = try sheet(root, "目录.md", "[一](第一卷/第一章.md#开头)\n")

        let renamed = try store.renameFolder(vol, to: "第一卷 初见")
        #expect(try read(outside) == "[一](第一卷%20初见/第一章.md#开头)\n")
        #expect(try read(renamed.appendingPathComponent(c1.lastPathComponent)) == "[二](第二章.md)\n")
    }

    @Test func 图片跟着文稿搬到新组的assets() throws {
        let one = try folder("甲"), two = try folder("乙")
        let assets = one.appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: assets.appendingPathComponent("图.png"))
        let s = try sheet(one, "有图.md", "看图\n![](assets/图.png)\n")

        let moved = try store.moveSheet(s, to: two, at: 0)
        #expect(try read(moved) == "看图\n![](assets/图.png)\n")
        #expect(FileManager.default.fileExists(atPath: two.appendingPathComponent("assets/图.png").path))
        #expect(!FileManager.default.fileExists(atPath: assets.appendingPathComponent("图.png").path))
    }

    @Test func 别的篇也在用的图片_复制一份_那篇不受影响() throws {
        let one = try folder("甲"), two = try folder("乙")
        let assets = one.appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: assets.appendingPathComponent("共用.png"))
        let s = try sheet(one, "搬走的.md", "![](assets/共用.png)\n")
        let stay = try sheet(one, "留下的.md", "![](assets/共用.png)\n")

        let moved = try store.moveSheet(s, to: two, at: 0)
        #expect(try read(moved) == "![](assets/共用.png)\n")
        #expect(try read(stay) == "![](assets/共用.png)\n")
        #expect(FileManager.default.fileExists(atPath: assets.appendingPathComponent("共用.png").path))
        #expect(FileManager.default.fileExists(atPath: two.appendingPathComponent("assets/共用.png").path))
    }

    @Test func 新组里已有同名图片_改名不覆盖() throws {
        let one = try folder("甲"), two = try folder("乙")
        for f in [one, two] {
            try FileManager.default.createDirectory(at: f.appendingPathComponent("assets"), withIntermediateDirectories: true)
        }
        try Data([1]).write(to: one.appendingPathComponent("assets/图.png"))
        try Data([9]).write(to: two.appendingPathComponent("assets/图.png"))
        let s = try sheet(one, "有图.md", "![](assets/图.png)\n")

        let moved = try store.moveSheet(s, to: two, at: 0)
        #expect(try read(moved) == "![](assets/图-2.png)\n")
        #expect(try Data(contentsOf: two.appendingPathComponent("assets/图.png")) == Data([9]))
        #expect(try Data(contentsOf: two.appendingPathComponent("assets/图-2.png")) == Data([1]))
    }

    @Test func 合并_链到被合进来的那篇的改成合成的这篇() throws {
        let vol = try folder("卷")
        let a = try sheet(vol, "甲.md", "# 甲\n")
        let b = try sheet(vol, "乙.md", "# 乙\n## 打斗\n")
        let other = try sheet(root, "笔记.md", "[打斗](卷/乙.md#打斗)\n")

        _ = try store.merge([a, b])
        #expect(try read(other) == "[打斗](卷/甲.md#打斗)\n")
    }

    @Test func 废纸篓放回别处_链接跟过去() throws {
        let vol = try folder("卷")
        let s = try sheet(vol, "某篇.md", "x\n")
        let note = try sheet(root, "笔记.md", "[某篇](卷/某篇.md)\n")
        try store.trash(s)
        try store.trash(vol)  // 原来的组也没了：放回文稿库根
        let item = try #require(store.trashedItems().first { $0.name == "某篇.md" })
        let dest = try store.restore(item)
        #expect(dest.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL)
        #expect(try read(note) == "[某篇](某篇.md)\n")
    }

    @Test func 外部链接和断了的不乱改() throws {
        let vol = try folder("卷")
        let s = try sheet(vol, "某篇.md", "x\n")
        let note = try sheet(root, "笔记.md", "[网](https://x.org) [断](不存在.md) [空]()\n")
        let before = try read(note)
        _ = try store.renameSheetToTitle(s, title: "某篇二")
        #expect(try read(note) == before)
    }

    @Test func 反向链接() throws {
        let vol = try folder("卷")
        let target = try sheet(vol, "人物.md", "# 人物\n")
        try sheet(vol, "第一章.md", "提到[人物](人物.md)\n")
        try sheet(root, "笔记.md", "[人物](卷/人物.md#小传) ![](卷/人物.md)\n")
        try sheet(root, "无关.md", "[别的](卷/别的.md)\n")

        let back = LinkIndex.shared.backlinks(to: target, in: root)
        #expect(Set(back.map(\.source.lastPathComponent)) == ["第一章.md", "笔记.md"])
        #expect(back.first { $0.source.lastPathComponent == "笔记.md" }?.link.fragment == "小传")
    }

    @Test func 小标题改名_链过来的跟着改() throws {
        let vol = try folder("卷")
        let target = try sheet(vol, "人物.md", "# 人物\n## 小传\n[本篇](#小传)\n")
        let note = try sheet(root, "笔记.md", "[小传](卷/人物.md#小传)\n")
        try "# 人物\n## 沈青舟小传\n[本篇](#小传)\n".write(to: target, atomically: true, encoding: .utf8)

        store.retargetHeadings(of: target, renames: ["小传": "沈青舟小传"])
        #expect(try read(note) == "[小传](卷/人物.md#沈青舟小传)\n")
        #expect(try read(target) == "# 人物\n## 沈青舟小传\n[本篇](#沈青舟小传)\n")
    }

    @Test func 改了链接后索引不是旧的() throws {
        let vol = try folder("卷")
        let b = try sheet(vol, "乙.md", "x\n")
        let a = try sheet(vol, "甲.md", "[乙](乙.md)\n")
        #expect(LinkIndex.shared.links(of: a).first?.target.lastPathComponent == "乙.md")
        _ = try store.renameSheetToTitle(b, title: "丙")
        #expect(LinkIndex.shared.links(of: a).first?.target.lastPathComponent == "丙.md")
    }
}
