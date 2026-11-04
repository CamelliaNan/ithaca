// Folio 的 App 图标：墨蓝底上一页带折角的米色稿纸，衬线大写 F，几行字和一个琥珀色光标。
// 用法：swift tools/app-icon/render.swift <输出.png> [default|light|black]   （1024×1024，满版不留边，系统自己裁圆角）
// light、black 是手机上能换的备选图标（10-09）：米白底 / 黑底，稿纸、F 和琥珀色光标不变
import AppKit
import CoreGraphics

let size: CGFloat = 1024
let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png")
let variant = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "default"

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

// 底：上浅下深的墨蓝（浅色版米白、黑色版近黑），左上一点光
let (top, bottom): (UInt32, UInt32) = switch variant {
case "light": (0xF1EBDF, 0xD9CEB8)
case "black": (0x2A2B2F, 0x0A0A0C)
default: (0x2E3D61, 0x141B2E)
}
let bg = CGGradient(colorsSpace: space, colors: [color(top), color(bottom)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: size), end: CGPoint(x: 0, y: 0), options: [])
let glow = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF, variant == "light" ? 0.35 : 0.10), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 260, y: 860), startRadius: 0, endCenter: CGPoint(x: 260, y: 860), endRadius: 620, options: [])

// 稿纸：右上角折起来
let page = CGRect(x: 232, y: 150, width: 560, height: 724)
let fold: CGFloat = 132
let r: CGFloat = 34
let body = CGMutablePath()
body.move(to: CGPoint(x: page.minX + r, y: page.minY))
body.addLine(to: CGPoint(x: page.maxX - r, y: page.minY))
body.addArc(tangent1End: CGPoint(x: page.maxX, y: page.minY), tangent2End: CGPoint(x: page.maxX, y: page.minY + r), radius: r)
body.addLine(to: CGPoint(x: page.maxX, y: page.maxY - fold))
body.addLine(to: CGPoint(x: page.maxX - fold, y: page.maxY))
body.addLine(to: CGPoint(x: page.minX + r, y: page.maxY))
body.addArc(tangent1End: CGPoint(x: page.minX, y: page.maxY), tangent2End: CGPoint(x: page.minX, y: page.maxY - r), radius: r)
body.addLine(to: CGPoint(x: page.minX, y: page.minY + r))
body.addArc(tangent1End: CGPoint(x: page.minX, y: page.minY), tangent2End: CGPoint(x: page.minX + r, y: page.minY), radius: r)
body.closeSubpath()

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -22), blur: 48, color: color(0x000000, variant == "light" ? 0.22 : 0.45))
ctx.addPath(body)
ctx.setFillColor(color(0xF7F1E3))
ctx.fillPath()
ctx.restoreGState()

// 纸面一点点上亮下暗
ctx.saveGState()
ctx.addPath(body)
ctx.clip()
// 浅色版底已经是米色，纸再白一点才分得开
let paper = CGGradient(colorsSpace: space, colors: variant == "light" ? [color(0xFFFEFA), color(0xF8F3E8)] as CFArray : [color(0xFBF7EC), color(0xF1E9D6)] as CFArray,
                       locations: [0, 1])!
ctx.drawLinearGradient(paper, start: CGPoint(x: 0, y: page.maxY), end: CGPoint(x: 0, y: page.minY), options: [])
ctx.restoreGState()

// 折角
let flap = CGMutablePath()
flap.move(to: CGPoint(x: page.maxX - fold, y: page.maxY))
flap.addLine(to: CGPoint(x: page.maxX - fold + 10, y: page.maxY - fold + 10))
flap.addQuadCurve(to: CGPoint(x: page.maxX - fold + 22, y: page.maxY - fold), control: CGPoint(x: page.maxX - fold + 10, y: page.maxY - fold))
flap.addLine(to: CGPoint(x: page.maxX, y: page.maxY - fold))
flap.closeSubpath()
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: -6, height: -8), blur: 18, color: color(0x000000, 0.22))
ctx.addPath(flap)
ctx.setFillColor(color(0xE2D6BC))
ctx.fillPath()
ctx.restoreGState()

// 衬线大写 F
let serif = NSFont.systemFont(ofSize: 330, weight: .bold).fontDescriptor.withDesign(.serif)
    .flatMap { NSFont(descriptor: $0, size: 330) } ?? NSFont(name: "Georgia-Bold", size: 330)!
let ink = NSColor(cgColor: color(variant == "black" ? 0x1C1C1E : 0x1E2944))!
let f = NSAttributedString(string: "F", attributes: [.font: serif, .foregroundColor: ink])
let line = CTLineCreateWithAttributedString(f)
ctx.textPosition = CGPoint(x: page.minX + 74, y: page.maxY - 330)
CTLineDraw(line, ctx)

// 几行字
let bars: [(CGFloat, CGFloat)] = [(page.maxY - 452, 412), (page.maxY - 512, 366), (page.maxY - 572, 404)]
ctx.setFillColor(color(0xCDC3AB))
for (y, w) in bars {
    ctx.addPath(CGPath(roundedRect: CGRect(x: page.minX + 78, y: y, width: w, height: 26), cornerWidth: 13, cornerHeight: 13, transform: nil))
    ctx.fillPath()
}
// 最后一行写到一半，琥珀色光标
let lastY = page.maxY - 632
ctx.addPath(CGPath(roundedRect: CGRect(x: page.minX + 78, y: lastY, width: 196, height: 26), cornerWidth: 13, cornerHeight: 13, transform: nil))
ctx.fillPath()
ctx.setFillColor(color(0xE0892F))
ctx.addPath(CGPath(roundedRect: CGRect(x: page.minX + 78 + 196 + 18, y: lastY - 16, width: 14, height: 58), cornerWidth: 7, cornerHeight: 7, transform: nil))
ctx.fillPath()

let image = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
try rep.representation(using: .png, properties: [:])!.write(to: out)
print("wrote \(out.path)")
