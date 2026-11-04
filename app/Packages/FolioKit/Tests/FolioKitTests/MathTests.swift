import Foundation
import Testing
@testable import FolioKit

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

@MainActor
@Suite("公式")
struct MathTests {
    func kinds(_ line: String) -> [InlineKind] { MarkupParser.parse(line: line).inlines.map(\.kind) }
    func apply(_ e: TextEdit, _ text: String) -> String { (text as NSString).replacingCharacters(in: e.range, with: e.replacement) }

    @Test func 认公式_价格不算() {
        #expect(kinds("质能方程 $E=mc^2$ 很有名") == [.math])
        #expect(kinds("$$\\frac{a}{b}$$") == [.displayMath])
        #expect(kinds("花了 $5 和 $10") == [])
        #expect(kinds("BibleChat（AI+宗教，$15M ARR，已IPO）/ Ash（AI+心理，$93M融资）") == [])
        #expect(kinds("转义的 \\$5 和 \\$6 不算") == [.escape, .escape])
        #expect(kinds("$ 前后有空格 $ 不算") == [])
        // 公式里的下划线不是斜体，代码里的 $ 不是公式
        #expect(kinds("$a_1 + b_2$") == [.math])
        #expect(kinds("`$x$`") == [.code])
        // LaTeX 里的 \, \{ 不是转义
        #expect(kinds("$$\\int_0^1 x^2\\,dx = \\{1\\}$$") == [.displayMath])
    }

    @Test func 统计不算公式_清除标记不动公式() {
        #expect(TextStatistics(markdown: "正文 $x^2$ 结束").words == 4)
        let s = "**粗** $x$"
        let e = MarkupEditor.apply(.removeMarkup, text: s, selection: NSRange(location: 0, length: 0))!
        #expect(apply(e, s) == "粗 $x$")
    }

    func styler(caret: @escaping () -> Int) -> MarkdownStyler {
        let st = MarkdownStyler(theme: .standard)
        st.mathRenderer = { latex, display in FolioMathInfo(key: latex, width: 40, ascent: 12, descent: 4) }
        st.isEditing = { r in MarkdownStyler.selection(NSRange(location: caret(), length: 0), touches: r) }
        return st
    }

    @Test func 光标不在时画出来_进去变回原文() {
        var caret = 0
        let st = styler { caret }
        let text = "前文\n句子里 $x^2$ 一个\n$$\\sum_i i$$\n后文"
        let s = NSMutableAttributedString(string: text)
        st.styleAll(s)
        let inline = (text as NSString).range(of: "$x^2$")
        let info = s.attribute(.folioMath, at: inline.location + 1, effectiveRange: nil) as? FolioMathInfo
        #expect(info?.placement == .inline)
        #expect(s.attribute(.kern, at: inline.location, effectiveRange: nil) as? CGFloat == 40)
        let block = (text as NSString).range(of: "$$\\sum")
        #expect((s.attribute(.folioMath, at: block.location, effectiveRange: nil) as? FolioMathInfo)?.placement == .block)
        // 光标进句子里的公式：变回原文
        let old = NSRange(location: caret, length: 0)
        caret = inline.location + 2
        #expect(st.refreshMath(s, from: old, to: NSRange(location: caret, length: 0)))
        #expect(s.attribute(.folioMath, at: inline.location + 1, effectiveRange: nil) == nil)
        // 光标进单独一行的：原文照常，下面带预览
        let mid = NSRange(location: caret, length: 0)
        caret = block.location + 3
        #expect(st.refreshMath(s, from: mid, to: NSRange(location: caret, length: 0)))
        #expect((s.attribute(.folioMath, at: block.location, effectiveRange: nil) as? FolioMathInfo)?.placement == .below)
        #expect((s.attribute(.folioMath, at: inline.location + 1, effectiveRange: nil) as? FolioMathInfo)?.placement == .inline)
        // 在没公式的地方挪：不用重排
        caret = 1
        let a = NSRange(location: 0, length: 0), b = NSRange(location: 1, length: 0)
        #expect(!st.refreshMath(s, from: a, to: b))
    }

    @Test func 没有排公式的或排不出来_照原文() {
        let st = MarkdownStyler(theme: .standard)
        let s = NSMutableAttributedString(string: "$x$")
        st.styleAll(s)
        #expect(s.attribute(.folioMath, at: 1, effectiveRange: nil) == nil)
        st.mathRenderer = { _, _ in nil }
        st.styleAll(s)
        #expect(s.attribute(.folioMath, at: 1, effectiveRange: nil) == nil)
    }

    @Test func 导出_有排公式的换成图_没有就留原文() {
        #expect(MarkdownExport.htmlBody("面积 $\\pi r^2$").contains(#"<code class="math">$\pi r^2$</code>"#))
        MarkdownExport.mathHTML = { latex, display in "<img alt=\"\(latex)\" data-display=\"\(display)\">" }
        defer { MarkdownExport.mathHTML = nil }
        let out = MarkdownExport.htmlBody("面积 $\\pi r^2$\n\n$$E=mc^2$$")
        #expect(out.contains(#"<p>面积 <img alt="\pi r^2" data-display="false"></p>"#))
        #expect(out.contains(#"<div class="math-display"><img alt="E=mc^2" data-display="true"></div>"#))
    }

    @Test func 插公式() {
        let a = MathEditor.insert(text: "上文\n\n下文", selection: NSRange(location: 3, length: 0))
        #expect(apply(a, "上文\n\n下文") == "上文\n$$$$\n下文")
        #expect(a.selection.location == 5)
        let b = MathEditor.insert(text: "句子", selection: NSRange(location: 1, length: 0))
        #expect(apply(b, "句子") == "句$$子")
        #expect(b.selection.location == 2)
        let c = MathEditor.insert(text: "x^2 在这", selection: NSRange(location: 0, length: 3))
        #expect(apply(c, "x^2 在这") == "$x^2$ 在这")
    }
}
