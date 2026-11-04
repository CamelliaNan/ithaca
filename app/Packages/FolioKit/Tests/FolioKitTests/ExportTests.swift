import Foundation
import Testing
@testable import FolioKit

@Suite("导出 HTML")
struct HTMLExportTests {
    func html(_ md: String) -> String { MarkdownExport.htmlBody(md) }

    @Test func 每行一段_空行不出段() {
        #expect(html("第一段\n\n第二段") == "<p>第一段</p>\n<p>第二段</p>")
    }

    @Test func 标题() {
        #expect(html("## 触发场景") == "<h2>触发场景</h2>")
    }

    @Test func 行内标记() {
        // 已知限制：加粗紧贴斜体（**粗***斜*）时后面的斜体认不出来，中间隔一个字就行
        #expect(html("**粗**、*斜*`码`~~删~~==亮==") == "<p><strong>粗</strong>、<em>斜</em><code>码</code><del>删</del><mark>亮</mark></p>")
    }

    @Test func 链接和图片() {
        #expect(html("看[维基](https://w.org)") == #"<p>看<a href="https://w.org">维基</a></p>"#)
        #expect(html("![图](assets/a.png)") == #"<p class="image"><img src="assets/a.png" alt="图"></p>"#)
    }

    @Test func 文稿之间的链接_导出时只留文字() {
        #expect(html("见[第二章](第二章.md#打斗)") == "<p>见第二章</p>")
        #expect(html("回到[开头](#开头)") == "<p>回到开头</p>")
        #expect(html("写信[给朋友](mailto:a@b.c)") == #"<p>写信<a href="mailto:a@b.c">给朋友</a></p>"#)
    }

    @Test func 表情和扩展区汉字不被拆坏() {
        #expect(html("# 📋 清单 𠀀") == "<h1>📋 清单 𠀀</h1>")
        #expect(html("**😀**") == "<p><strong>😀</strong></p>")
    }

    @Test func 转义HTML特殊字符() {
        #expect(html("a < b & c") == "<p>a &lt; b &amp; c</p>")
    }

    @Test func 列表_连续的项合成一个列表() {
        #expect(html("- 甲\n- 乙\n\n1. 一\n2. 二") == "<ul>\n<li>甲</li>\n<li>乙</li>\n</ul>\n<ol>\n<li>一</li>\n<li>二</li>\n</ol>")
    }

    @Test func 引用() {
        #expect(html("> 她说\n> 再见") == "<blockquote>\n<p>她说</p>\n<p>再见</p>\n</blockquote>")
    }

    @Test func 代码块_里面原样_转义() {
        #expect(html("```swift\nlet a = 1 < 2\n```") == #"<pre><code class="language-swift">let a = 1 &lt; 2</code></pre>"#)
    }

    @Test func 分隔线() {
        #expect(html("甲\n----\n乙") == "<p>甲</p>\n<hr>\n<p>乙</p>")
    }

    @Test func 注释不导出() {
        #expect(html("正文<!-- 批注 -->\n<!-- 整行批注 -->") == "<p>正文</p>")
    }

    @Test func 表格() {
        let out = html("| 甲 | 乙 |\n| --- | --- |\n| 1 | 2 |")
        #expect(out == "<table>\n<thead><tr><th>甲</th><th>乙</th></tr></thead>\n<tbody>\n<tr><td>1</td><td>2</td></tr>\n</tbody>\n</table>")
    }

    @Test func 脚注() {
        let out = html("正文[^1]\n\n[^1]: 脚注内容")
        #expect(out.contains(##"<sup><a href="#fn1">1</a></sup>"##))
        #expect(out.contains("脚注内容"))
    }

    @Test func 脚注按出现先后自动编号() {
        let out = html("先说[^b]，再说[^a]，又提[^b]\n\n[^a]: 甲\n[^b]: 乙\n[^z]: 没人引用")
        // 锚点按编号（[^b] 先出现，是 1）
        #expect(out.contains(##"<sup><a href="#fn1">1</a></sup>"##))
        #expect(out.contains(##"<sup><a href="#fn2">2</a></sup>"##))
        // 列表按编号排：乙、甲、没人引用
        let yi = out.range(of: "<li id=\"fn1\">乙")!.lowerBound, jia = out.range(of: "<li id=\"fn2\">甲")!.lowerBound, z = out.range(of: "没人引用")!.lowerBound
        #expect(yi < jia && jia < z)
    }

    @Test func 转义字符去掉反斜杠() {
        #expect(html(#"\[19:03]"#) == "<p>[19:03]</p>")
    }

    @Test func 纯文本_去掉标记() {
        #expect(MarkdownExport.plainText("# 标题\n**粗**和[链接](u)\n<!-- 注 -->") == "标题\n粗和链接")
    }

    @Test func 多篇合成一份_排除素材_中间分页() {
        let out = MarkdownExport.combine([("甲", false), ("素材", true), ("乙", false)])
        #expect(out == "甲\n\n----\n\n乙")
    }
}

@Suite("导出图片和整组")
struct ExportCollectTests {
    @Test func 图片相对路径换成绝对路径_网络图片不动() {
        let base = URL(fileURLWithPath: "/lib/卷一", isDirectory: true)
        let md = "![图](assets/a.png) ![网](https://x.org/b.png)"
        let out = MarkdownExport.absolutizeImages(md, base: base)
        #expect(out.contains("](file:///lib/%E5%8D%B7%E4%B8%80/assets/a.png)"))
        #expect(out.contains("](https://x.org/b.png)"))
    }

    @Test func 整组按顺序收集_先本组文稿再子分组() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("grp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = LibraryStore(root: root)
        let sub = try store.createFolder(in: root, name: "第二卷")
        try store.renameSheetToTitle(try store.createSheet(in: sub), title: "丙")
        try store.renameSheetToTitle(try store.createSheet(in: root), title: "乙")
        try store.renameSheetToTitle(try store.createSheet(in: root), title: "甲")
        #expect(LibraryIndex.sheetsInOrder(under: root).map(\.lastPathComponent) == ["甲.md", "乙.md", "丙.md"])
    }
}
