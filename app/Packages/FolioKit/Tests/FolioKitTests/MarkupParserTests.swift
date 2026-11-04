import Foundation
import Testing
@testable import FolioKit

private func r(_ location: Int, _ length: Int) -> NSRange { NSRange(location: location, length: length) }

@Suite("块")
struct BlockTests {
    @Test func 普通段落没有块标记() {
        #expect(MarkupParser.parse(line: "她进窗口来。") == LineMarkup(block: .paragraph))
    }

    @Test func 标题带空格() {
        let m = MarkupParser.parse(line: "## 触发场景")
        #expect(m.block == .heading(level: 2))
        #expect(m.marker == r(0, 3))
    }

    @Test func 标题不带空格也算_Ulysses里有近两千处() {
        let m = MarkupParser.parse(line: "###第一章")
        #expect(m.block == .heading(level: 3))
        #expect(m.marker == r(0, 3))
    }

    @Test func 七个井号不是标题() {
        #expect(MarkupParser.parse(line: "####### 太多").block == .paragraph)
    }

    @Test func 引用() {
        let m = MarkupParser.parse(line: "> sage，不要回避我")
        #expect(m.block == .blockquote)
        #expect(m.marker == r(0, 2))
    }

    @Test func 无序列表含缩进() {
        let m = MarkupParser.parse(line: "  - 第二层")
        #expect(m.block == .unorderedList)
        #expect(m.marker == r(0, 4))
        #expect(MarkupParser.parse(line: "* 星号").block == .unorderedList)
        #expect(MarkupParser.parse(line: "+ 加号").block == .unorderedList)
    }

    @Test func 有序列表() {
        let m = MarkupParser.parse(line: "   12. 第十二条")
        #expect(m.block == .orderedList)
        #expect(m.marker == r(0, 7))
    }

    @Test func 分隔线() {
        #expect(MarkupParser.parse(line: "----").block == .divider)
        #expect(MarkupParser.parse(line: "---").block == .divider)
        #expect(MarkupParser.parse(line: "***").block == .divider)
    }

    @Test func 减号后跟文字是列表不是分隔线() {
        #expect(MarkupParser.parse(line: "- ---").block == .unorderedList)
    }

    @Test func 注释行() {
        #expect(MarkupParser.parse(line: "<!-- （沈青舟意识到……） -->").block == .comment)
    }

    @Test func 表格行() {
        #expect(MarkupParser.parse(line: "| 分类 | 检查项目 |").block == .table)
        #expect(MarkupParser.parse(line: "| --- | :---: |").block == .table)
    }
}

@Suite("代码块")
struct CodeBlockTests {
    @Test func 围栏和里面的行() {
        let lines = MarkupParser.parse(document: "```python\nprint(\"**不是加粗**\")\n```\n**加粗**")
        #expect(lines.map(\.block) == [.codeFence, .code, .codeFence, .paragraph])
        #expect(lines[1].inlines.isEmpty)
        #expect(lines[3].inlines.map(\.kind) == [.strong])
    }

    @Test func 没关上的代码块一直到文末() {
        let lines = MarkupParser.parse(document: "```\na\nb")
        #expect(lines.map(\.block) == [.codeFence, .code, .code])
    }

    @Test func 整篇按行切_空行也是一行() {
        #expect(MarkupParser.parse(document: "a\n\nb").count == 3)
        #expect(MarkupParser.parse(document: "").count == 1)
    }
}

@Suite("行内")
struct InlineTests {
    @Test func 加粗() {
        let m = MarkupParser.parse(line: "这是**加粗**的")
        #expect(m.inlines == [InlineSpan(kind: .strong, range: r(2, 6), markup: [r(2, 2), r(6, 2)])])
    }

    @Test func 下划线加粗() {
        #expect(MarkupParser.parse(line: "__粗__").inlines.map(\.kind) == [.strong])
    }

    @Test func 斜体两种写法() {
        #expect(MarkupParser.parse(line: "*斜*").inlines == [InlineSpan(kind: .emphasis, range: r(0, 3), markup: [r(0, 1), r(2, 1)])])
        #expect(MarkupParser.parse(line: "_斜_").inlines.map(\.kind) == [.emphasis])
    }

    @Test func 加粗里面的斜体都认() {
        let kinds = MarkupParser.parse(line: "**粗*斜*粗**").inlines.map(\.kind)
        #expect(kinds.contains(.strong))
        #expect(kinds.contains(.emphasis))
    }

    @Test func 行内代码里面不再解析() {
        let m = MarkupParser.parse(line: "看`**x**`这里")
        #expect(m.inlines == [InlineSpan(kind: .code, range: r(1, 7), markup: [r(1, 1), r(7, 1)])])
    }

    @Test func 没关上的加粗不算() {
        #expect(MarkupParser.parse(line: "**加粗").inlines.isEmpty)
    }

    @Test func 删除线_高亮_脚注() {
        #expect(MarkupParser.parse(line: "~~删~~").inlines.map(\.kind) == [.strikethrough])
        #expect(MarkupParser.parse(line: "==亮==").inlines.map(\.kind) == [.highlight])
        #expect(MarkupParser.parse(line: "正文[^1]").inlines == [InlineSpan(kind: .footnoteRef, range: r(2, 4), markup: [r(2, 2), r(5, 1)])])
    }

    @Test func 链接_文字留着网址淡化() {
        let m = MarkupParser.parse(line: "摘自[牽牛花](https://a.b)的")
        #expect(m.inlines == [InlineSpan(kind: .link, range: r(2, 18), markup: [r(2, 1), r(6, 14)])])
    }

    @Test func 图片() {
        let m = MarkupParser.parse(line: "![图](assets/a.png)")
        #expect(m.inlines == [InlineSpan(kind: .image, range: r(0, 18), markup: [r(0, 2), r(3, 15)])])
    }

    @Test func 行内注释() {
        #expect(MarkupParser.parse(line: "a<!-- 注 -->b").inlines.map(\.kind) == [.comment])
    }

    @Test func 反斜杠转义_反斜杠变淡_后面的字不当标记() {
        let m = MarkupParser.parse(line: #"\[19:03] \*不是斜体*"#)
        #expect(m.inlines.filter { $0.kind == .escape }.map(\.markup) == [[r(0, 1)], [r(9, 1)]])
        #expect(!m.inlines.contains { $0.kind == .emphasis })
    }

    @Test func 范围按UTF16计_表情占两格() {
        let m = MarkupParser.parse(line: "😀**a**")
        #expect(m.inlines == [InlineSpan(kind: .strong, range: r(2, 5), markup: [r(2, 2), r(5, 2)])])
    }

    @Test func 标题里的加粗范围相对行首() {
        let m = MarkupParser.parse(line: "# **大**")
        #expect(m.inlines == [InlineSpan(kind: .strong, range: r(2, 5), markup: [r(2, 2), r(5, 2)])])
    }
}
