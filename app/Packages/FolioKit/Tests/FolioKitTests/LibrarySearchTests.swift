import Foundation
import Testing
@testable import FolioKit

@Suite("搜索")
struct LibrarySearchTests {
    let docs: [URL: String] = [
        URL(fileURLWithPath: "/lib/青石巷.md"): "# 青石巷\n沈青舟在巷口。",
        URL(fileURLWithPath: "/lib/笔记.md"): "# 笔记\n今天读了青石巷，**林远山**很好看。",
        URL(fileURLWithPath: "/lib/无关.md"): "# 无关\n什么都没有。",
        URL(fileURLWithPath: "/lib/English.md"): "# Notes\nThe Quick brown fox.",
    ]

    func search(_ q: String) -> [SearchHit] {
        LibrarySearch.search(q, in: Array(docs.keys).sorted { $0.path < $1.path }) { docs[$0] }
    }

    @Test func 标题命中排在正文命中前面() {
        #expect(search("青石巷").map(\.title) == ["青石巷", "笔记"])
        #expect(search("青石巷").map(\.inTitle) == [true, false])
    }

    @Test func 多个词都要命中() {
        #expect(search("青石巷 林远山").map(\.title) == ["笔记"])
        #expect(search("青石巷 不存在").isEmpty)
    }

    @Test func 正文命中给一段上下文_去掉标记() {
        let hit = search("林远山").first!
        #expect(hit.snippet.contains("林远山"))
        #expect(!hit.snippet.contains("**"))
    }

    @Test func 英文不分大小写() {
        #expect(search("quick").map(\.title) == ["Notes"])
    }

    @Test func 空查询没有结果() {
        #expect(search("  ").isEmpty)
    }

    @Test func 命中位置是原文里的位置_点了能跳过去() {
        let hit = search("林远山").first!
        let text = docs[hit.url]! as NSString
        #expect(text.substring(with: hit.range) == "林远山")
    }
}
