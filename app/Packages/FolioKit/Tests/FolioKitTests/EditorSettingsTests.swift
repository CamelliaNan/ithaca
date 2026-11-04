import Foundation
import Testing
@testable import FolioKit

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

@MainActor
@Suite("外观设置")
struct EditorSettingsTests {
    @Test func 默认和标准主题一样() {
        let t = EditorTheme(settings: EditorSettings())
        #expect(t.fontSize == EditorTheme.standard.fontSize)
        #expect(t.lineHeightMultiple == EditorTheme.standard.lineHeightMultiple)
    }

    @Test func 字号乘缩放() {
        var s = EditorSettings()
        s.fontSize = 20
        s.zoom = 1.5
        #expect(EditorTheme(settings: s).fontSize == 30)
    }

    @Test func 缩放有上下限() {
        var s = EditorSettings()
        s.zoom = 9
        #expect(s.clampedZoom == EditorSettings.zoomRange.upperBound)
    }

    @Test func 衬线字体() {
        var s = EditorSettings()
        s.font = .serif
        let f = EditorTheme(settings: s).bodyFont
        #expect(f.fontDescriptor.fontAttributes.description.lowercased().contains("serif") || f.familyName?.contains("New York") == true)
    }

    @Test func 首行缩进只给正文段落() {
        var s = EditorSettings()
        s.firstLineIndent = 2
        let theme = EditorTheme(settings: s)
        let text = NSMutableAttributedString(string: "正文\n- 列表\n# 标题")
        MarkdownStyler(theme: theme).styleAll(text)
        func p(_ i: Int) -> NSParagraphStyle { text.attribute(.paragraphStyle, at: i, effectiveRange: nil) as! NSParagraphStyle }
        #expect(p(0).firstLineHeadIndent == theme.gutter + theme.fontSize * 2)
        #expect(p(0).headIndent == theme.gutter)
        #expect(p(3).firstLineHeadIndent == theme.gutter)
    }

    @Test func 段距按字号算() {
        var s = EditorSettings()
        s.paragraphSpacing = 0.5
        let t = EditorTheme(settings: s)
        #expect(t.paragraphSpacing == t.fontSize * 0.5)
    }

    @Test func 设置能存能读() throws {
        var s = EditorSettings()
        s.highlight = .sentence
        s.fixedScrolling = .middle
        let back = try JSONDecoder().decode(EditorSettings.self, from: JSONEncoder().encode(s))
        #expect(back == s)
    }

    @Test func 旧版本存的设置缺字段也能读() throws {
        let back = try JSONDecoder().decode(EditorSettings.self, from: Data(#"{"fontSize": 18}"#.utf8))
        #expect(back.fontSize == 18)
        #expect(back.lineHeight == EditorSettings().lineHeight)
    }
}
