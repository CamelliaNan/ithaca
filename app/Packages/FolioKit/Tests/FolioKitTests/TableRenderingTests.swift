import Foundation
import Testing
@testable import FolioKit

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

@MainActor
@Suite("表格画成格子")
struct TableRenderingTests {
    let text = "前文\n| **人物** | 出场 |\n| --- | ---: |\n| 林夏 | 第一章<br>第二章 |\n后文"

    func rowLayout(_ s: NSAttributedString, _ needle: String) -> TableRowLayout? {
        let loc = (s.string as NSString).range(of: needle).location
        return s.attribute(.folioTableRow, at: loc, effectiveRange: nil) as? TableRowLayout
    }

    @Test func 光标不在里面_每行画成格子_字藏起来() throws {
        let styler = MarkdownStyler(theme: .standard)
        styler.tableWidth = { 500 }
        let s = NSMutableAttributedString(string: text)
        styler.styleAll(s)
        let header = try #require(rowLayout(s, "**人物**"))
        #expect(header.kind == .header && header.isFirst)
        #expect(header.cells.map(\.string) == ["人物", "出场"])
        #expect(rowLayout(s, "| --- |")?.kind == .separator)
        let body = try #require(rowLayout(s, "林夏"))
        #expect(body.cells[1].string == "第一章\n第二章")
        #expect(body.bottomInset > 0 && body.topInset == 0)
        // 两行字的格子比一行的高
        #expect(body.rowHeight > header.rowHeight)
        // 字是透明的，前后正文照常
        #expect(s.attribute(.foregroundColor, at: (text as NSString).range(of: "林夏").location, effectiveRange: nil) as? PlatformColor == .clear)
        #expect(s.attribute(.folioTableRow, at: 0, effectiveRange: nil) == nil)
        #expect(s.attribute(.folioTableRow, at: (text as NSString).range(of: "后文").location, effectiveRange: nil) == nil)
        // 点第二列，光标到那格内容末尾
        let line = (text as NSString).range(of: "| 林夏")
        #expect(line.location + body.caretTargets[1] == NSMaxRange((text as NSString).range(of: "第二章")))
        #expect(body.column(at: body.lefts[1] + 3) == 1)
        #expect(body.column(at: -10) == 0)
        // 右对齐的列
        let style = body.cells[1].attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        #expect(style?.alignment == .right)
    }

    @Test func 光标进出_切换样子() {
        let styler = MarkdownStyler(theme: .standard)
        var caret = 0
        styler.isEditing = { range in caret >= range.location && caret <= NSMaxRange(range) }
        let s = NSMutableAttributedString(string: text)
        styler.styleAll(s)
        #expect(rowLayout(s, "林夏") != nil)
        caret = (text as NSString).range(of: "林夏").location
        #expect(styler.refreshTables(s, at: [0, caret]))
        #expect(rowLayout(s, "林夏") == nil)
        #expect(rowLayout(s, "**人物**") == nil)
        // 同一张表里挪光标：不用重排
        let before = caret
        caret += 1
        #expect(!styler.refreshTables(s, at: [before, caret]))
        caret = (text as NSString).length
        #expect(styler.refreshTables(s, at: [before, caret]))
        #expect(rowLayout(s, "林夏") != nil)
    }

    @Test func 撤销时改到的一行不会和别的行错开() {
        // 画成格子时，改了其中一行（比如撤销），整张表一起重画
        let styler = MarkdownStyler(theme: .standard)
        let s = NSMutableAttributedString(string: text)
        styler.styleAll(s)
        let r = (s.string as NSString).range(of: "林夏")
        s.replaceCharacters(in: r, with: "林夏夏夏")
        styler.restyle(s, editedRange: NSRange(location: r.location, length: 4))
        #expect(rowLayout(s, "林夏夏夏")?.cells.first?.string == "林夏夏夏")
        #expect(rowLayout(s, "**人物**") != nil)
        // 去掉分隔行就不成表格了：所有行变回文字，不留看不见的字
        let sep = (s.string as NSString).range(of: "| --- | ---: |\n")
        s.replaceCharacters(in: sep, with: "")
        styler.restyle(s, editedRange: NSRange(location: sep.location, length: 0))
        #expect(rowLayout(s, "**人物**") == nil)
        #expect(rowLayout(s, "林夏夏夏") == nil)
    }

    @Test func 放不下时_窄列照内容宽_宽列分剩下的() {
        let styler = MarkdownStyler(theme: .standard)
        let short = NSAttributedString(string: "短", attributes: [.font: styler.theme.bodyFont])
        let long = NSAttributedString(string: String(repeating: "很长的一格", count: 20), attributes: [.font: styler.theme.bodyFont])
        let widths = styler.columnWidths([[short, long, long]], columns: 3, available: 400)
        #expect(widths[0] < 80)
        #expect(abs(widths[1] - widths[2]) < 1)
        #expect(widths.reduce(0, +) <= 400.5)
    }
}
