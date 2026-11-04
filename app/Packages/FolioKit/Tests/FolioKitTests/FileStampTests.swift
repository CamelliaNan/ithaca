import Foundation
import Testing
@testable import FolioKit

@Suite("文件指纹（监视器认没改动）")
struct FileStampTests {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("stamp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    @Test func 克隆出去源文件不算改动() throws {
        let a = folder.appendingPathComponent("一篇.md")
        try Data("正文".utf8).write(to: a)
        let before = try #require(FileStamp(a))
        let backup = folder.appendingPathComponent("备份", isDirectory: true)
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: a, to: backup.appendingPathComponent("一篇.md"))
        #expect(FileStamp(a) == before)
    }

    @Test func 改了内容就不一样() throws {
        let a = folder.appendingPathComponent("一篇.md")
        try Data("正文".utf8).write(to: a)
        let before = try #require(FileStamp(a))
        try Data("改过的正文".utf8).write(to: a)
        #expect(FileStamp(a) != before)
        // 同样长度也认得出（修改时间变了）
        let same = try #require(FileStamp(a))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: a.path)
        #expect(FileStamp(a) != same)
    }

    @Test func 没了是nil() {
        #expect(FileStamp(folder.appendingPathComponent("没有.md")) == nil)
    }

    @Test func 扫一遍_含隐藏文件_跳过git() throws {
        let group = folder.appendingPathComponent("组", isDirectory: true)
        try FileManager.default.createDirectory(at: group.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: group.appendingPathComponent("一篇.md"))
        try Data("{}".utf8).write(to: group.appendingPathComponent(".folio.json"))
        try Data("ref".utf8).write(to: group.appendingPathComponent(".git/HEAD"))
        let stamps = FileStamp.scan([folder])
        let base = folder.standardizedFileURL.path
        #expect(stamps[base] != nil)
        #expect(stamps[base + "/组"] != nil)
        #expect(stamps[base + "/组/一篇.md"] != nil)
        #expect(stamps[base + "/组/.folio.json"] != nil)
        #expect(stamps[base + "/组/.git/HEAD"] == nil)
        #expect(stamps[group.appendingPathComponent("一篇.md").standardizedFileURL.path] == FileStamp(group.appendingPathComponent("一篇.md")))
    }
}
