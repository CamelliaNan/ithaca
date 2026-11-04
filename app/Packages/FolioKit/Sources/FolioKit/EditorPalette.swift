import Foundation

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// 编辑器配色（Ulysses §3.5 主题）。做法：不做一个个调颜色的主题编辑器，给四套现成的，
/// 每套分浅色、深色，跟着「外观」（跟随系统 / 浅 / 深）走。只管编辑器，侧栏、列表、Dashboard 照系统的。
public enum EditorPalette: String, Codable, CaseIterable, Sendable {
    /// 和以前一样：系统的颜色
    case standard
    /// 米黄的纸，暖棕的链接
    case paper
    /// 浅灰绿底，看久了不累
    case sage
    /// 冷白 / 深灰底，深色时字是暖的，链接是琥珀色（和图标上的光标一个颜色）
    case ink

    public var title: String {
        switch self {
        case .standard: "默认"
        case .paper: "纸张"
        case .sage: "护眼"
        case .ink: "墨"
        }
    }

    /// 浅色、深色各一组：底、正文、淡掉的标记、批注、链接 / 代码 / 公式、高亮底
    struct Hex {
        var background: UInt32, text: UInt32, markup: UInt32, comment: UInt32, accent: UInt32, highlight: UInt32, highlightAlpha: CGFloat
    }

    var hex: (light: Hex, dark: Hex)? {
        switch self {
        case .standard: nil
        case .paper: (Hex(background: 0xF6F1E7, text: 0x2E2A24, markup: 0xB5AB97, comment: 0x857C6F, accent: 0x9A5B2E, highlight: 0xF0CF6E, highlightAlpha: 0.5),
                      Hex(background: 0x25211C, text: 0xE6DED0, markup: 0x6F675B, comment: 0xA39A8B, accent: 0xD9A066, highlight: 0x8A6A1F, highlightAlpha: 0.55))
        case .sage: (Hex(background: 0xE5ECE2, text: 0x25302A, markup: 0x9AAA9C, comment: 0x67766A, accent: 0x3A7558, highlight: 0xE6D47E, highlightAlpha: 0.55),
                     Hex(background: 0x1B221E, text: 0xD3DDD4, markup: 0x5A695E, comment: 0x92A295, accent: 0x7FBF9C, highlight: 0x6E6A2E, highlightAlpha: 0.6))
        case .ink: (Hex(background: 0xF3F2EE, text: 0x1C1E24, markup: 0xA4A7AE, comment: 0x666A73, accent: 0x2F5D8A, highlight: 0xF0D67A, highlightAlpha: 0.5),
                    Hex(background: 0x16181C, text: 0xE8E0D2, markup: 0x595C63, comment: 0x9C968C, accent: 0xD4A85E, highlight: 0x6B5A2A, highlightAlpha: 0.65))
        }
    }

    // MARK: - 颜色（跟着浅色 / 深色变）

    public var background: PlatformColor {
        guard let hex else {
            #if canImport(AppKit)
            return .textBackgroundColor
            #else
            return .systemBackground
            #endif
        }
        return Self.dynamic(hex.light.background, hex.dark.background)
    }

    public var text: PlatformColor {
        guard let hex else {
            #if canImport(AppKit)
            return .labelColor
            #else
            return .label
            #endif
        }
        return Self.dynamic(hex.light.text, hex.dark.text)
    }

    public var markup: PlatformColor {
        guard let hex else {
            #if canImport(AppKit)
            return .tertiaryLabelColor
            #else
            return .tertiaryLabel
            #endif
        }
        return Self.dynamic(hex.light.markup, hex.dark.markup)
    }

    public var comment: PlatformColor {
        guard let hex else {
            #if canImport(AppKit)
            return .secondaryLabelColor
            #else
            return .secondaryLabel
            #endif
        }
        return Self.dynamic(hex.light.comment, hex.dark.comment)
    }

    public var accent: PlatformColor {
        guard let hex else { return .systemBlue }
        return Self.dynamic(hex.light.accent, hex.dark.accent)
    }

    public var highlight: PlatformColor {
        guard let hex else { return PlatformColor.systemYellow.withAlphaComponent(0.35) }
        return Self.dynamic(hex.light.highlight, hex.dark.highlight, alpha: (hex.light.highlightAlpha, hex.dark.highlightAlpha))
    }

    /// AI 改过的地方的淡底（直接改模式）：链接色打淡，四套配色都跟着走
    public var aiChanged: PlatformColor { accent.withAlphaComponent(0.16) }

    /// 表格边线：比淡掉的标记再淡一点
    public var border: PlatformColor {
        guard hex != nil else {
            #if canImport(AppKit)
            return .separatorColor
            #else
            return .separator
            #endif
        }
        return markup.withAlphaComponent(0.6)
    }

    static func color(_ hex: UInt32, alpha: CGFloat = 1) -> PlatformColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255, g = CGFloat((hex >> 8) & 0xFF) / 255, b = CGFloat(hex & 0xFF) / 255
        #if canImport(AppKit)
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
        #else
        return UIColor(red: r, green: g, blue: b, alpha: alpha)
        #endif
    }

    static func dynamic(_ light: UInt32, _ dark: UInt32, alpha: (CGFloat, CGFloat) = (1, 1)) -> PlatformColor {
        let l = color(light, alpha: alpha.0), d = color(dark, alpha: alpha.1)
        #if canImport(AppKit)
        return NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? d : l }
        #else
        return UIColor { $0.userInterfaceStyle == .dark ? d : l }
        #endif
    }
}
