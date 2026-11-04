import Foundation
import Testing
@testable import FolioKit

@Suite("大纲")
struct OutlineTests {
    @Test func 标题按层级_带位置() {
        let text = "# 第一章\n正文\n## 一节\n\n### 小节"
        let o = DocumentOutline(markdown: text)
        #expect(o.headings.map(\.level) == [1, 2, 3])
        #expect(o.headings.map(\.title) == ["第一章", "一节", "小节"])
        let ns = text as NSString
        #expect(o.headings.map(\.range.location) == [0, ns.range(of: "## 一节").location, ns.range(of: "### 小节").location])
    }

    @Test func 代码块里的井号不是标题() {
        #expect(DocumentOutline(markdown: "```\n# 不是\n```\n# 是").headings.map(\.title) == ["是"])
    }

    @Test func 标题里的标记去掉() {
        #expect(DocumentOutline(markdown: "## **加粗**的[链接](u)").headings.first?.title == "加粗的链接")
    }

    @Test func 链接_文字和网址() {
        let o = DocumentOutline(markdown: "看[维基](https://w.org)和[空]()\n![图](a.png)")
        #expect(o.links.map(\.text) == ["维基", "空"])
        #expect(o.links.map(\.url) == ["https://w.org", ""])
    }

    @Test func 范围是整篇里的UTF16位置() {
        let text = "😀\n# 题"
        #expect(DocumentOutline(markdown: text).headings.first?.range.location == 3)
    }
}
