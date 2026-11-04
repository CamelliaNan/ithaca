import Foundation
import Testing
@testable import FolioKit

/// 把编辑应用到文字上，返回新文字和新选区，方便断言。
private func run(_ text: String, _ sel: NSRange, _ edit: (String, NSRange) -> TextEdit?) -> (String, NSRange)? {
    guard let e = edit(text, sel) else { return nil }
    let s = NSMutableString(string: text)
    s.replaceCharacters(in: e.range, with: e.replacement)
    return (s as String, e.selection)
}

private func r(_ l: Int, _ n: Int) -> NSRange { NSRange(location: l, length: n) }

@Suite("标记命令")
struct MarkupEditorTests {
    // MARK: 行内

    @Test func 加粗_有选区就包起来_选区留在字上() {
        let (t, s) = run("她笑了", r(1, 1)) { MarkupEditor.apply(.strong, text: $0, selection: $1) }!
        #expect(t == "她**笑**了")
        #expect(s == r(3, 1))
    }

    @Test func 加粗_没选区就插一对_光标在中间() {
        let (t, s) = run("她了", r(1, 0)) { MarkupEditor.apply(.strong, text: $0, selection: $1) }!
        #expect(t == "她****了")
        #expect(s == r(3, 0))
    }

    @Test func 加粗_再按一次取消() {
        let (t, s) = run("她**笑**了", r(3, 1)) { MarkupEditor.apply(.strong, text: $0, selection: $1) }!
        #expect(t == "她笑了")
        #expect(s == r(1, 1))
    }

    @Test func 加粗_连标记一起选中也能取消() {
        let (t, _) = run("她**笑**了", r(1, 5)) { MarkupEditor.apply(.strong, text: $0, selection: $1) }!
        #expect(t == "她笑了")
    }

    @Test func 斜体_代码_删除线_高亮() {
        #expect(run("ab", r(0, 2)) { MarkupEditor.apply(.emphasis, text: $0, selection: $1) }?.0 == "*ab*")
        #expect(run("ab", r(0, 2)) { MarkupEditor.apply(.code, text: $0, selection: $1) }?.0 == "`ab`")
        #expect(run("ab", r(0, 2)) { MarkupEditor.apply(.strikethrough, text: $0, selection: $1) }?.0 == "~~ab~~")
        #expect(run("ab", r(0, 2)) { MarkupEditor.apply(.highlight, text: $0, selection: $1) }?.0 == "==ab==")
    }

    @Test func 链接_选中的字当链接文字_光标进网址() {
        let (t, s) = run("看维基", r(1, 2)) { MarkupEditor.apply(.link, text: $0, selection: $1) }!
        #expect(t == "看[维基]()")
        #expect(s == r(6, 0))
    }

    // MARK: 块

    @Test func 标题_设成二级_再按一次取消() {
        let (t, _) = run("触发场景", r(2, 0)) { MarkupEditor.apply(.heading(2), text: $0, selection: $1) }!
        #expect(t == "## 触发场景")
        let (t2, _) = run(t, r(4, 0)) { MarkupEditor.apply(.heading(2), text: $0, selection: $1) }!
        #expect(t2 == "触发场景")
    }

    @Test func 标题_换级别_替换原来的块标记() {
        #expect(run("> 引用", r(3, 0)) { MarkupEditor.apply(.heading(1), text: $0, selection: $1) }?.0 == "# 引用")
        #expect(run("### 三", r(4, 0)) { MarkupEditor.apply(.heading(1), text: $0, selection: $1) }?.0 == "# 三")
    }

    @Test func 引用和列表作用于选中的每一行() {
        let text = "甲\n乙\n丙"
        #expect(run(text, r(0, 5)) { MarkupEditor.apply(.blockquote, text: $0, selection: $1) }?.0 == "> 甲\n> 乙\n> 丙")
        #expect(run(text, r(0, 3)) { MarkupEditor.apply(.unorderedList, text: $0, selection: $1) }?.0 == "- 甲\n- 乙\n丙")
        #expect(run(text, r(0, 5)) { MarkupEditor.apply(.orderedList, text: $0, selection: $1) }?.0 == "1. 甲\n2. 乙\n3. 丙")
    }

    @Test func 列表再按一次取消() {
        #expect(run("- 甲\n- 乙", r(0, 7)) { MarkupEditor.apply(.unorderedList, text: $0, selection: $1) }?.0 == "甲\n乙")
    }

    @Test func 代码块_用围栏包住选中的行() {
        #expect(run("a\nb", r(0, 3)) { MarkupEditor.apply(.codeBlock, text: $0, selection: $1) }?.0 == "```\na\nb\n```")
    }

    @Test func 清除标记_块和行内都去掉() {
        let (t, _) = run("## **大**的*字*", r(0, 12)) { MarkupEditor.apply(.removeMarkup, text: $0, selection: $1) }!
        #expect(t == "大的字")
    }

    // MARK: Smart Lists

    @Test func 列表里回车_续一项() {
        let (t, s) = run("- 甲", r(3, 0)) { MarkupEditor.smartReturn(text: $0, selection: $1) }!
        #expect(t == "- 甲\n- ")
        #expect(s == r(6, 0))
    }

    @Test func 有序列表回车_编号加一_带缩进() {
        #expect(run("  9. 甲", r(6, 0)) { MarkupEditor.smartReturn(text: $0, selection: $1) }?.0 == "  9. 甲\n  10. ")
    }

    @Test func 引用里回车_续引用() {
        #expect(run("> 甲", r(3, 0)) { MarkupEditor.smartReturn(text: $0, selection: $1) }?.0 == "> 甲\n> ")
    }

    @Test func 空的列表项回车_结束列表() {
        let (t, s) = run("- 甲\n- ", r(6, 0)) { MarkupEditor.smartReturn(text: $0, selection: $1) }!
        #expect(t == "- 甲\n")
        #expect(s == r(4, 0))
    }

    @Test func 普通段落回车_不管() {
        #expect(MarkupEditor.smartReturn(text: "甲", selection: r(1, 0)) == nil)
    }

    @Test func 有选区时回车_不管() {
        #expect(MarkupEditor.smartReturn(text: "- 甲乙", selection: r(2, 1)) == nil)
    }

    @Test func 列表里Tab缩进_ShiftTab退回() {
        #expect(run("- 甲", r(3, 0)) { MarkupEditor.indent(text: $0, selection: $1, outdent: false) }?.0 == "  - 甲")
        #expect(run("  - 甲", r(5, 0)) { MarkupEditor.indent(text: $0, selection: $1, outdent: true) }?.0 == "- 甲")
        #expect(MarkupEditor.indent(text: "甲", selection: r(1, 0), outdent: false) == nil)
    }
}
