import Foundation
import Testing
@testable import FolioKit

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

@Suite("图片")
struct ImageTests {
    @Test func 找出一行里的第一张本地图片() {
        #expect(MarkdownImages.firstLocalSource(in: "![](assets/a.png)") == "assets/a.png")
        #expect(MarkdownImages.firstLocalSource(in: "前面有字 ![图](assets/%E5%9B%BE.png) 后面") == "assets/图.png")
        #expect(MarkdownImages.firstLocalSource(in: "![](https://example.com/a.png)") == nil)
        #expect(MarkdownImages.firstLocalSource(in: "[链接](assets/a.png)") == nil)
        #expect(MarkdownImages.firstLocalSource(in: "没有图片") == nil)
    }

    @Test func 显示大小_只缩不放() {
        #expect(MarkdownImages.displaySize(CGSize(width: 200, height: 100), maxWidth: 600, maxHeight: 400) == CGSize(width: 200, height: 100))
        #expect(MarkdownImages.displaySize(CGSize(width: 1200, height: 600), maxWidth: 600, maxHeight: 400) == CGSize(width: 600, height: 300))
        #expect(MarkdownImages.displaySize(CGSize(width: 400, height: 1600), maxWidth: 600, maxHeight: 400) == CGSize(width: 100, height: 400))
    }

    @Test func 存进文稿旁边的assets_名字不重复() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("folio-img-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sheet = folder.appendingPathComponent("一.md")
        let now = Date(timeIntervalSince1970: 1_791_000_000)
        let a = try ImageAssets.save(Data([1, 2, 3]), ext: "PNG", besides: sheet, now: now)
        let b = try ImageAssets.save(Data([4, 5]), ext: "png", besides: sheet, now: now)
        #expect(a.hasPrefix("assets/图片-") && a.hasSuffix(".png"))
        #expect(a != b)
        #expect(!a.contains(" ") && !b.contains(" "))
        #expect(try Data(contentsOf: folder.appendingPathComponent(a)) == Data([1, 2, 3]))
        #expect(ImageAssets.markdown(for: a) == "![](\(a))")
    }
}

@Suite("插图片的位置")
struct InsertBlockTests {
    func apply(_ e: TextEdit, to text: String) -> String {
        (text as NSString).replacingCharacters(in: e.range, with: e.replacement)
    }

    @Test func 在一行中间插_自成一行() {
        let text = "前半后半"
        let e = MarkupEditor.insertBlock("![](a.png)", text: text, selection: NSRange(location: 2, length: 0))
        #expect(apply(e, to: text) == "前半\n![](a.png)\n后半")
        #expect(e.selection.location == ("前半\n![](a.png)\n" as NSString).length)
    }

    @Test func 在空行上插_不多加换行() {
        let text = "甲\n\n乙"
        let e = MarkupEditor.insertBlock("![](a.png)", text: text, selection: NSRange(location: 2, length: 0))
        #expect(apply(e, to: text) == "甲\n![](a.png)\n乙")
    }

    @Test func 在文末插() {
        let text = "甲"
        let e = MarkupEditor.insertBlock("![](a.png)", text: text, selection: NSRange(location: 1, length: 0))
        #expect(apply(e, to: text) == "甲\n![](a.png)\n")
    }

    @Test func 选中了字就替换掉() {
        let text = "甲乙丙"
        let e = MarkupEditor.insertBlock("![](a.png)", text: text, selection: NSRange(location: 1, length: 1))
        #expect(apply(e, to: text) == "甲\n![](a.png)\n丙")
    }
}

@MainActor
@Suite("编辑器里的图片预览")
struct ImagePreviewStylingTests {
    let theme = EditorTheme.standard

    func styled(_ text: String, sizes: [String: CGSize]) -> NSMutableAttributedString {
        let styler = MarkdownStyler(theme: theme)
        styler.imageResolver = { src, _ in sizes[src].map { (key: "/lib/" + src, size: $0) } }
        let s = NSMutableAttributedString(string: text)
        styler.styleAll(s)
        return s
    }

    @Test func 有图片的那一段_底下留出图片的高度() {
        let text = "正文\n![](assets/a.png)\n后文"
        let s = styled(text, sizes: ["assets/a.png": CGSize(width: 300, height: 200)])
        let at = (text as NSString).range(of: "![](").location
        let info = s.attribute(.folioImage, at: at, effectiveRange: nil) as? FolioImageInfo
        #expect(info?.path == "/lib/assets/a.png")
        #expect(info?.size == CGSize(width: 300, height: 200))
        let p = s.attribute(.paragraphStyle, at: at, effectiveRange: nil) as! NSParagraphStyle
        #expect(p.paragraphSpacing >= 200)
        // 别的段不受影响
        #expect(s.attribute(.folioImage, at: 0, effectiveRange: nil) == nil)
        #expect((s.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as! NSParagraphStyle).paragraphSpacing < 200)
    }

    @Test func 找不到图片就照常显示文字() {
        let s = styled("![](assets/missing.png)", sizes: [:])
        #expect(s.attribute(.folioImage, at: 0, effectiveRange: nil) == nil)
    }

    @Test func 改了图片那行_重排后换成新的() {
        let styler = MarkdownStyler(theme: theme)
        styler.imageResolver = { src, _ in src == "assets/a.png" ? (key: "/lib/a", size: CGSize(width: 10, height: 10)) : nil }
        let s = NSMutableAttributedString(string: "![](assets/a.png)")
        styler.styleAll(s)
        #expect(s.attribute(.folioImage, at: 0, effectiveRange: nil) != nil)
        s.replaceCharacters(in: NSRange(location: 11, length: 1), with: "b")   // a.png → b.png
        styler.restyle(s, editedRange: NSRange(location: 11, length: 1))
        #expect(s.attribute(.folioImage, at: 0, effectiveRange: nil) == nil)
    }
}
