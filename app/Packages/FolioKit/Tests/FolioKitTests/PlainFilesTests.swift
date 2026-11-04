import Foundation
import Testing
@testable import FolioKit

@Suite("外部文件夹")
struct PlainFilesTests {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ext-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    @Test func 新建不写folio_json() throws {
        let a = try PlainFiles.createSheet(in: folder)
        #expect(a.lastPathComponent == "无标题.md")
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(".folio.json").path))
        #expect(try PlainFiles.createSheet(in: folder).lastPathComponent == "无标题 (2).md")
    }

    @Test func 按标题改名_只动文件() throws {
        let a = try PlainFiles.createSheet(in: folder)
        let b = try PlainFiles.renameToTitle(a, title: "周计划")
        #expect(b.lastPathComponent == "周计划.md")
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(".folio.json").path))
    }

    @Test func 外部文件夹里删进系统废纸篓_清单里那条也去掉() throws {
        let store = LibraryStore(root: folder)
        let a = try store.createSheet(in: folder)
        let b = try store.createSheet(in: folder)
        try store.updateSheetMeta(a) { $0["favorite"] = true }
        try store.glue([b, a])
        try store.trashToSystem(a)
        #expect(!FileManager.default.fileExists(atPath: a.path))
        let m = store.readManifest(folder)
        #expect((m["order"] as? [String]) == [b.lastPathComponent])
        #expect(((m["sheets"] as? [String: Any]) ?? [:])[a.lastPathComponent] == nil)
        #expect(store.glueClusters(in: folder).isEmpty)
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func 移到系统废纸篓() throws {
        let a = try PlainFiles.createSheet(in: folder)
        try PlainFiles.trash(a)
        #expect(!FileManager.default.fileExists(atPath: a.path))
    }
}

@Suite("协调读写")
struct CoordinatedTextTests {
    @Test func 写了能读回来_中文不乱() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).md")
        try CoordinatedText.write("# 标题\n正文😀", to: url)
        #expect(try CoordinatedText.read(url) == "# 标题\n正文😀")
    }
}
