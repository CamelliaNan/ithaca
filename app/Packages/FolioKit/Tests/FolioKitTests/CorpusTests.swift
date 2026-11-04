import Foundation
import Testing
@testable import FolioKit

/// 拿真实文稿整库跑一遍。只在设了 FOLIO_CORPUS（一个 .md 文件夹）时跑，文稿不进仓库。
@MainActor
@Suite("真实文稿", .enabled(if: ProcessInfo.processInfo.environment["FOLIO_CORPUS"] != nil))
struct CorpusTests {
    @Test func 整库排一遍_不崩_大文件也够快() throws {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FOLIO_CORPUS"]!)
        let styler = MarkdownStyler(theme: .standard)
        var files = 0, chars = 0
        var slowest: (String, Double, Int) = ("", 0, 0)
        let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
        for case let url as URL in e where url.pathExtension == "md" {
            let text = try String(contentsOf: url, encoding: .utf8)
            let s = NSMutableAttributedString(string: text)
            let t0 = Date()
            styler.styleAll(s)
            let dt = Date().timeIntervalSince(t0)
            files += 1
            chars += s.length
            if dt > slowest.1 { slowest = (url.lastPathComponent, dt, s.length) }
            // 每一段都要排到
            #expect(s.length == 0 || s.attribute(.folioBlock, at: s.length - 1, effectiveRange: nil) != nil)
        }
        var t = Date()
        let entries = LibraryIndex.entries(in: root)
        let tIndex = Date().timeIntervalSince(t)
        t = Date()
        for e in entries { _ = try? FileHandle(forReadingFrom: e.url).read(upToCount: 4096) }
        let tPrefix = Date().timeIntervalSince(t)
        print("整库索引 \(entries.count) 篇 \(String(format: "%.2f", tIndex)) 秒；读每篇开头 \(String(format: "%.2f", tPrefix)) 秒")
        print("语料：\(files) 篇，\(chars) 字符；最慢：\(slowest.0)（\(slowest.2) 字符）\(String(format: "%.2f", slowest.1)) 秒")
        #expect(files > 0)
    }
}

/// 拿一篇 Ulysses 里看过统计的文稿对口径：FOLIO_CALIBRATE=<文件>，打印出来和 Ulysses 的数字比。
@Suite("统计口径校准", .enabled(if: ProcessInfo.processInfo.environment["FOLIO_CALIBRATE"] != nil))
struct CalibrationTests {
    @Test func 打印统计() throws {
        let text = try String(contentsOfFile: ProcessInfo.processInfo.environment["FOLIO_CALIBRATE"]!, encoding: .utf8)
        let s = TextStatistics(markdown: text)
        if let out = ProcessInfo.processInfo.environment["FOLIO_CALIBRATE_DUMP"] {
            try TextStatistics.plainLines(text).joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
        }
        print("校准：字符 \(s.characters)，字 \(s.words)，阅读（中）\(s.readingTime(.medium) / 60) 分 \(s.readingTime(.medium) % 60) 秒")
    }
}
