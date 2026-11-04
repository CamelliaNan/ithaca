import Foundation
import Testing
@testable import FolioKit

@Suite("两处开着同一篇：只换改了的那段")
struct TextDiffTests {
    /// 按算出来的改动去改旧文字，应该正好得到新文字。
    private func roundTrip(_ old: String, _ new: String) -> TextDiff.Change? {
        let change = TextDiff.change(from: old, to: new)
        if let change {
            let applied = (old as NSString).replacingCharacters(in: change.range, with: change.replacement)
            #expect(applied == new)
        } else {
            #expect(old == new)
        }
        return change
    }

    @Test func 一样就没有改动() {
        #expect(roundTrip("一样的字", "一样的字") == nil)
    }

    @Test func 中间加字_只换中间() {
        let c = roundTrip("今天天气好", "今天的天气好")
        #expect(c?.range == NSRange(location: 2, length: 0))
        #expect(c?.replacement == "的")
    }

    @Test func 开头和结尾改() {
        #expect(roundTrip("abc", "xbc")?.range == NSRange(location: 0, length: 1))
        #expect(roundTrip("abc", "abx")?.range == NSRange(location: 2, length: 1))
        #expect(roundTrip("", "新的")?.replacement == "新的")
        #expect(roundTrip("全删了", "")?.range == NSRange(location: 0, length: 3))
    }

    @Test func 重复的字不会对错位置() {
        // 「啊啊啊」删掉一个：换掉的长度对就行，结果一字不差
        let c = roundTrip("啊啊啊", "啊啊")
        #expect(c?.range.length == 1)
        #expect(c?.replacement == "")
        _ = roundTrip("aaaa\nbbbb", "aaaa\naaaa\nbbbb")
    }

    @Test func 表情不拆成两半() {
        let c = roundTrip("我😀了", "我😁了")
        #expect(c?.range == NSRange(location: 1, length: 2))
        #expect(c?.replacement == "😁")
        _ = roundTrip("👨‍👩‍👧", "👨‍👩‍👦")
        _ = roundTrip("e", "é")          // e + 组合声调
        _ = roundTrip("é", "e")
        _ = roundTrip("🇨🇳🇯🇵", "🇨🇳🇺🇸")
    }

    @Test func 光标跟着挪() {
        let c = TextDiff.Change(range: NSRange(location: 5, length: 2), replacement: "abcd")   // 多了 2 个
        #expect(TextDiff.adjust(NSRange(location: 3, length: 0), for: c) == NSRange(location: 3, length: 0))   // 前面不动
        #expect(TextDiff.adjust(NSRange(location: 10, length: 1), for: c) == NSRange(location: 12, length: 1)) // 后面跟着挪
        #expect(TextDiff.adjust(NSRange(location: 6, length: 0), for: c) == NSRange(location: 9, length: 0))   // 里面的放到末尾
        #expect(TextDiff.adjust(NSRange(location: 2, length: 10), for: c) == NSRange(location: 2, length: 12)) // 选区包住改动
    }

    @Test func 搬家后路径跟着换() {
        let old = URL(fileURLWithPath: "/库/小说/第一章.md")
        let new = URL(fileURLWithPath: "/库/小说/开头.md")
        #expect(SheetMoves.remap(old, from: old, to: new) == new)
        let other = URL(fileURLWithPath: "/库/小说/第二章.md")
        #expect(SheetMoves.remap(other, from: old, to: new) == other)
        // 组改名：里面的都跟着换；名字只是开头相同的组不算
        let folder = URL(fileURLWithPath: "/库/小说", isDirectory: true)
        let renamed = URL(fileURLWithPath: "/库/长篇", isDirectory: true)
        #expect(SheetMoves.remap(other, from: folder, to: renamed).path == "/库/长篇/第二章.md")
        #expect(SheetMoves.remap(URL(fileURLWithPath: "/库/小说集/a.md"), from: folder, to: renamed).path == "/库/小说集/a.md")
        #expect(SheetMoves.remap(URL(fileURLWithPath: "/库/小说/卷一/a.md"), from: folder, to: renamed).path == "/库/长篇/卷一/a.md")
    }
}
