import Foundation
import Testing
@testable import FolioKit

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

@MainActor
@Suite("排版")
struct MarkdownStylerTests {
    let theme = EditorTheme.standard
    var styler: MarkdownStyler { MarkdownStyler(theme: theme) }

    func styled(_ text: String) -> NSMutableAttributedString {
        let s = NSMutableAttributedString(string: text)
        styler.styleAll(s)
        return s
    }

    func color(_ s: NSAttributedString, _ i: Int) -> PlatformColor? {
        s.attribute(.foregroundColor, at: i, effectiveRange: nil) as? PlatformColor
    }

    func font(_ s: NSAttributedString, _ i: Int) -> PlatformFont {
        s.attribute(.font, at: i, effectiveRange: nil) as! PlatformFont
    }

    func paragraph(_ s: NSAttributedString, _ i: Int) -> NSParagraphStyle {
        s.attribute(.paragraphStyle, at: i, effectiveRange: nil) as! NSParagraphStyle
    }

    @Test func 加粗的星号变淡_字是正文色且加粗() {
        let s = styled("这是**加粗**的")
        #expect(color(s, 2) == theme.markupColor)
        #expect(color(s, 7) == theme.markupColor)
        #expect(color(s, 4) == theme.textColor)
        #expect(font(s, 4).isBold)
        #expect(!font(s, 0).isBold)
    }

    @Test func 标题的井号挂在左边_正文和其他段落对齐() {
        let s = styled("## 触发场景\n她进窗口来。")
        let h = paragraph(s, 0)
        let body = paragraph(s, 8)
        #expect(h.headIndent == theme.gutter)
        #expect(h.firstLineHeadIndent < h.headIndent)
        #expect(body.firstLineHeadIndent == theme.gutter)
        #expect(body.headIndent == theme.gutter)
        #expect(color(s, 0) == theme.markupColor)
        #expect(font(s, 3).pointSize > font(s, 8).pointSize)
    }

    @Test func 列表折行对齐到项目符号后面() {
        let s = styled("- 第一项")
        let p = paragraph(s, 0)
        #expect(p.firstLineHeadIndent == theme.gutter)
        #expect(p.headIndent > theme.gutter)
    }

    @Test func 代码块等宽_里面的星号不变淡() {
        let s = styled("```\n**x**\n```")
        #expect(font(s, 4).isMonospaced)
        #expect(color(s, 4) != theme.markupColor)
    }

    @Test func 斜体用倾斜_中文没有斜体字形() {
        let s = styled("*斜*")
        let o = s.attribute(.obliqueness, at: 1, effectiveRange: nil) as? Double
        #expect((o ?? 0) > 0)
    }

    @Test func 改一行后_后面受影响的行跟着更新() {
        let s = styled("a\n**x**\nb")
        #expect(!font(s, 4).isMonospaced)
        s.replaceCharacters(in: NSRange(location: 0, length: 0), with: "```\n")
        styler.restyle(s, editedRange: NSRange(location: 0, length: 4))
        // 「**x**」现在在代码块里
        #expect(font(s, 8).isMonospaced)
        #expect(color(s, 6) != theme.markupColor)
    }

    @Test func 在文本存储处理编辑时重排_不另开批量编辑() {
        let s = NSTextStorage(string: "a")
        styler.styleAll(s)
        s.replaceCharacters(in: NSRange(location: 1, length: 0), with: "**b**")
        styler.restyle(s, editedRange: NSRange(location: 1, length: 5), batched: false)
        #expect(font(s, 3).isBold)
    }

    @Test func 光标在表格里_竖线变淡_分隔行整行变淡() {
        let styler = self.styler
        styler.isEditing = { _ in true }
        let s = NSMutableAttributedString(string: "| 分类 | 项目 |\n| :--- | --- |")
        styler.styleAll(s)
        #expect(color(s, 0) == theme.markupColor)
        #expect(color(s, 2) == theme.textColor)
        #expect(color(s, 12) == theme.markupColor)
    }

    @Test func 改一行只动这一段_不碰别的段() {
        let s = styled("**a**\n**b**")
        s.replaceCharacters(in: NSRange(location: 2, length: 1), with: "甲")
        let changed = styler.restyle(s, editedRange: NSRange(location: 2, length: 1))
        #expect(changed == NSRange(location: 0, length: 6))
    }

    @Test func 几篇连着显示时_分隔行居中变淡() {
        let text = CompositeText.join(["甲\n", "乙"])
        let s = styled(text)
        let at = (text as NSString).range(of: CompositeText.separatorLine).location
        let p = s.attribute(.paragraphStyle, at: at, effectiveRange: nil) as! NSParagraphStyle
        #expect(p.alignment == .center)
        #expect(color(s, at + 1) == theme.markupColor)
    }

    @Test func 前一篇代码块没关_不漏到下一篇() {
        let text = CompositeText.join(["```\ncode", "# 标题"])
        let s = styled(text)
        let at = (text as NSString).range(of: "# 标题").location
        #expect(s.attribute(.folioBlock, at: at, effectiveRange: nil) as? String == "h1")
    }
}
