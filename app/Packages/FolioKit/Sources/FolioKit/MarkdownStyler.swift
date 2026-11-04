import Foundation

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// 编辑器的样子。数值先照 Ulysses 默认的观感定，之后做成设置项。
public struct EditorTheme {
    public var fontSize: CGFloat
    public var lineHeightMultiple: CGFloat
    public var paragraphSpacing: CGFloat
    /// 正文左边留出的槽，标题的 `##` 挂在这里面。
    public var gutter: CGFloat
    public var headingScale: [CGFloat]
    public var textColor: PlatformColor
    public var markupColor: PlatformColor
    public var accentColor: PlatformColor
    public var commentColor: PlatformColor
    public var highlightColor: PlatformColor
    /// 正文段落首行多缩进多少点（中文小说常用两个字）。
    public var firstLineIndent: CGFloat = 0
    public var fontChoice: EditorSettings.FontChoice = .system
    /// 正文栏最宽多少点（不含左边挂标题井号的槽）。
    public var columnWidth: CGFloat = 680
    /// 配色（底色、表格边线在这里取；正文那几种颜色上面已经按它填好）
    public var palette: EditorPalette = .standard
    public var backgroundColor: PlatformColor { palette.background }
    public var borderColor: PlatformColor { palette.border }

    public static var standard: EditorTheme {
        let palette = EditorPalette.standard
        #if canImport(AppKit)
        let size: CGFloat = 16
        #else
        let size: CGFloat = 17
        #endif
        // 标题井号挂进去的槽：手机屏窄，留小一点
        #if os(iOS)
        let gutter: CGFloat = UIDevice.current.userInterfaceIdiom == .phone ? 30 : 44
        #else
        let gutter: CGFloat = 44
        #endif
        return EditorTheme(
            fontSize: size,
            lineHeightMultiple: 1.5,
            paragraphSpacing: 0,
            gutter: gutter,
            headingScale: [1.75, 1.45, 1.2, 1.08, 1.0, 1.0],
            textColor: palette.text,
            markupColor: palette.markup,
            accentColor: palette.accent,
            commentColor: palette.comment,
            highlightColor: palette.highlight
        )
    }

    var bodyFont: PlatformFont { PlatformFont.systemFont(ofSize: fontSize).withDesign(fontChoice) }
    var codeFont: PlatformFont { .monospacedSystemFont(ofSize: fontSize * 0.9, weight: .regular) }

    func headingFont(level: Int) -> PlatformFont {
        let scale = headingScale[max(0, min(level, headingScale.count) - 1)]
        return PlatformFont.systemFont(ofSize: (fontSize * scale).rounded(), weight: .bold).withDesign(fontChoice)
    }
}

extension NSAttributedString.Key {
    /// 这一段排成了什么块。改动后靠它判断后面的段要不要跟着重排（比如加了一个 ``` ）。
    static let folioBlock = NSAttributedString.Key("folio.block")
}

/// 把 Markdown 的样子画到文字上：只改属性，不改字。
public final class MarkdownStyler {
    public let theme: EditorTheme
    /// 图片：给图片的路径和它在文字里的位置，回答它在磁盘上是哪个（key）、显示多大；找不到就 nil（照常显示文字）。
    public var imageResolver: ((_ src: String, _ location: Int) -> (key: String, size: CGSize)?)?
    /// 文稿之间的链接指不到东西了吗（给链接的目标和它在文字里的位置）。断了的显示成灰色虚线，一眼看得出。
    public var isBrokenLink: ((_ destination: String, _ location: Int) -> Bool)?
    /// 表格最宽多少点（文字视图给，跟着窗口 / 屏幕宽度变）。nil 时按正文栏宽。
    public var tableWidth: (() -> CGFloat)?
    /// 光标（选区）在这段范围里吗（一张表格、一个公式）：在就照文字排（好改），不在就画成格子 / 公式。
    public var isEditing: ((NSRange) -> Bool)?
    /// 公式：给 LaTeX 和是不是单独一行，回答排出来多大（App 用 SwiftMath 排）；排不出来返回 nil，照原文显示。
    public var mathRenderer: ((_ latex: String, _ display: Bool) -> FolioMathInfo?)?
    /// 图片上下留的空。
    static let imageGap: CGFloat = 10

    public init(theme: EditorTheme) {
        self.theme = theme
    }

    public func styleAll(_ text: NSMutableAttributedString) {
        _ = restyle(text, from: 0, through: (text.string as NSString).length, inCode: false)
    }

    /// 编辑后重排：先排被改的段，再往后排到样子不再变的那一段为止。返回实际重排的范围。
    /// batched：自己包一层 begin/endEditing。在 NSTextStorage 的 didProcessEditing 里调用时传 false。
    @discardableResult
    public func restyle(_ text: NSMutableAttributedString, editedRange: NSRange, batched: Bool = true) -> NSRange {
        let ns = text.string as NSString
        let loc = min(editedRange.location, ns.length)
        let edited = ns.paragraphRange(for: NSRange(location: loc, length: min(editedRange.length, ns.length - loc)))
        var inCode = false
        if edited.location > 0 {
            let prev = text.attribute(.folioBlock, at: edited.location - 1, effectiveRange: nil) as? String
            inCode = prev == BlockKey.code || prev == BlockKey.fenceOpen
        }
        return restyle(text, from: edited.location, through: NSMaxRange(edited), inCode: inCode, batched: batched)
    }

    private func restyle(_ text: NSMutableAttributedString, from start: Int, through mustReach: Int, inCode startInCode: Bool, batched: Bool = true) -> NSRange {
        let ns = text.string as NSString
        var loc = start
        var inCode = startInCode
        if batched { text.beginEditing() }
        defer { if batched { text.endEditing() } }
        while loc < ns.length || (loc == start && ns.length == 0) {
            let para = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            let lineLength = para.length - newlineLength(ns, para)
            let line = ns.substring(with: NSRange(location: para.location, length: lineLength))
            // 几篇连着显示时的分隔行：自己一种样子，前一篇没关的代码块到这里为止
            if line == CompositeText.separatorLine {
                inCode = false
                if loc >= mustReach, text.attribute(.folioBlock, at: para.location, effectiveRange: nil) as? String == BlockKey.separator {
                    break
                }
                styleSeparator(text, paragraph: para)
                loc = NSMaxRange(para)
                continue
            }
            let markup = MarkupParser.parse(line: line, inCodeBlock: inCode)
            let key = BlockKey.of(markup.block, closing: inCode)
            if markup.block == .codeFence { inCode.toggle() }

            if loc >= mustReach, para.length > 0,
               text.attribute(.folioBlock, at: para.location, effectiveRange: nil) as? String == key {
                break  // 后面的段样子没变，停
            }
            style(text, paragraph: para, lineLength: lineLength, markup: markup, key: key)
            loc = NSMaxRange(para)
            if para.length == 0 { break }
        }
        let styled = NSRange(location: start, length: loc - start)
        // 表格整张一起排（列宽看所有行）：改到的那张重画，或者变回文字
        styleTables(text, near: styled)
        return styled
    }

    private func newlineLength(_ ns: NSString, _ para: NSRange) -> Int {
        guard para.length > 0 else { return 0 }
        let last = ns.character(at: NSMaxRange(para) - 1)
        if last == 0x0A {
            return para.length >= 2 && ns.character(at: NSMaxRange(para) - 2) == 0x0D ? 2 : 1
        }
        return last == 0x0D || last == 0x2029 || last == 0x2028 ? 1 : 0
    }

    // MARK: - 一段

    func style(_ text: NSMutableAttributedString, paragraph para: NSRange, lineLength: Int, markup: LineMarkup, key: String) {
        guard para.length > 0 else { return }
        let base = para.location
        let line = NSRange(location: base, length: lineLength)
        func abs(_ r: NSRange) -> NSRange { NSRange(location: base + r.location, length: r.length) }

        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = theme.lineHeightMultiple
        style.paragraphSpacing = theme.paragraphSpacing
        style.firstLineHeadIndent = theme.gutter
        style.headIndent = theme.gutter

        var font = theme.bodyFont
        if case .heading(let level) = markup.block { font = theme.headingFont(level: level) }
        if markup.block == .code || markup.block == .codeFence { font = theme.codeFont }

        // 段落样式先算完再设：设进去之后再改同一个对象不保证生效
        let markerWidth = markup.marker.map { width(of: (text.string as NSString).substring(with: abs($0)), font: font) } ?? 0
        switch markup.block {
        case .heading:
            style.firstLineHeadIndent = max(0, theme.gutter - markerWidth)
            style.paragraphSpacingBefore = theme.fontSize * 0.4
        case .footnote:
            // [^1]: 和标题的井号一样挂进左边的槽，注释的字和正文对齐
            style.firstLineHeadIndent = max(0, theme.gutter - markerWidth)
        case .blockquote, .unorderedList, .orderedList:
            style.headIndent = theme.gutter + markerWidth
        case .paragraph:
            style.firstLineHeadIndent = theme.gutter + theme.firstLineIndent
        default:
            break
        }
        // 有图片：底下留出图片的高度，文字视图把图画在那里（文字本身不动）
        var image: FolioImageInfo?
        if markup.inlines.contains(where: { $0.kind == .image }), let resolver = imageResolver,
           let src = MarkdownImages.firstLocalSource(in: (text.string as NSString).substring(with: line)),
           let found = resolver(src, base), found.size.height > 0 {
            image = FolioImageInfo(path: found.key, size: found.size)
            style.paragraphSpacing += found.size.height + Self.imageGap * 2
        }
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: theme.textColor,
            .paragraphStyle: style.copy() as! NSParagraphStyle,
            .folioBlock: key,
        ]
        if let image { attrs[.folioImage] = image }
        text.setAttributes(attrs, range: para)

        switch markup.block {
        case .blockquote:
            text.addAttributes([.foregroundColor: theme.accentColor, .obliqueness: 0.12], range: line)
        case .divider, .codeFence:
            text.addAttribute(.foregroundColor, value: theme.markupColor, range: line)
        case .comment, .footnote:
            text.addAttribute(.foregroundColor, value: theme.commentColor, range: line)
        case .table:
            // 光标在表格里时照文字排：竖线变淡，分隔行整行变淡
            let lineText = (text.string as NSString).substring(with: line)
            if MarkupParser.isTableSeparator(lineText) {
                text.addAttribute(.foregroundColor, value: theme.markupColor, range: line)
            } else {
                let ns = lineText as NSString
                for i in 0..<ns.length where ns.character(at: i) == 0x7C && (i == 0 || ns.character(at: i - 1) != 0x5C) {
                    text.addAttribute(.foregroundColor, value: theme.markupColor, range: NSRange(location: base + i, length: 1))
                }
            }
        default:
            break
        }

        for span in markup.inlines {
            let r = abs(span.range)
            switch span.kind {
            case .strong:
                text.enumerateAttribute(.font, in: r) { value, sub, _ in
                    if let f = value as? PlatformFont { text.addAttribute(.font, value: f.bold, range: sub) }
                }
            case .emphasis:
                text.addAttribute(.obliqueness, value: 0.18, range: r)
            case .code:
                text.addAttribute(.font, value: theme.codeFont, range: r)
            case .strikethrough:
                text.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: r)
            case .highlight:
                text.addAttribute(.backgroundColor, value: theme.highlightColor, range: r)
            case .link:
                let tail = (text.string as NSString).substring(with: abs(span.markup[1]))
                if let broken = isBrokenLink, broken(SheetLinks.destination(inTail: tail), base) {
                    text.addAttributes([
                        .foregroundColor: theme.commentColor,
                        .underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDash.rawValue,
                        .underlineColor: theme.markupColor,
                    ], range: r)
                } else {
                    text.addAttribute(.foregroundColor, value: theme.accentColor, range: r)
                }
            case .image:
                text.addAttribute(.foregroundColor, value: theme.accentColor, range: r)
            case .footnoteRef:
                // 编号显示成蓝色小上标，[^ ] 变淡
                let label = NSRange(location: r.location + 2, length: max(0, r.length - 3))
                text.addAttributes([
                    .foregroundColor: theme.accentColor,
                    // 抬高得不超过正文字的顶，不然这一行会被撑高
                    .font: theme.bodyFont.withSize(theme.fontSize * 0.68),
                    .baselineOffset: theme.fontSize * 0.26,
                ], range: label)
            case .comment:
                text.addAttribute(.foregroundColor, value: theme.commentColor, range: r)
            case .math, .displayMath:
                text.addAttributes([.font: theme.codeFont, .foregroundColor: theme.accentColor], range: r)
            case .escape:
                break
            }
        }
        // 标记符号最后上色，压过上面的颜色
        if let m = markup.marker, markup.block != .divider, markup.block != .codeFence {
            text.addAttribute(.foregroundColor, value: theme.markupColor, range: abs(m))
        }
        for span in markup.inlines where span.kind != .comment {
            for m in span.markup { text.addAttribute(.foregroundColor, value: theme.markupColor, range: abs(m)) }
        }
        // 公式最后排：光标不在里面的画出来（原文藏起来），在里面的照原文、单独一行的下面带预览
        styleMath(text, paragraph: para, line: line, markup: markup)
    }

    /// 分隔行：居中、淡色，上下多留点空。
    private func styleSeparator(_ text: NSMutableAttributedString, paragraph para: NSRange) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineHeightMultiple = theme.lineHeightMultiple
        style.paragraphSpacingBefore = theme.fontSize * 1.2
        style.paragraphSpacing = theme.fontSize * 1.2
        style.firstLineHeadIndent = theme.gutter
        style.headIndent = theme.gutter
        text.setAttributes([
            .font: theme.bodyFont,
            .foregroundColor: theme.markupColor,
            .paragraphStyle: style.copy() as! NSParagraphStyle,
            .folioBlock: BlockKey.separator,
        ], range: para)
    }

    private func width(of string: String, font: PlatformFont) -> CGFloat {
        ceil((string as NSString).size(withAttributes: [.font: font]).width)
    }
}

/// 存在 .folioBlock 里的值。代码围栏分开 / 合，后一段才知道自己在不在代码块里。
enum BlockKey {
    static let code = "code"
    static let fenceOpen = "fence.open"
    static let fenceClose = "fence.close"
    static let separator = "separator"

    static func of(_ block: BlockKind, closing: Bool) -> String {
        switch block {
        case .codeFence: return closing ? fenceClose : fenceOpen
        case .code: return code
        case .heading(let level): return "h\(level)"
        default: return String(describing: block)
        }
    }
}

extension PlatformFont {
    var bold: PlatformFont {
        #if canImport(AppKit)
        let d = fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(.bold))
        return NSFont(descriptor: d, size: pointSize) ?? self
        #else
        guard let d = fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(.traitBold)) else { return self }
        return UIFont(descriptor: d, size: pointSize)
        #endif
    }
}
