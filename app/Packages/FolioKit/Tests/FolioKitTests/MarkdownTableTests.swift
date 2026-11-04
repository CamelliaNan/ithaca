import Foundation
import Testing
@testable import FolioKit

@Suite("表格")
struct MarkdownTableTests {
    let doc = """
    前面一段
    | 人物 | 出场 |
    | --- | :---: |
    | 林夏 | 第一章 |
    | 桓音 |  |
    后面一段
    """

    func loc(_ s: String, in text: String) -> Int { (text as NSString).range(of: s).location }
    func apply(_ e: TextEdit, _ text: String) -> String { (text as NSString).replacingCharacters(in: e.range, with: e.replacement) }

    @Test func 认出表格_格子和对齐() throws {
        let t = try #require(MarkdownTable.at(loc("林夏", in: doc), in: doc))
        #expect(t.rows.count == 4)
        #expect(t.columnCount == 2)
        #expect(t.alignments == [.none, .center])
        let ns = doc as NSString
        #expect(ns.substring(with: t.rows[2].cells[1].content) == "第一章")
        #expect(t.rows[3].cells[1].content.length == 0)
        #expect(ns.substring(with: t.range).hasPrefix("| 人物"))
        #expect(ns.substring(with: t.range).hasSuffix("|  |"))
        #expect(MarkdownTable.at(loc("前面", in: doc), in: doc) == nil)
        #expect(MarkdownTable.at(loc("后面", in: doc), in: doc) == nil)
    }

    @Test func 没有分隔行_代码块里_不算() {
        let a = "| a | b |\n| c | d |"
        #expect(MarkdownTable.at(2, in: a) == nil)
        let b = "```\n| a | b |\n| --- | --- |\n```"
        #expect(MarkdownTable.at(loc("a", in: b), in: b) == nil)
        #expect(MarkdownTable.at(loc("a", in: b), in: b, checkCode: false) != nil)
    }

    @Test func 转义的竖线不切格子() throws {
        let s = "| a \\| b | c |\n| --- | --- |"
        let t = try #require(MarkdownTable.at(0, in: s))
        #expect(t.columnCount == 2)
        #expect((s as NSString).substring(with: t.rows[0].cells[0].content) == "a \\| b")
    }

    @Test func 光标在哪一格() throws {
        let t = try #require(MarkdownTable.at(loc("林夏", in: doc), in: doc))
        #expect(t.position(of: loc("林夏", in: doc))! == (2, 0))
        #expect(t.position(of: loc("第一章", in: doc) + 3)! == (2, 1))
        #expect(t.position(of: t.rows[2].range.location)! == (2, 0))
        #expect(t.position(of: NSMaxRange(t.rows[2].range))! == (2, 1))
    }

    @Test func Tab跳下一格_选中内容_最后一格加一行() throws {
        let e = try #require(TableEditor.apply(.nextCell, text: doc, selection: NSRange(location: loc("林夏", in: doc), length: 0)))
        #expect(e.replacement.isEmpty && e.range.length == 0)
        #expect((doc as NSString).substring(with: e.selection) == "第一章")
        // 表头最后一格 → 第一行内容（跳过分隔行）
        let h = try #require(TableEditor.apply(.nextCell, text: doc, selection: NSRange(location: loc("出场", in: doc), length: 0)))
        #expect((doc as NSString).substring(with: h.selection) == "林夏")
        // 最后一格：加一行
        let lastCell = NSMaxRange(try #require(MarkdownTable.at(loc("桓音", in: doc), in: doc)).range) - 1
        let add = try #require(TableEditor.apply(.nextCell, text: doc, selection: NSRange(location: lastCell, length: 0)))
        let out = apply(add, doc)
        #expect(out.contains("| 桓音 |  |\n|  |  |\n后面一段"))
        #expect(add.selection.location == loc("|  |  |\n后面", in: out) + 2)
    }

    @Test func ShiftTab往回_第一格不动() throws {
        let e = try #require(TableEditor.apply(.previousCell, text: doc, selection: NSRange(location: loc("林夏", in: doc), length: 0)))
        #expect((doc as NSString).substring(with: e.selection) == "出场")
        let first = try #require(TableEditor.apply(.previousCell, text: doc, selection: NSRange(location: loc("人物", in: doc), length: 0)))
        #expect(first.replacement.isEmpty && first.selection.location == loc("人物", in: doc))
    }

    @Test func 回车加一行_空的最后一行再回车离开() throws {
        let e = try #require(TableEditor.smartReturn(text: doc, selection: NSRange(location: loc("林夏", in: doc), length: 0)))
        let out = apply(e, doc)
        #expect(out.contains("| 林夏 | 第一章 |\n|  |  |\n| 桓音 |  |"))
        // 表头上回车：加在分隔行后面
        let h = try #require(TableEditor.smartReturn(text: doc, selection: NSRange(location: loc("人物", in: doc), length: 0)))
        #expect(apply(h, doc).contains("| --- | :---: |\n|  |  |\n| 林夏"))
        // 空的最后一行
        let s = "| a | b |\n| --- | --- |\n| 1 | 2 |\n|  |  |\n下文"
        let x = try #require(TableEditor.smartReturn(text: s, selection: NSRange(location: loc("|  |  |", in: s) + 2, length: 0)))
        #expect(apply(x, s) == "| a | b |\n| --- | --- |\n| 1 | 2 |\n\n下文")
        #expect(x.selection.location == loc("|  |  |", in: s))
        // Tab 过来选中了一格的字：回车还是加一行，不把字换掉
        let sel = (doc as NSString).range(of: "林夏")
        let y = try #require(TableEditor.smartReturn(text: doc, selection: sel))
        #expect(apply(y, doc).contains("| 林夏 | 第一章 |\n|  |  |\n| 桓音 |  |"))
        // 选区跨行：照常
        #expect(TableEditor.smartReturn(text: doc, selection: NSRange(location: sel.location, length: 12)) == nil)
        // 表格外不管
        #expect(TableEditor.smartReturn(text: doc, selection: NSRange(location: 1, length: 0)) == nil)
    }

    @Test func 插删行列() throws {
        let at = NSRange(location: loc("林夏", in: doc), length: 0)
        let col = apply(try #require(TableEditor.apply(.insertColumnRight, text: doc, selection: at)), doc)
        #expect(col.contains("| 人物 |  | 出场 |\n| --- | --- | :---: |\n| 林夏 |  | 第一章 |\n| 桓音 |  |  |"))
        let left = apply(try #require(TableEditor.apply(.insertColumnLeft, text: doc, selection: at)), doc)
        #expect(left.contains("|  | 人物 | 出场 |"))
        let delCol = apply(try #require(TableEditor.apply(.deleteColumn, text: doc, selection: at)), doc)
        #expect(delCol.contains("| 出场 |\n| :---: |\n| 第一章 |\n|  |\n后面"))
        let delRow = try #require(TableEditor.apply(.deleteRow, text: doc, selection: at))
        #expect(apply(delRow, doc).contains("| --- | :---: |\n| 桓音 |  |\n后面"))
        #expect(TableEditor.apply(.deleteRow, text: doc, selection: NSRange(location: loc("人物", in: doc), length: 0)) == nil)
        let above = apply(try #require(TableEditor.apply(.insertRowAbove, text: doc, selection: at)), doc)
        #expect(above.contains("| :---: |\n|  |  |\n| 林夏"))
    }

    @Test func 移动行列_对齐() throws {
        let at = NSRange(location: loc("桓音", in: doc), length: 0)
        let up = apply(try #require(TableEditor.apply(.moveRowUp, text: doc, selection: at)), doc)
        #expect(up.contains("| :---: |\n| 桓音 |  |\n| 林夏 | 第一章 |"))
        #expect(TableEditor.apply(.moveRowUp, text: doc, selection: NSRange(location: loc("林夏", in: doc), length: 0)) == nil)
        let right = apply(try #require(TableEditor.apply(.moveColumnRight, text: doc, selection: at)), doc)
        #expect(right.contains("| 出场 | 人物 |\n| :---: | --- |\n| 第一章 | 林夏 |"))
        let aligned = apply(try #require(TableEditor.apply(.align(.right), text: doc, selection: at)), doc)
        #expect(aligned.contains("| ---: | :---: |"))
    }

    @Test func 按这一列排序_拼音_空的最后() throws {
        let s = "| 名 |\n| --- |\n| 张三 |\n|  |\n| 李四 |\n| 阿五 |"
        let e = try #require(TableEditor.apply(.sort(ascending: true), text: s, selection: NSRange(location: 2, length: 0)))
        #expect(apply(e, s) == "| 名 |\n| --- |\n| 阿五 |\n| 李四 |\n| 张三 |\n|  |")
    }

    @Test func 插一张空表() {
        let table = "|  |  |  |\n| --- | --- | --- |\n|  |  |  |\n|  |  |  |"
        // 空行上：前面一段紧挨着时空一行
        let e = TableEditor.insertTable(text: "上文\n", selection: NSRange(location: 3, length: 0))
        #expect(apply(e, "上文\n") == "上文\n\n" + table)
        #expect(e.selection.location == 6)
        // 一段话中间：插在这段后面，不劈开；后面还有字时也空一行
        let s = "上文一句话\n下文"
        let mid = TableEditor.insertTable(text: s, selection: NSRange(location: 2, length: 0))
        #expect(apply(mid, s) == "上文一句话\n\n" + table + "\n\n下文")
        #expect(mid.selection.location == 9)
        // 本来就空着一行：不多空
        let t = "上文\n\n\n下文"
        let x = TableEditor.insertTable(text: t, selection: NSRange(location: 4, length: 0))
        #expect(apply(x, t) == "上文\n\n" + table + "\n\n下文")
        #expect(MarkdownTable.at(x.selection.location, in: apply(x, t)) != nil)
    }

    @Test func 格子里换行用br() throws {
        let e = try #require(TableEditor.lineBreak(text: doc, selection: NSRange(location: loc("林夏", in: doc) + 1, length: 0)))
        #expect(apply(e, doc).contains("| 林<br>夏 |"))
        #expect(TableEditor.lineBreak(text: doc, selection: NSRange(location: 1, length: 0)) == nil)
    }
}
