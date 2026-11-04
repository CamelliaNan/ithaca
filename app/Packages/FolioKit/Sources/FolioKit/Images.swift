import Foundation
import CoreGraphics

/// 文稿里的图片：找出来、算显示多大、存进文稿旁边的 assets/。
public enum MarkdownImages {
    /// 一行里第一张本地图片的路径（解掉百分号编码）；网络图片不算（不替用户往外发请求）。
    public static func firstLocalSource(in line: String) -> String? {
        let ns = line as NSString
        for m in MarkdownExport.imageLink.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
            let src = ns.substring(with: m.range(at: 2))
            if src.contains("://") || src.hasPrefix("data:") { continue }
            return src.removingPercentEncoding ?? src
        }
        return nil
    }

    /// 按比例缩到放得下，小图不放大。
    public static func displaySize(_ size: CGSize, maxWidth: CGFloat, maxHeight: CGFloat) -> CGSize {
        guard size.width > 0, size.height > 0 else { return .zero }
        let scale = min(1, maxWidth / size.width, maxHeight / size.height)
        return CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }
}

public enum ImageAssets {
    public static let folderName = "assets"

    /// 存进文稿所在文件夹的 assets/，名字「图片-20261008-160102.png」，重名自动编号。返回相对路径（写进正文用）。
    public static func save(_ data: Data, ext: String, besides sheet: URL, now: Date = Date()) throws -> String {
        let folder = sheet.deletingLastPathComponent().appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let e = ext.lowercased().isEmpty ? "png" : ext.lowercased()
        let name = uniqueName("图片-" + f.string(from: now), ext: e, in: folder)
        try FileOps.write(data, to: folder.appendingPathComponent(name))
        return folderName + "/" + name
    }

    /// assets/ 里不重名的文件名。重名时 Naming 会加「 (2)」，路径里不要空格，换成 -2。
    static func uniqueName(_ stem: String, ext: String, in folder: URL) -> String {
        var name = Naming.unique(stem, ext: ext, in: folder)
        name = name.replacingOccurrences(of: " (", with: "-").replacingOccurrences(of: ")", with: "")
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) {
            name = Naming.unique((name as NSString).deletingPathExtension + "-1", ext: ext, in: folder)
                .replacingOccurrences(of: " (", with: "-").replacingOccurrences(of: ")", with: "")
        }
        return name
    }

    public static func markdown(for path: String) -> String { "![](\(path))" }
}

/// 编辑器里一张图片要画在哪段下面、画多大（排版器放在属性里，文字视图读它来画）。
public final class FolioImageInfo: NSObject, @unchecked Sendable {
    public let path: String
    public let size: CGSize

    public init(path: String, size: CGSize) {
        self.path = path
        self.size = size
    }

    public override func isEqual(_ object: Any?) -> Bool {
        guard let o = object as? FolioImageInfo else { return false }
        return o.path == path && o.size == size
    }

    public override var hash: Int { path.hashValue ^ Int(size.width) ^ (Int(size.height) << 16) }
}

extension NSAttributedString.Key {
    /// 这一段下面要画的图片（FolioImageInfo）。
    public static let folioImage = NSAttributedString.Key("folio.image")
}

extension MarkupEditor {
    /// 插一段自成一行的东西（图片）：前后不是行首 / 行尾就补换行，空行上插不多加。光标放到它后面那一行。
    public static func insertBlock(_ block: String, text: String, selection: NSRange) -> TextEdit {
        let ns = text as NSString
        let start = min(selection.location, ns.length)
        let end = min(NSMaxRange(selection), ns.length)
        let atLineStart = start == 0 || ns.character(at: start - 1) == 0x0A
        let atLineEnd = end == ns.length || ns.character(at: end) == 0x0A
        var range = NSRange(location: start, length: end - start)
        var replacement = (atLineStart ? "" : "\n") + block
        if atLineEnd && end < ns.length {
            // 空行上插：把那个换行当作块后面的换行
            if atLineStart { range.length += 1 }
            replacement += "\n"
        } else {
            replacement += "\n"
        }
        let caret = range.location + (replacement as NSString).length
        return TextEdit(range: range, replacement: replacement, selection: NSRange(location: caret, length: 0))
    }
}
