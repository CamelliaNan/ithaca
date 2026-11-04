import FolioKit
import Foundation
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 粘贴成什么（Ulysses 的 Paste As）。
enum PasteFormat: String, CaseIterable, Identifiable {
    /// 网页、Word、Pages 复制来的：加粗斜体链接标题列表变成 Markdown
    case richText
    /// 剪贴板里是 Markdown 就原样贴，是网页源码就转成 Markdown
    case markdownOrHTML
    /// 去掉标记，只要字
    case plainText
    /// 包成代码块
    case codeBlock
    /// 原样，一个字不动
    case raw

    var id: String { rawValue }

    var title: String {
        switch self {
        case .richText: "从富文本转换"
        case .markdownOrHTML: "从 Markdown / 网页源码转换"
        case .plainText: "纯文本（去掉标记）"
        case .codeBlock: "代码块"
        case .raw: "原样"
        }
    }
}

/// 智能拷贝粘贴（Ulysses 的 Copy As / Paste As）：选中的字拷贝成 Markdown / 网页 / 纯文本 / 富文本；
/// 剪贴板里的东西按选的方式转成 Markdown 贴进来。记住上次用的方式（⌥⌘C / ⌥⌘V 照它来）。
@MainActor
enum SmartClipboard {
    private static let copyKey = "smartCopyLast", pasteKey = "smartPasteLast"

    static var lastCopy: CopyFormat {
        get { CopyFormat.allCases.first { "\($0)" == UserDefaults.standard.string(forKey: copyKey) } ?? .richText }
        set { UserDefaults.standard.set("\(newValue)", forKey: copyKey) }
    }

    static var lastPaste: PasteFormat {
        get { UserDefaults.standard.string(forKey: pasteKey).flatMap(PasteFormat.init(rawValue:)) ?? .richText }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: pasteKey) }
    }

    /// 拷贝一段 Markdown。base：这段字所在那篇的文件夹（图片的相对路径从它算）。
    static func copy(_ format: CopyFormat, markdown: String, base: URL?) {
        lastCopy = format
        let md = base.map { MarkdownExport.absolutizeImages(markdown, base: $0) } ?? markdown
        ExportService.copy(format, markdown: md)
    }

    /// 剪贴板里的东西按这种方式转好的字（代码块的包法要看贴在哪，由编辑器做）。剪贴板里没字返回 nil。
    static func text(_ format: PasteFormat) -> String? {
        lastPaste = format
        let plain = pasteboardString()
        switch format {
        case .richText:
            if let rtf = pasteboardData(UTType.rtf), let attr = RichTextConverter.attributed(rtf: rtf) {
                return RichTextConverter.markdown(from: attr)
            }
            if let html = pasteboardHTML(), let attr = RichTextConverter.attributed(html: html) {
                return RichTextConverter.markdown(from: attr)
            }
            return plain
        case .markdownOrHTML:
            guard let plain else { return nil }
            if RichTextConverter.looksLikeHTML(plain), let attr = RichTextConverter.attributed(html: plain) {
                return RichTextConverter.markdown(from: attr)
            }
            return plain
        case .plainText:
            return plain.map(MarkdownExport.plainText)
        case .codeBlock, .raw:
            return plain
        }
    }

    // MARK: - 剪贴板

    private static func pasteboardString() -> String? {
        #if os(macOS)
        NSPasteboard.general.string(forType: .string)
        #else
        UIPasteboard.general.string
        #endif
    }

    private static func pasteboardData(_ type: UTType) -> Data? {
        #if os(macOS)
        NSPasteboard.general.data(forType: NSPasteboard.PasteboardType(type.identifier))
        #else
        UIPasteboard.general.data(forPasteboardType: type.identifier)
        #endif
    }

    private static func pasteboardHTML() -> String? {
        #if os(macOS)
        NSPasteboard.general.string(forType: .html)
        #else
        pasteboardData(.html).map { String(decoding: $0, as: UTF8.self) }
        #endif
    }
}
