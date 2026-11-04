import FolioKit
import SwiftMath

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 公式排版（SwiftMath）：LaTeX → 图，按「显示式 / 行内、字号、LaTeX」缓存。排出来是黑字，画的时候再染成正文的颜色（深色模式跟着变）。
/// 和 ImageCache 一样用锁：排版器、版式片段画图时都会来取。
final class MathCache: @unchecked Sendable {
    static let shared = MathCache()

    private struct Entry {
        var image: PlatformImage
        var info: FolioMathInfo
    }

    private var entries: [String: Entry] = [:]
    /// 排不出来的（LaTeX 写错了）也记下，免得每次重排都再试。
    private var failed: Set<String> = []
    private let lock = NSLock()

    /// 排一个公式，返回大小（基线以上 / 以下）；写错了返回 nil（编辑器照原文显示）。
    func info(latex: String, display: Bool, fontSize: CGFloat) -> FolioMathInfo? {
        let key = "\(display ? "D" : "T")|\(Int(fontSize * 10))|\(latex)"
        lock.lock()
        if let e = entries[key] { lock.unlock(); return e.info }
        if failed.contains(key) { lock.unlock(); return nil }
        lock.unlock()
        guard let (image, descent) = Self.render(latex, display: display, fontSize: fontSize, color: .black) else {
            lock.lock(); failed.insert(key); lock.unlock()
            return nil
        }
        let size = image.size
        let info = FolioMathInfo(key: key, width: size.width, ascent: size.height - descent, descent: descent)
        lock.lock(); entries[key] = Entry(image: image, info: info); lock.unlock()
        return info
    }

    func image(for key: String) -> PlatformImage? {
        lock.lock()
        defer { lock.unlock() }
        return entries[key]?.image
    }

    /// SwiftMath 排成图：图的底边往上 descent 是基线。
    static func render(_ latex: String, display: Bool, fontSize: CGFloat, color: MTColor) -> (PlatformImage, CGFloat)? {
        let trimmed = latex.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        var math = MathImage(latex: trimmed, fontSize: fontSize, textColor: color, labelMode: display ? .display : .text, textAlignment: .left)
        let (error, image, layout) = math.asImage()
        guard error == nil, let image, let layout, image.size.width > 0, image.size.height > 0 else { return nil }
        return (image, layout.descent)
    }

    // MARK: 导出

    /// 导出 HTML / PDF 时公式换成的图片：按 3 倍排、按原大小显示，基线和正文对齐。
    static func exportHTML(latex: String, display: Bool) -> String? {
        let base: CGFloat = 16, scale: CGFloat = 3
        guard let (image, descent) = render(latex, display: display, fontSize: base * scale, color: .black), let png = pngData(image) else { return nil }
        let w = image.size.width / scale, h = image.size.height / scale, d = descent / scale
        let alt = latex.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
        return #"<img class="math" alt="\#(alt)" src="data:image/png;base64,\#(png.base64EncodedString())" style="width:\#(fmt(w))px;height:\#(fmt(h))px;vertical-align:-\#(fmt(d))px">"#
    }

    /// 导出 Word / 电子书时公式换成的图：按 3 倍排成 PNG，大小按点给（和正文一样大）。
    static func exportImage(latex: String, display: Bool, fontSize: CGFloat = 12) -> ExportImage? {
        let scale: CGFloat = 3
        guard let (image, descent) = render(latex, display: display, fontSize: fontSize * scale, color: .black), let png = pngData(image) else { return nil }
        return ExportImage(data: png, ext: "png", width: image.size.width / scale, height: image.size.height / scale, descent: descent / scale)
    }

    private static func fmt(_ v: CGFloat) -> String { String(format: "%.1f", v) }

    private static func pngData(_ image: PlatformImage) -> Data? {
        #if os(macOS)
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
        #else
        return image.pngData()
        #endif
    }
}

/// 把排好的公式（黑字）染成正文颜色画出来。context 是 TextKit 给的（上下翻转过的）。
func drawMath(_ key: String, in rect: CGRect, context: CGContext, color: PlatformColor) {
    guard let image = MathCache.shared.image(for: key) else { return }
    context.saveGState()
    context.beginTransparencyLayer(in: rect, auxiliaryInfo: nil)
    #if os(macOS)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    NSGraphicsContext.restoreGraphicsState()
    #else
    UIGraphicsPushContext(context)
    image.draw(in: rect)
    UIGraphicsPopContext()
    #endif
    context.setBlendMode(.sourceIn)
    context.setFillColor(color.cgColor)
    context.fill(rect)
    context.endTransparencyLayer()
    context.restoreGState()
}
