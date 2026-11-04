import FolioKit
import ImageIO
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
typealias PlatformImage = NSImage
#else
import UIKit
typealias PlatformImage = UIImage
#endif

/// 编辑器里的图片：读尺寸（只读文件头，很快）、按需读整张、缓存。
final class ImageCache: @unchecked Sendable {
    static let shared = ImageCache()
    private let images = NSCache<NSString, PlatformImage>()
    private var sizes: [String: CGSize] = [:]
    private let lock = NSLock()

    /// 图片的大小（点）：带 DPI 的按 DPI 换算（截图多是 144，显示成一半大）。
    func pointSize(of path: String) -> CGSize? {
        lock.lock()
        if let s = sizes[path] { lock.unlock(); return s }
        lock.unlock()
        let url = URL(fileURLWithPath: path) as CFURL
        guard let src = CGImageSourceCreateWithURL(url, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let h = props[kCGImagePropertyPixelHeight] as? CGFloat else { return nil }
        let dpi = (props[kCGImagePropertyDPIWidth] as? CGFloat) ?? 72
        let scale = dpi > 72 ? dpi / 72 : 1
        let size = CGSize(width: w / scale, height: h / scale)
        lock.lock()
        sizes[path] = size
        lock.unlock()
        return size
    }

    func image(at path: String) -> PlatformImage? {
        if let i = images.object(forKey: path as NSString) { return i }
        guard let i = PlatformImage(contentsOfFile: path) else { return nil }
        images.setObject(i, forKey: path as NSString)
        return i
    }
}

/// 有图片或公式的那一段：照常画字，再把图片画在段落下面留出来的空里、把公式画在给它留的地方
/// （句子里的公式画在原文缩小后让出的宽度里，单独一行的居中，正在改的单独一行公式画在下面当预览）。
final class ImageLayoutFragment: NSTextLayoutFragment {
    private let info: FolioImageInfo?
    /// 段落的左缩进（headIndent）：图片和正文左边对齐。
    private let headIndent: CGFloat
    /// 这一段里的公式（位置相对这一段开头）。
    private let maths: [(range: NSRange, info: FolioMathInfo)]
    /// 公式画成什么颜色（正文的颜色，跟着配色）
    private let textColor: PlatformColor

    init(textElement: NSTextElement, range: NSTextRange?, info: FolioImageInfo?, headIndent: CGFloat, maths: [(range: NSRange, info: FolioMathInfo)],
         textColor: PlatformColor) {
        self.info = info
        self.headIndent = headIndent
        self.maths = maths
        self.textColor = textColor
        super.init(textElement: textElement, range: range)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var padding: CGFloat { textLayoutManager?.textContainer?.lineFragmentPadding ?? 0 }

    /// 正文最后一行有字的底边。全文最后一段后面是空行时，那个空行（光标停的地方）也算在这段的行里：要找最后一行有字的，不然画到空行下面去了。
    private var textBottom: CGFloat {
        let lastText = textLineFragments.last { $0.characterRange.length > 0 } ?? textLineFragments.last
        return lastText?.typographicBounds.maxY ?? 0
    }

    /// 片段的框只包住各行（实测：只有一行时框从首行缩进处开始），所以按文字区左边 + 缩进算，再换成片段里的坐标。
    private var imageRect: CGRect? {
        guard let info else { return nil }
        let x = padding + headIndent - layoutFragmentFrame.minX
        return CGRect(x: x, y: textBottom + MarkdownStylerImageGap.value, width: info.size.width, height: info.size.height)
    }

    /// 正文栏的中线（片段坐标）：单独一行的公式居中画。
    private var columnCenter: CGFloat {
        let width = textLayoutManager?.textContainer?.size.width ?? 600
        let left = padding + headIndent
        return left + (width - padding - left) / 2 - layoutFragmentFrame.minX
    }

    private func mathRects() -> [(key: String, rect: CGRect)] {
        maths.compactMap { range, m in
            switch m.placement {
            case .block:
                let top = textLineFragments.first?.typographicBounds.minY ?? 0
                return (m.key, CGRect(x: columnCenter - m.width / 2, y: top + MarkdownStylerImageGap.math, width: m.width, height: m.height))
            case .below:
                let top = (imageRect?.maxY ?? textBottom) + MarkdownStylerImageGap.math
                return (m.key, CGRect(x: columnCenter - m.width / 2, y: top, width: m.width, height: m.height))
            case .inline:
                // 原文第一个字的位置（它后面让出了公式的宽），基线和正文对齐
                guard let line = textLineFragments.first(where: { NSLocationInRange(range.location, $0.characterRange) }) else { return nil }
                let at = line.locationForCharacter(at: range.location)
                let bounds = line.typographicBounds
                let baseline = bounds.minY + line.glyphOrigin.y
                return (m.key, CGRect(x: bounds.minX + at.x, y: baseline - m.ascent, width: m.width, height: m.height))
            }
        }
    }

    override var renderingSurfaceBounds: CGRect {
        var r = super.renderingSurfaceBounds
        if let i = imageRect { r = r.union(i) }
        for m in mathRects() { r = r.union(m.rect.insetBy(dx: -2, dy: -2)) }
        return r
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        super.draw(at: point, in: context)
        for m in mathRects() {
            drawMath(m.key, in: m.rect.offsetBy(dx: point.x, dy: point.y), context: context, color: textColor)
        }
        guard let info, let rect = imageRect, let image = ImageCache.shared.image(at: info.path) else { return }
        let r = rect.offsetBy(dx: point.x, dy: point.y)
        context.saveGState()
        context.addPath(CGPath(roundedRect: r, cornerWidth: 6, cornerHeight: 6, transform: nil))
        context.clip()
        #if os(macOS)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        image.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        #else
        UIGraphicsPushContext(context)
        image.draw(in: r)
        UIGraphicsPopContext()
        #endif
        context.restoreGState()
    }
}

/// 和排版器里留的空对上。
enum MarkdownStylerImageGap {
    static let value: CGFloat = 10
    static let math: CGFloat = 8
}

/// 给有图片、公式的段落换成会画它们的版式片段，画成格子的表格行换成画格子的片段。
final class ImageFragmentProvider: NSObject, NSTextLayoutManagerDelegate {
    /// 正文颜色（公式用），设置里换了配色时编辑器的协调者改它
    var textColor: PlatformColor = EditorPalette.standard.text

    func textLayoutManager(_ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: NSTextLocation,
                           in textElement: NSTextElement) -> NSTextLayoutFragment {
        if let table = TableRowFragment.make(for: textElement) { return table }
        if let para = textElement as? NSTextParagraph, para.attributedString.length > 0 {
            let s = para.attributedString
            let image = s.attribute(.folioImage, at: 0, effectiveRange: nil) as? FolioImageInfo
            var maths: [(range: NSRange, info: FolioMathInfo)] = []
            s.enumerateAttribute(.folioMath, in: NSRange(location: 0, length: s.length)) { value, range, _ in
                if let m = value as? FolioMathInfo { maths.append((range, m)) }
            }
            if image != nil || !maths.isEmpty {
                let style = s.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
                return ImageLayoutFragment(textElement: textElement, range: textElement.elementRange, info: image,
                                           headIndent: style?.headIndent ?? 0, maths: maths, textColor: textColor)
            }
        }
        return NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
    }
}

/// 粘贴 / 拖进来的图片：按原格式存，手机照片（HEIC）转成 JPEG，其他转 PNG。返回 (数据, 扩展名)。
enum ImageData {
    static func normalized(_ data: Data, type: UTType?) -> (Data, String)? {
        if let type, type.conforms(to: .png) { return (data, "png") }
        if let type, type.conforms(to: .jpeg) { return (data, "jpg") }
        if let type, type.conforms(to: .gif) { return (data, "gif") }
        guard let image = PlatformImage(data: data) else { return nil }
        #if os(macOS)
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        if type?.conforms(to: .heic) == true, let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9]) { return (jpg, "jpg") }
        return rep.representation(using: .png, properties: [:]).map { ($0, "png") }
        #else
        if type?.conforms(to: .heic) == true || type?.conforms(to: .heif) == true, let jpg = image.jpegData(compressionQuality: 0.9) { return (jpg, "jpg") }
        return image.pngData().map { ($0, "png") }
        #endif
    }
}
