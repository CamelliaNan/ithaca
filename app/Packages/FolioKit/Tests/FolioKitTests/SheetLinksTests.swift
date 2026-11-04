import Foundation
import Testing
@testable import FolioKit

@Suite("文稿之间的链接")
struct SheetLinksTests {
    let base = URL(fileURLWithPath: "/库/小说/第一卷/第一章.md")

    @Test func 找出链接和图片_带位置() {
        let text = "开头\n见[第二章](第二章.md)和![图](assets/a.png)\n`[代码](x.md)`"
        let o = SheetLinks.occurrences(in: text)
        #expect(o.map(\.label) == ["第二章", "图"])
        #expect(o.map(\.isImage) == [false, true])
        #expect(o.map(\.destination) == ["第二章.md", "assets/a.png"])
        let ns = text as NSString
        #expect(ns.substring(with: o[0].range) == "[第二章](第二章.md)")
        #expect(ns.substring(with: o[0].destinationRange) == "第二章.md")
    }

    @Test func 加粗里的链接也认() {
        let text = "在**[写作须知](写作须知.md)**一文中"
        #expect(SheetLinks.occurrences(in: text).map(\.destination) == ["写作须知.md"])
        let m = MarkupParser.parse(line: text)
        #expect(m.inlines.map(\.kind).contains(.strong))
    }

    @Test func 代码块里的不算() {
        #expect(SheetLinks.occurrences(in: "```\n[a](b.md)\n```\n[c](d.md)").map(\.destination) == ["d.md"])
    }

    @Test func 尖括号和标题() {
        let text = #"[甲](<../组 一/第 1 章.md> "说明")"#
        let o = SheetLinks.occurrences(in: text)
        #expect(o.first?.destination == "../组 一/第 1 章.md")
        #expect((text as NSString).substring(with: o[0].destinationRange) == "<../组 一/第 1 章.md>")
        #expect(SheetLinks.resolve(o[0].destination, from: base)?.url.path == "/库/小说/组 一/第 1 章.md")
    }

    @Test func 目标分类() {
        #expect(SheetLinks.target(of: "https://example.com") == .external("https://example.com"))
        #expect(SheetLinks.target(of: "mailto:a@b.c") == .external("mailto:a@b.c"))
        #expect(SheetLinks.target(of: "") == .empty)
        #expect(SheetLinks.target(of: "#第一节") == .fragment("第一节"))
        #expect(SheetLinks.target(of: "../设定/人物%20小传.md#李%20莲花") == .local(path: "../设定/人物 小传.md", fragment: "李 莲花"))
        #expect(SheetLinks.target(of: "a%23b.md") == .local(path: "a#b.md", fragment: nil))
    }

    @Test func 解析成绝对路径() {
        #expect(SheetLinks.resolve("第二章.md", from: base)?.url.path == "/库/小说/第一卷/第二章.md")
        #expect(SheetLinks.resolve("../../设定/人物.md#小传", from: base)?.url.path == "/库/设定/人物.md")
        #expect(SheetLinks.resolve("../../设定/人物.md#小传", from: base)?.fragment == "小传")
        #expect(SheetLinks.resolve("#开头", from: base)?.url.path == base.path)
        #expect(SheetLinks.resolve("https://x.org", from: base) == nil)
    }

    @Test func 写相对路径_中文原样_空格括号编码() {
        let target = URL(fileURLWithPath: "/库/设定/无标题 (2).md")
        #expect(SheetLinks.destination(from: base, to: target) == "../../设定/无标题%20%282%29.md")
        #expect(SheetLinks.destination(from: base, to: URL(fileURLWithPath: "/库/小说/第一卷/第二章.md")) == "第二章.md")
        #expect(SheetLinks.destination(from: base, to: URL(fileURLWithPath: "/库/小说/第一卷/第二章.md"), heading: "一 节") == "第二章.md#一%20节")
        #expect(SheetLinks.destination(from: base, to: base, heading: "尾声") == "#尾声")
    }

    @Test func 编码再解析回来一样() {
        let target = URL(fileURLWithPath: "/库/组/a#b%c [d] 「中」.md")
        let dest = SheetLinks.destination(from: base, to: target, heading: "第一节 (上)")
        let r = SheetLinks.resolve(dest, from: base)
        #expect(r?.url.path == target.path)
        #expect(r?.fragment == "第一节 (上)")
        // 写出来的链接解析器认得
        let text = "[x](\(dest))"
        #expect(SheetLinks.occurrences(in: text).first?.destination == dest)
    }

    @Test func 改写_目标改名() {
        let text = "见[第二章](第二章.md#打斗)，还有[网](https://x.org)"
        let moved = { (u: URL) in u.path == "/库/小说/第一卷/第二章.md" ? URL(fileURLWithPath: "/库/小说/第一卷/第二章 重逢.md") : nil }
        let out = SheetLinks.rewrite(text, from: base, to: base, moved: moved)
        #expect(out == "见[第二章](第二章%20重逢.md#打斗)，还有[网](https://x.org)")
    }

    @Test func 改写_这篇搬了家_相对链接重算() {
        let text = "[设定](../../设定/人物.md)、[图](assets/a.png)、[外](https://x.org)、[本篇](#尾声)"
        let new = URL(fileURLWithPath: "/库/小说/第二卷/第一章.md")
        let out = SheetLinks.rewrite(text, from: base, to: new, moved: { _ in nil })
        #expect(out == "[设定](../../设定/人物.md)、[图](../第一卷/assets/a.png)、[外](https://x.org)、[本篇](#尾声)")
    }

    @Test func 改写_没变返回nil() {
        #expect(SheetLinks.rewrite("[a](b.md)", from: base, to: base, moved: { _ in nil }) == nil)
        #expect(SheetLinks.rewrite("没有链接", from: base, to: base, moved: { _ in nil }) == nil)
    }

    @Test func 光标处的链接() {
        let text = "前面\n看[第二章](第二章.md)吧"
        let ns = text as NSString
        let inside = ns.range(of: "二章").location
        let o = SheetLinks.occurrence(at: inside, in: text)
        #expect(o?.destination == "第二章.md")
        #expect(o.map { ns.substring(with: $0.range) } == "[第二章](第二章.md)")
        #expect(SheetLinks.occurrence(at: 1, in: text) == nil)
    }

    @Test func 找小标题_原文和宽松() {
        let text = "# 第一章 初见\n正文\n## 沈青舟\n"
        let ns = text as NSString
        #expect(SheetLinks.headingRange(for: "沈青舟", in: text)?.location == ns.range(of: "## 沈青舟").location)
        #expect(SheetLinks.headingRange(for: "第一章-初见", in: text)?.location == 0)
        #expect(SheetLinks.headingRange(for: "没有", in: text) == nil)
    }

    @Test func 小标题改名_按位置对上() {
        #expect(SheetLinks.headingRenames(from: "# 甲\n## 乙\n", to: "# 甲\n## 乙二\n") == ["乙": "乙二"])
        // 加了一个标题：结构变了，不猜
        #expect(SheetLinks.headingRenames(from: "# 甲\n", to: "# 甲\n## 乙\n").isEmpty)
        // 两个标题对调：旧名都还在，不改
        #expect(SheetLinks.headingRenames(from: "# 甲\n# 乙\n", to: "# 乙\n# 甲\n").isEmpty)
    }

    @Test func 尾巴里的目标() {
        #expect(SheetLinks.destination(inTail: "](a.md)") == "a.md")
        #expect(SheetLinks.destination(inTail: #"](<a b.md> "说明")"#) == "a b.md")
        #expect(SheetLinks.destination(inTail: "]()") == "")
    }

    @Test func 反向链接里那句话_去掉标记_太长截一段() {
        let text = "开头\n他想起[小传](人物.md)里写的事。\n"
        let r = (text as NSString).range(of: "[小传](人物.md)")
        #expect(SheetLinks.snippet(around: r, in: text) == "他想起小传里写的事。")
        let long = String(repeating: "很长的前文", count: 30) + "[链](x.md)" + String(repeating: "后文", count: 30)
        let s = SheetLinks.snippet(around: (long as NSString).range(of: "[链](x.md)"), in: long, limit: 40)
        #expect(s.hasPrefix("…") && s.hasSuffix("…") && s.contains("链"))
    }

    @Test func 链到小标题的跟着改名() {
        let target = URL(fileURLWithPath: "/库/小说/第一卷/第二章.md")
        let text = "[a](第二章.md#打斗)、[b](第二章.md#别的)、[c](第三章.md#打斗)"
        let out = SheetLinks.retargetHeadings(text, in: base, target: target, renames: ["打斗": "雨夜打斗"])
        #expect(out == "[a](第二章.md#雨夜打斗)、[b](第二章.md#别的)、[c](第三章.md#打斗)")
    }
}
