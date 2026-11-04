import Foundation
import Testing
@testable import FolioKit

@Suite("AI 的改法：引用原文 → 换成什么")
struct EditProposalsTests {
    let text = "第一段：今天天气很好。\n\n第二段：我们去公园散步，看到了一只猫。\n\n第三段：回家。"

    @Test func 一条对上就换() {
        let r = EditProposals.resolve([EditProposal(original: "天气很好", replacement: "天气晴朗")], in: text)
        #expect(r.rejections.isEmpty)
        #expect(r.matches.count == 1)
        let a = EditProposals.apply(r, to: text)
        #expect(a.text.hasPrefix("第一段：今天天气晴朗。"))
        #expect(a.changedRanges == [NSRange(location: 6, length: 4)])
    }

    @Test func 几条一起_位置不漂_淡底范围在新文里() {
        let r = EditProposals.resolve([
            EditProposal(original: "回家。", replacement: "天黑了才回家。"),
            EditProposal(original: "今天", replacement: "今天早上"),
            EditProposal(original: "一只猫", replacement: "两只猫"),
        ], in: text)
        #expect(r.rejections.isEmpty)
        #expect(r.matches.map(\.index) == [1, 2, 0])  // 按正文位置排
        let a = EditProposals.apply(r, to: text)
        #expect(a.text == "第一段：今天早上天气很好。\n\n第二段：我们去公园散步，看到了两只猫。\n\n第三段：天黑了才回家。")
        let ns = a.text as NSString
        #expect(a.changedRanges.map { ns.substring(with: $0) } == ["今天早上", "两只猫", "天黑了才回家。"])
        // 从后往前的编辑逐条应用也得到同样的结果
        let m = NSMutableString(string: text)
        for e in r.edits { m.replaceCharacters(in: e.range, with: e.replacement) }
        #expect(m as String == a.text)
    }

    @Test func 找不到就作废() {
        let r = EditProposals.resolve([EditProposal(original: "明天天气", replacement: "x")], in: text)
        #expect(r.matches.isEmpty)
        #expect(r.rejections == [.init(index: 0, reason: .notFound)])
    }

    @Test func 不止一处就作废() {
        let r = EditProposals.resolve([EditProposal(original: "段：", replacement: "段 ")], in: text)
        #expect(r.rejections == [.init(index: 0, reason: .ambiguous)])
    }

    @Test func 重叠的后一条作废() {
        let r = EditProposals.resolve([
            EditProposal(original: "公园散步", replacement: "河边散步"),
            EditProposal(original: "散步，看到", replacement: "走走，看见"),
            EditProposal(original: "回家", replacement: "回去"),
        ], in: text)
        #expect(r.matches.map(\.index) == [0, 2])
        #expect(r.rejections == [.init(index: 1, reason: .overlapping)])
    }

    @Test func 选了一段就只在选区里找() {
        let ns = text as NSString
        let second = ns.range(of: "第二段：我们去公园散步，看到了一只猫。")
        let inside = EditProposals.resolve([EditProposal(original: "一只猫", replacement: "一只狗")], in: text, selection: second)
        #expect(inside.matches.count == 1)
        let outside = EditProposals.resolve([EditProposal(original: "今天天气", replacement: "x")], in: text, selection: second)
        #expect(outside.rejections == [.init(index: 0, reason: .outsideSelection)])
        // 选区里正好一处、整篇有两处：选区限定后算对上
        let both = EditProposals.resolve([EditProposal(original: "段：", replacement: "段 ")], in: text, selection: second)
        #expect(both.matches.count == 1)
        #expect(both.matches[0].range.location == second.location + 2)
        // 空选区 = 没选
        let none = EditProposals.resolve([EditProposal(original: "今天天气", replacement: "x")], in: text, selection: NSRange(location: 5, length: 0))
        #expect(none.matches.count == 1)
    }

    @Test func 空白和引号归一后也能对上() {
        let t = "她说：“今天  不去了。”\n还是去吧。"
        // 模型抄的时候用了直引号、少了一个空格、把换行抄成空格
        let r = EditProposals.resolve([EditProposal(original: "\"今天 不去了。\" 还是去吧。", replacement: "“今天不去了。”还是去吧。")], in: t)
        #expect(r.rejections.isEmpty)
        #expect((t as NSString).substring(with: r.matches[0].range) == "“今天  不去了。”\n还是去吧。")
        #expect(EditProposals.apply(r, to: t).text == "她说：“今天不去了。”还是去吧。")
    }

    @Test func 归一后还是找不到或不止一处() {
        let t = "a “b” c “b” d"
        #expect(EditProposals.resolve([EditProposal(original: "\"b\"", replacement: "x")], in: t).rejections == [.init(index: 0, reason: .ambiguous)])
        #expect(EditProposals.resolve([EditProposal(original: "\"z\"", replacement: "x")], in: t).rejections == [.init(index: 0, reason: .notFound)])
    }

    @Test func 整篇重写就是原文等于全文() {
        let r = EditProposals.resolve([EditProposal(original: text, replacement: "全新的一篇。")], in: text)
        #expect(r.matches.count == 1)
        #expect(EditProposals.apply(r, to: text).text == "全新的一篇。")
    }

    @Test func 空文稿允许空原文_不空就作废() {
        let empty = EditProposals.resolve([EditProposal(original: "", replacement: "开头")], in: "")
        #expect(EditProposals.apply(empty, to: "").text == "开头")
        let notEmpty = EditProposals.resolve([EditProposal(original: "", replacement: "开头")], in: text)
        #expect(notEmpty.rejections == [.init(index: 0, reason: .empty)])
    }

    @Test func 边界落在表情中间不算对上() {
        let t = "好👍🏽棒"
        let ns = t as NSString
        // 只抄了肤色修饰符前的那半个表情
        let half = ns.substring(with: NSRange(location: 1, length: 2))
        let r = EditProposals.resolve([EditProposal(original: half, replacement: "x")], in: t)
        #expect(r.rejections == [.init(index: 0, reason: .notFound)])
        let whole = EditProposals.resolve([EditProposal(original: "👍🏽", replacement: "👏")], in: t)
        #expect(EditProposals.apply(whole, to: t).text == "好👏棒")
    }

    @Test func 删掉一段就是换成空() {
        let r = EditProposals.resolve([EditProposal(original: "\n\n第三段：回家。", replacement: "")], in: text)
        let a = EditProposals.apply(r, to: text)
        #expect(a.text.hasSuffix("一只猫。"))
        #expect(a.changedRanges == [NSRange(location: (a.text as NSString).length, length: 0)])
    }

    @Test func 解析代码块里的改法() {
        let reply = """
        我建议改两处：
        ```edits
        [{"original": "今天", "replacement": "今日", "note": "更书面"},
         {"original": "回家", "replacement": "回去"}]
        ```
        另外第二段很好。
        ```edits
        [{"original": "一只猫", "replacement": "一只狸花猫"}]
        ```
        """
        let p = EditProposals.parse(fencedIn: reply)
        #expect(p.map(\.original) == ["今天", "回家", "一只猫"])
        #expect(p[0].note == "更书面")
        #expect(EditProposals.parse(fencedIn: "没有代码块").isEmpty)
        #expect(EditProposals.parse(fencedIn: "```edits\n不是 JSON\n```").isEmpty)
    }
}
