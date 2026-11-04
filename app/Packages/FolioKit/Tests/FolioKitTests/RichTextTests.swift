import AppKit
import Foundation
import Testing
@testable import FolioKit

@Suite("粘贴为：带格式的字转 Markdown")
@MainActor
struct RichTextTests {
    func md(_ html: String) -> String {
        RichTextConverter.markdown(from: RichTextConverter.attributed(html: html)!)
    }

    @Test func 加粗斜体删除线链接() {
        let out = md(#"<p>她说<b>明天</b>见<i>好吗</i>，<s>不对</s>，看<a href="https://example.com">这里</a>。</p>"#)
        #expect(out == "她说**明天**见*好吗*，~~不对~~，看[这里](https://example.com/)。" || out == "她说**明天**见*好吗*，~~不对~~，看[这里](https://example.com)。")
    }

    @Test func 标题按字号认() {
        let out = md("<h1>第一章</h1><p>正文一段。</p><h2>第一节</h2><p>又一段。</p>")
        #expect(out.components(separatedBy: "\n") == ["# 第一章", "正文一段。", "## 第一节", "又一段。"])
    }

    @Test func 列表_有序无序和第二层() {
        let out = md("<ul><li>甲</li><li>乙<ul><li>乙一</li></ul></li></ul><ol><li>一</li><li>二</li></ol>")
        #expect(out.components(separatedBy: "\n") == ["- 甲", "- 乙", "\t- 乙一", "1. 一", "2. 二"])
    }

    @Test func 加粗贴着字_空格挪到外面() {
        let out = md("<p>前面<b> 加粗 </b>后面</p>")
        #expect(out == "前面 **加粗** 后面")
    }

    @Test func 等宽字体是行内代码() {
        let out = md("<p>运行 <code>swift test</code> 就行</p>")
        #expect(out == "运行 `swift test` 就行")
    }

    @Test func 认得出网页源码() {
        #expect(RichTextConverter.looksLikeHTML("<p>你好</p>"))
        #expect(!RichTextConverter.looksLikeHTML("a < b 而且 c > d"))
        #expect(!RichTextConverter.looksLikeHTML("普通的字"))
    }

    @Test func 代码块前后补换行() {
        #expect(MarkupEditor.codeBlock("let a = 1", in: "前文", at: 2) == "\n```\nlet a = 1\n```")
        #expect(MarkupEditor.codeBlock("x\n", in: "", at: 0) == "```\nx\n```")
    }
}
