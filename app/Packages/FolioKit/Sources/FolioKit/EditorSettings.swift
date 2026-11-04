import Foundation

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// 编辑器外观和写作环境的设置（Ulysses 的编辑器设置 + 打字机）。存成 JSON；缺的字段用默认值，加新设置不会读坏旧的。
public struct EditorSettings: Codable, Equatable, Sendable {
    public enum FontChoice: String, Codable, CaseIterable, Sendable { case system, serif, rounded, mono }
    public enum Appearance: String, Codable, CaseIterable, Sendable { case system, light, dark }
    public enum FixedScrolling: String, Codable, CaseIterable, Sendable { case off, top, middle, bottom }
    public enum Highlight: String, Codable, CaseIterable, Sendable { case off, line, sentence, paragraph }

    public var font: FontChoice = .system
    /// nil = 平台默认（Mac 16、手机 17）。
    public var fontSize: Double?
    public var zoom: Double = 1
    /// 行高（行距倍数）。
    public var lineHeight: Double = 1.5
    /// 段距、首行缩进：以字号为单位（2 = 两个字宽）。
    public var paragraphSpacing: Double = 0
    public var firstLineIndent: Double = 0
    /// 正文栏最宽多少点。
    public var lineWidth: Double = 680
    public var appearance: Appearance = .system
    /// 编辑器配色（默认 / 纸张 / 护眼 / 墨）
    public var palette: EditorPalette = .standard
    // 打字机（Ulysses 39 版起拆成三项）
    public var lineMarker = false
    public var fixedScrolling: FixedScrolling = .off
    public var highlight: Highlight = .off

    public static let zoomRange: ClosedRange<Double> = 0.6...2.5
    public var clampedZoom: Double { min(max(zoom, Self.zoomRange.lowerBound), Self.zoomRange.upperBound) }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = EditorSettings()
        font = try c.decodeIfPresent(FontChoice.self, forKey: .font) ?? d.font
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize)
        zoom = try c.decodeIfPresent(Double.self, forKey: .zoom) ?? d.zoom
        lineHeight = try c.decodeIfPresent(Double.self, forKey: .lineHeight) ?? d.lineHeight
        paragraphSpacing = try c.decodeIfPresent(Double.self, forKey: .paragraphSpacing) ?? d.paragraphSpacing
        firstLineIndent = try c.decodeIfPresent(Double.self, forKey: .firstLineIndent) ?? d.firstLineIndent
        lineWidth = try c.decodeIfPresent(Double.self, forKey: .lineWidth) ?? d.lineWidth
        appearance = try c.decodeIfPresent(Appearance.self, forKey: .appearance) ?? d.appearance
        // 以后加了新配色、这台设备的版本还不认得：用默认的，别的设置照读
        palette = (try? c.decodeIfPresent(EditorPalette.self, forKey: .palette)) ?? d.palette
        lineMarker = try c.decodeIfPresent(Bool.self, forKey: .lineMarker) ?? d.lineMarker
        fixedScrolling = try c.decodeIfPresent(FixedScrolling.self, forKey: .fixedScrolling) ?? d.fixedScrolling
        highlight = try c.decodeIfPresent(Highlight.self, forKey: .highlight) ?? d.highlight
    }
}

extension EditorTheme {
    public init(settings s: EditorSettings) {
        self = .standard
        fontSize = CGFloat((s.fontSize ?? Double(fontSize)) * s.clampedZoom)
        lineHeightMultiple = CGFloat(s.lineHeight)
        paragraphSpacing = fontSize * CGFloat(s.paragraphSpacing)
        firstLineIndent = fontSize * CGFloat(s.firstLineIndent)
        fontChoice = s.font
        columnWidth = CGFloat(s.lineWidth)
        palette = s.palette
        textColor = s.palette.text
        markupColor = s.palette.markup
        accentColor = s.palette.accent
        commentColor = s.palette.comment
        highlightColor = s.palette.highlight
    }
}

extension PlatformFont {
    func withDesign(_ choice: EditorSettings.FontChoice) -> PlatformFont {
        #if canImport(AppKit)
        let design: NSFontDescriptor.SystemDesign = switch choice {
        case .system: .default
        case .serif: .serif
        case .rounded: .rounded
        case .mono: .monospaced
        }
        guard let d = fontDescriptor.withDesign(design) else { return self }
        return NSFont(descriptor: d, size: pointSize) ?? self
        #else
        let design: UIFontDescriptor.SystemDesign = switch choice {
        case .system: .default
        case .serif: .serif
        case .rounded: .rounded
        case .mono: .monospaced
        }
        guard let d = fontDescriptor.withDesign(design) else { return self }
        return UIFont(descriptor: d, size: pointSize)
        #endif
    }
}
