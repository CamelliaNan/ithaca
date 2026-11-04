import Foundation
import Testing
@testable import FolioKit

private let cal: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    return c
}()

private func day(_ s: String) -> Date {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = cal.timeZone
    f.dateFormat = s.count > 10 ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd"
    return f.date(from: s)!
}

private func entry(_ name: String, keywords: [String] = [], created: String = "2026-09-01", modified: String = "2026-10-01") -> SheetEntry {
    var meta = SheetMeta([:])
    meta.keywords = keywords
    return SheetEntry(url: URL(fileURLWithPath: "/lib/\(name).md"), meta: meta, created: day(created), modified: day(modified))
}

@Suite("过滤器条件")
struct FilterMatchTests {
    let now = day("2026-10-08 15:00")

    func match(_ f: SheetFilter, _ e: SheetEntry, text: String = "") -> Bool {
        f.matches(e, text: { text }, now: now, calendar: cal)
    }

    @Test func 全文包含_不分大小写() {
        let f = SheetFilter(name: "x", conditions: [.text(.contains, "Apple", .fullText)])
        #expect(match(f, entry("a"), text: "# 标题\nan apple a day"))
        #expect(!match(f, entry("a"), text: "banana"))
    }

    @Test func 标题_只看第一行() {
        let f = SheetFilter(name: "x", conditions: [.text(.contains, "计都", .title)])
        #expect(match(f, entry("a"), text: "## 计都篇\n正文"))
        #expect(!match(f, entry("a"), text: "## 别的\n计都"))
    }

    @Test func 不包含() {
        let f = SheetFilter(name: "x", conditions: [.text(.doesNotContain, "草稿", .fullText)])
        #expect(match(f, entry("a"), text: "定稿"))
        #expect(!match(f, entry("a"), text: "这是草稿"))
    }

    @Test func 关键词_任一_全部_都没有() {
        let any = SheetFilter(name: "x", conditions: [.keywords(.any, ["初稿", "灵感"])])
        let all = SheetFilter(name: "x", conditions: [.keywords(.all, ["初稿", "灵感"])])
        let none = SheetFilter(name: "x", conditions: [.keywords(.none, ["初稿", "灵感"])])
        let e1 = entry("a", keywords: ["初稿"])
        let e2 = entry("b", keywords: ["初稿", "灵感", "第一卷"])
        let e3 = entry("c", keywords: ["第一卷"])
        #expect(match(any, e1) && match(any, e2) && !match(any, e3))
        #expect(!match(all, e1) && match(all, e2) && !match(all, e3))
        #expect(!match(none, e1) && !match(none, e2) && match(none, e3))
    }

    @Test func 最近几天修改过_含今天() {
        let f = SheetFilter(name: "x", conditions: [.date(.modified, .lastDays(7))])
        #expect(match(f, entry("a", modified: "2026-10-02 00:30")))
        #expect(!match(f, entry("a", modified: "2026-10-01 23:59")))
    }

    @Test func 创建日期在某两天之间_含两头() {
        let f = SheetFilter(name: "x", conditions: [.date(.created, .between(day("2026-09-01"), day("2026-09-30")))])
        #expect(match(f, entry("a", created: "2026-09-30 23:00")))
        #expect(match(f, entry("a", created: "2026-09-01 00:00")))
        #expect(!match(f, entry("a", created: "2026-10-01 00:10")))
    }

    @Test func 全部满足_或者任一满足() {
        let conds: [SheetFilter.Condition] = [.keywords(.any, ["初稿"]), .text(.contains, "计都", .fullText)]
        let all = SheetFilter(name: "x", matchAll: true, conditions: conds)
        let any = SheetFilter(name: "x", matchAll: false, conditions: conds)
        let e = entry("a", keywords: ["初稿"])
        #expect(!match(all, e, text: "司凤"))
        #expect(match(any, e, text: "司凤"))
        #expect(match(all, e, text: "计都"))
    }

    @Test func 没有条件就是全都要() {
        #expect(match(SheetFilter(name: "x", conditions: []), entry("a")))
    }

    @Test func 用不到正文时不读正文() {
        let f = SheetFilter(name: "x", conditions: [.keywords(.any, ["初稿"])])
        var read = false
        _ = f.matches(entry("a", keywords: ["初稿"]), text: { read = true; return "" }, now: now, calendar: cal)
        #expect(!read)
    }

    @Test func 存进清单再读回来() {
        let f = SheetFilter(name: "第一卷待改", matchAll: false, conditions: [
            .text(.doesNotContain, "TODO", .title),
            .keywords(.all, ["初稿", "待改"]),
            .date(.modified, .lastDays(30)),
            .date(.created, .between(day("2026-09-01"), day("2026-09-30"))),
        ])
        #expect(SheetFilter(f.dictionary(calendar: cal), calendar: cal) == f)
    }
}

@Suite("过滤器存取和运行")
struct FilterStoreTests {
    @Test func 存在所在组的清单里_只看这个组和子分组() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("folio-filter-\(UUID().uuidString)")
        let novel = root.appendingPathComponent("小说", isDirectory: true)
        let vol = novel.appendingPathComponent("第一卷", isDirectory: true)
        try FileManager.default.createDirectory(at: vol, withIntermediateDirectories: true)
        try "计都出场".write(to: vol.appendingPathComponent("一.md"), atomically: true, encoding: .utf8)
        try "司凤".write(to: vol.appendingPathComponent("二.md"), atomically: true, encoding: .utf8)
        try "计都外传".write(to: root.appendingPathComponent("外面.md"), atomically: true, encoding: .utf8)
        let store = LibraryStore(root: root)

        var f = SheetFilter(name: "有计都", conditions: [.text(.contains, "计都", .fullText)])
        try store.saveFilter(f, in: novel)
        #expect(store.filters(in: novel) == [f])
        let hits = FilterRunner.run(f, under: novel) { try? String(contentsOf: $0, encoding: .utf8) }
        #expect(hits.map(\.url.lastPathComponent) == ["一.md"])

        f.name = "计都"
        try store.saveFilter(f, in: novel)
        #expect(store.filters(in: novel).map(\.name) == ["计都"])
        try store.deleteFilter(id: f.id, in: novel)
        #expect(store.filters(in: novel).isEmpty)
    }

    @Test func 全库所有过滤器() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("folio-filter-\(UUID().uuidString)")
        let novel = root.appendingPathComponent("小说", isDirectory: true)
        try FileManager.default.createDirectory(at: novel, withIntermediateDirectories: true)
        let store = LibraryStore(root: root)
        try store.saveFilter(SheetFilter(name: "全库", conditions: []), in: root)
        try store.saveFilter(SheetFilter(name: "小说里", conditions: []), in: novel)
        let all = store.allFilters()
        #expect(Set(all.map(\.filter.name)) == ["全库", "小说里"])
        #expect(all.first { $0.filter.name == "小说里" }?.folder.lastPathComponent == "小说")
    }
}
