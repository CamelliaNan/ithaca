import Foundation
import Testing
@testable import FolioKit

@Suite("脚注")
struct FootnoteTests {
    func whole(_ s: String) -> NSRange { NSRange(location: 0, length: (s as NSString).length) }
    func apply(_ e: TextEdit, _ text: String) -> String { (text as NSString).replacingCharacters(in: e.range, with: e.replacement) }

    @Test func 解析_内容行是块_开头的引用不算行内() {
        let m = MarkupParser.parse(line: "[^1]: 注释里也有[^2]")
        #expect(m.block == .footnote)
        #expect(m.marker == NSRange(location: 0, length: 6))
        #expect(m.inlines.map(\.kind) == [.footnoteRef])
        #expect(m.inlines[0].range.location == 11)
    }

    @Test func 统计不算引用_清除标记不动引用() {
        #expect(TextStatistics(markdown: "正文[^1]").words == 2)
        let e = MarkupEditor.apply(.removeMarkup, text: "**正文**[^1]", selection: NSRange(location: 0, length: 0))!
        #expect(apply(e, "**正文**[^1]") == "正文[^1]")
    }

    @Test func 找光标所在的引用_内容行开头不算() {
        let s = "正文[^1]后面\n\n[^1]: 内容"
        #expect(Footnotes.reference(at: 4, in: s)?.label == "1")
        #expect(Footnotes.reference(at: 6, in: s)?.label == "1")  // 紧挨在后面
        #expect(Footnotes.reference(at: 2, in: s) == nil)
        #expect(Footnotes.reference(at: (s as NSString).length - 3, in: s) == nil)
        #expect(Footnotes.noteText("1", in: s, segment: whole(s)) == "内容")
    }

    @Test func 加一条_编号接着往下_内容加在末尾() {
        let s = "第一句[^1]。第二句。\n\n[^1]: 旧的\n"
        #expect(Footnotes.nextLabel(in: s, segment: whole(s)) == "2")
        let at = (s as NSString).range(of: "第二句").location + 3
        let e = Footnotes.insert(label: "2", note: "新的\n第二行", text: s, at: at, segment: whole(s))
        let out = apply(e, s)
        #expect(out == "第一句[^1]。第二句[^2]。\n\n[^1]: 旧的\n[^2]: 新的 第二行\n")
        #expect(e.selection.location == at + 4)
        // 还没有脚注的：先空一行
        let t = "只有正文\n\n\n"
        let f = Footnotes.insert(label: "1", note: "注", text: t, at: 2, segment: whole(t))
        #expect(apply(f, t) == "只有[^1]正文\n\n[^1]: 注\n\n\n")
    }

    @Test func 改内容_没有内容行就补上() {
        let s = "正文[^1]\n\n[^1]: 旧的"
        #expect(apply(Footnotes.setNote(label: "1", note: "新的", text: s, segment: whole(s), caret: 3), s) == "正文[^1]\n\n[^1]: 新的")
        let t = "正文[^1]"
        #expect(apply(Footnotes.setNote(label: "1", note: "补上", text: t, segment: whole(t), caret: 3), t) == "正文[^1]\n\n[^1]: 补上")
    }

    @Test func 删掉_别处还引用就留着内容() {
        let s = "甲[^1]乙\n\n[^1]: 内容\n[^2]: 别的"
        let r = (s as NSString).range(of: "[^1]")
        #expect(apply(Footnotes.remove(label: "1", reference: r, text: s, segment: whole(s)), s) == "甲乙\n\n[^2]: 别的")
        let t = "甲[^1]乙[^1]\n\n[^1]: 内容"
        let r2 = (t as NSString).range(of: "[^1]")
        #expect(apply(Footnotes.remove(label: "1", reference: r2, text: t, segment: whole(t)), t) == "甲乙[^1]\n\n[^1]: 内容")
        // 最后一条：和正文隔开的空行也删掉
        let u = "甲[^1]乙\n\n[^1]: 内容\n"
        let r3 = (u as NSString).range(of: "[^1]")
        #expect(apply(Footnotes.remove(label: "1", reference: r3, text: u, segment: whole(u)), u) == "甲乙\n")
    }

    @Test func 几篇连着显示_只看光标那一篇() {
        let s = CompositeText.join(["第一篇[^1]\n\n[^1]: 一", "第二篇"])
        let at = (s as NSString).range(of: "第二篇").location + 3
        let seg = CompositeText.segmentRange(at: at, in: s)
        #expect((s as NSString).substring(with: seg) == "第二篇")
        #expect(Footnotes.nextLabel(in: s, segment: seg) == "1")
        let out = apply(Footnotes.insert(label: "1", note: "二", text: s, at: at, segment: seg), s)
        #expect(CompositeText.split(out) == ["第一篇[^1]\n\n[^1]: 一", "第二篇[^1]\n\n[^1]: 二"])
    }
}
