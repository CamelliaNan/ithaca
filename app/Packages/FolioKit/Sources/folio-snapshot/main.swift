// 用法：swift run folio-snapshot <输入.md> <输出.png> [宽度=900] [light|dark] [standard|paper|sage|ink]
import AppKit
import FolioKit

let args = CommandLine.arguments
// 导出自测：folio-snapshot --docx <输入.md> <输出.docx> [简洁|书稿|稿件]（--epub 同理）
if args.count >= 4, args[1] == "--docx" || args[1] == "--epub" {
    let md = try String(contentsOfFile: args[2], encoding: .utf8)
    let style = ExportStyle.builtIn.first { $0.name == (args.count > 4 ? args[4] : "") } ?? .standard
    let title = URL(fileURLWithPath: args[2]).deletingPathExtension().lastPathComponent
    let data = args[1] == "--docx"
        ? DocxWriter(style: style, title: title).data(markdown: md)
        : EpubWriter(style: style, title: title).data(markdown: md)
    try data.write(to: URL(fileURLWithPath: args[3]))
    exit(0)
}
// 导入自测：folio-snapshot --import <文件>，把转出来的 Markdown 打出来（图片、关键词、日期列在后面）
if args.count >= 3, args[1] == "--import" {
    let url = URL(fileURLWithPath: args[2])
    final class Box: @unchecked Sendable { var result: Result<ImportedSheet, Error>? }
    let box = Box()
    Task { @MainActor in
        do { box.result = .success(try await Importer.read(url)) } catch { box.result = .failure(error) }
    }
    // 网页、RTF 要在主线程转：转的时候让主线程跑着
    while box.result == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    let sheet = try box.result!.get()
    print(sheet.text)
    print("---")
    print("images: \(sheet.images.map { "\($0.token) \($0.ext) \($0.data.count) bytes" })")
    print("keywords: \(sheet.keywords)  created: \(sheet.created.map { "\($0)" } ?? "-")  modified: \(sheet.modified.map { "\($0)" } ?? "-")")
    exit(0)
}
guard args.count >= 3 else {
    print("用法：folio-snapshot <输入.md> <输出.png> [宽度] [light|dark]")
    exit(1)
}
let text = try String(contentsOfFile: args[1], encoding: .utf8)
let width = args.count > 3 ? CGFloat(Double(args[3]) ?? 900) : 900
let dark = args.count > 4 && args[4] == "dark"
let palette = args.count > 5 ? EditorPalette(rawValue: args[5]) ?? .standard : .standard

/// 表格行换成画格子的片段（和编辑器一样）。
final class Fragments: NSObject, NSTextLayoutManagerDelegate {
    func textLayoutManager(_ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: NSTextLocation,
                           in textElement: NSTextElement) -> NSTextLayoutFragment {
        TableRowFragment.make(for: textElement) ?? NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
    }
}
let fragments = Fragments()

MainActor.assumeIsolated {
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
    let view = NSTextView(usingTextLayoutManager: true)
    view.appearance = appearance
    view.frame = NSRect(x: 0, y: 0, width: width, height: 100)
    var settings = EditorSettings()
    settings.palette = palette
    let styler = MarkdownStyler(theme: EditorTheme(settings: settings))
    let column = 680 + styler.theme.gutter
    view.textContainerInset = NSSize(width: max(24, (width - column) / 2), height: 48)
    let textWidth = width - view.textContainerInset.width * 2
    styler.tableWidth = { min(column, textWidth) - styler.theme.gutter - 8 }
    view.backgroundColor = palette.background
    view.textLayoutManager?.delegate = fragments
    view.isVerticallyResizable = true
    view.textContainer?.widthTracksTextView = true
    view.textStorage?.setAttributedString(NSAttributedString(string: text))
    styler.styleAll(view.textStorage!)
    if let tlm = view.textLayoutManager { tlm.ensureLayout(for: tlm.documentRange) }
    view.sizeToFit()
    let height = min(view.frame.height, 4000)
    view.frame.size.height = height
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(2) }
    appearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: rep) }
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
    print("已渲染 \(Int(width))×\(Int(height)) → \(args[2])")
}
