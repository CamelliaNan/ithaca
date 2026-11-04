import Foundation
import Testing
@testable import FolioKit

@Suite("弯引号、补上结尾标记")
struct TypographyTests {
    /// 整篇换（没选中）
    func curl(_ text: String) -> String {
        guard let e = MarkupEditor.apply(.curlyQuotes, text: text, selection: NSRange(location: 0, length: 0)) else { return text }
        return (text as NSString).replacingCharacters(in: e.range, with: e.replacement)
    }

    @Test func 中文对话_一开一合() {
        #expect(curl(#"他说："你好。"她没回头。"#) == "他说：“你好。”她没回头。")
        #expect(curl(#""第一句"和"第二句""#) == "“第一句”和“第二句”")
        // 每段重新数
        #expect(curl("\"开了没合\n\"新的一段\"") == "“开了没合\n“新的一段”")
    }

    @Test func 英文_撇号和单引号() {
        #expect(curl(#"She said "don't" and 'maybe'."#) == "She said “don’t” and ‘maybe’.")
        #expect(curl("the students' work") == "the students’ work")
        #expect(curl("it's 'quoted' here") == "it’s ‘quoted’ here")
    }

    @Test func 代码公式链接地址转义不动() {
        #expect(curl(#"看 `"x"` 和 "y""#) == "看 `\"x\"` 和 “y”")
        #expect(curl("```\nlet s = \"a\"\n```\n\"外面\"") == "```\nlet s = \"a\"\n```\n“外面”")
        #expect(curl(#"[文字](https://a.com "标题") 和 "引号""#) == "[文字](https://a.com \"标题\") 和 “引号”")
        #expect(curl(#"\"不换\" 但 "换""#) == "\\\"不换\\\" 但 “换”")
        #expect(curl(#"公式 $"x"$ 外面 "y""#) == "公式 $\"x\"$ 外面 “y”")
        #expect(curl("<!-- \"批注\" -->") == "<!-- \"批注\" -->")
    }

    @Test func 只换选中的_开合从段首数_光标不动() throws {
        let text = #""一" "二" "三""#
        let ns = text as NSString
        let sel = ns.range(of: #""二""#)
        let e = try #require(MarkupEditor.apply(.curlyQuotes, text: text, selection: sel))
        #expect(ns.replacingCharacters(in: e.range, with: e.replacement) == #""一" “二” "三""#)
        #expect(e.selection == sel)
    }

    @Test func 没有直引号_不改() {
        #expect(MarkupEditor.apply(.curlyQuotes, text: "“已经是弯的”，没有别的", selection: NSRange(location: 0, length: 0)) == nil)
    }

    /// 光标在 | 处按 Esc：返回补完以后的文字（光标还是 |），没有可补的返回 nil
    func close(_ marked: String) -> String? {
        let cursor = (marked as NSString).range(of: "|").location
        let text = (marked as NSString).replacingCharacters(in: NSRange(location: cursor, length: 1), with: "")
        guard let e = MarkupEditor.apply(.closeMarkup, text: text, selection: NSRange(location: cursor, length: 0)) else { return nil }
        let out = (text as NSString).replacingCharacters(in: e.range, with: e.replacement) as NSString
        return out.replacingCharacters(in: e.selection, with: "|")
    }

    @Test func 补上结尾标记() {
        #expect(close("这是**加粗|") == "这是**加粗**|")
        #expect(close("**粗*斜|") == "**粗*斜***|")
        #expect(close("~~删掉|") == "~~删掉~~|")
        #expect(close("==高亮|") == "==高亮==|")
        #expect(close("_斜体|") == "_斜体_|")
        #expect(close("看 `code *x|") == "看 `code *x`|")
        #expect(close("- 列表项 *斜|") == "- 列表项 *斜*|")
        #expect(close("# 标题里 **粗|") == "# 标题里 **粗**|")
        #expect(close("第一行**不算\n第二行 *斜|") == "第一行**不算\n第二行 *斜*|")
        #expect(close("**一**和**二|，后面还有字") == "**一**和**二**|，后面还有字")
    }

    @Test func 没有要补的() {
        #expect(close("已经**合上**了|") == nil)
        #expect(close("**粗|体**") == nil)
        #expect(close("**|") == nil)
        #expect(close("a * b|") == nil)
        #expect(close("snake_case_word|") == nil)
        #expect(close("价格 2 * 3 == 6|") == nil)
        #expect(close("转义的 \\*不是|") == nil)
        #expect(close("```\n**代码里|\n```") == nil)
        #expect(close("<!-- **批注里| -->") == nil)
    }
}
