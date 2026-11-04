#if os(macOS)
import AppKit
import FolioKit
import SwiftUI

/// 改网页源码（左右并排）：左边源码，右边网页跟着变。
/// 源码里标签淡、字亮；样式、脚本、内嵌的图形和图片折成一格（点一下展开）；改了自动存回原文件（只换改了的字，别的一个字不动）；
/// 点右边网页上的一句，左边跳过去。右边按汇报时的宽度排版再缩小（不挤成手机版）。只有 Mac 有。
struct HTMLSourceSplit: View {
    let url: URL
    @Environment(LibraryModel.self) private var library
    @Environment(SettingsStore.self) private var settings
    @State private var model: HTMLSourceModel
    @State private var fraction: CGFloat = 0.5

    /// 右边网页按这个宽度排（常见的汇报网页按 1100～1200 的宽度做）
    static let layoutWidth: CGFloat = 1200

    init(url: URL) {
        self.url = url
        _model = State(initialValue: HTMLSourceModel(url: url))
    }

    var body: some View {
        PaneSplit(showsSecond: true, vertical: false, fraction: $fraction) {
            source
        } second: {
            HTMLFileView(url: url, readAccess: readAccess, reloads: model.previewVersion + library.pageReloadRequest,
                         layoutWidth: Self.layoutWidth, onPick: { model.jump(to: $0) })
        }
        .onAppear { model.attach(core: library.core) }
        .onDisappear { model.detach() }
        .onChange(of: library.externalChange?.at) { model.reloadIfChanged(library.externalChange?.urls ?? []) }
    }

    @ViewBuilder private var source: some View {
        switch model.phase {
        case .loading:
            ProgressView("读源码…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView("改不了这个网页的源码", systemImage: "exclamationmark.triangle", description: Text(message))
        case .ready:
            HTMLSourceTextEditor(model: model, fontSize: (13 * settings.editor.clampedZoom).rounded())
        }
    }

    /// 网页旁边的图片、样式能不能读：文稿库、外部文件夹里的能读整个库
    private var readAccess: URL { library.pageReadAccess(for: url) }
}

// MARK: - 源码那边的状态

@MainActor
@Observable
final class HTMLSourceModel {
    enum Phase: Equatable { case loading, ready, failed(String) }

    let url: URL
    var phase: Phase = .loading
    /// 存了一次就加一：右边网页重读
    var previewVersion = 0

    @ObservationIgnored private(set) weak var textView: SourceTextView?
    /// 磁盘上的那份（我们知道的最新的）
    @ObservationIgnored private(set) var saved = ""
    @ObservationIgnored private var loadedFolds: [HTMLSource.Fold] = []
    @ObservationIgnored private var fontSize: CGFloat = 13
    @ObservationIgnored private var started = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var highlightTask: Task<Void, Never>?
    @ObservationIgnored private weak var core: LibraryCore?
    /// 挂进「开着的编辑器」：重命名 / 搬家前、退出时存盘；别处改了这个文件时收到通知
    private let state = EditorState()

    init(url: URL) { self.url = url }

    // MARK: 读

    func attach(core: LibraryCore) {
        self.core = core
        state.urls = [url]
        state.flush = { [weak self] in self?.saveNow(force: true) }
        state.close = { [weak self] in self?.saveNow(force: true) }
        core.register(editor: state)
        guard !started else { return }
        started = true
        let url = url
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<(String, [HTMLSource.Fold]), any Error> in
                Result {
                    let text = try CoordinatedText.read(url)
                    return (text, HTMLSource.folds(in: text))
                }
            }.value
            switch result {
            case .success(let (text, folds)):
                saved = text
                loadedFolds = folds
                phase = .ready
                DebugLog.write("html source: \(url.lastPathComponent) \(text.utf16.count) → \(folds.count) folds")
            case .failure(let error):
                let encoding = (error as? CocoaError)?.code == .fileReadInapplicableStringEncoding
                phase = .failed(encoding ? "这个网页不是 UTF-8 编码，Ithaca 只认 UTF-8。" : "读不出来：\(error.localizedDescription)")
            }
        }
    }

    func detach() {
        saveNow(force: true)
        core?.unregister(editor: state)
    }

    /// 文字视图建好了：放进折好的源码
    func install(_ tv: SourceTextView, fontSize: CGFloat) {
        textView = tv
        self.fontSize = fontSize
        tv.typingAttributes = baseAttributes
        tv.textStorage?.setAttributedString(makeDisplay(saved, loadedFolds))
        loadedFolds = []
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        highlightNow()
        DispatchQueue.main.async { tv.window?.makeFirstResponder(tv); tv.undoManager?.removeAllActions() }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "FolioSourceSelfTest") { DispatchQueue.main.async { self.selfTest() } }
        #endif
    }

    #if DEBUG
    /// 自测（调试版，`-FolioSourceSelfTest 1`）：折起来拼回去和磁盘上一字不差；展开第一格源码不变、撤销后又是一格
    private func selfTest() {
        guard let tv = textView else { return }
        let folds = foldMap().count
        let roundTrip = currentSource() == saved
        guard let first = foldMap().first else {
            DebugLog.write("selftest html source: roundTrip=\(roundTrip) folds=0")
            return
        }
        expand(at: first.display)
        let expanded = currentSource() == saved && foldMap().count == folds - 1
        DispatchQueue.main.async {
            tv.undoManager?.undo()
            let undone = self.foldMap().count == folds && self.currentSource() == self.saved
            DebugLog.write("selftest html source: roundTrip=\(roundTrip) folds=\(folds) expand=\(expanded) undo=\(undone)")
        }
    }
    #endif

    func setFontSize(_ size: CGFloat) {
        guard size != fontSize, textView != nil else { return }
        fontSize = size
        textView?.typingAttributes = baseAttributes
        replaceAll(with: currentSource())
    }

    var baseAttributes: [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.lineHeightMultiple = 1.25
        return [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: NSColor.textColor, .paragraphStyle: p]
    }

    /// 源码 → 文字视图里的样子：折起来的每段换成一格
    private func makeDisplay(_ source: String, _ folds: [HTMLSource.Fold]) -> NSAttributedString {
        let ns = source as NSString
        let base = baseAttributes
        let out = NSMutableAttributedString()
        var last = 0
        for f in folds {
            out.append(NSAttributedString(string: ns.substring(with: NSRange(location: last, length: f.range.location - last)), attributes: base))
            var attrs = base
            attrs[.attachment] = FoldAttachment(original: ns.substring(with: f.range), fold: f, fontSize: fontSize)
            out.append(NSAttributedString(string: "\u{FFFC}", attributes: attrs))
            last = NSMaxRange(f.range)
        }
        out.append(NSAttributedString(string: ns.substring(from: last), attributes: base))
        return out
    }

    /// 整个换掉（字号变了、别处改了、全部折起来）：光标留在源码里原来那个位置；撤销记录清掉（对不上了）
    private func replaceAll(with source: String) {
        guard let tv = textView, let storage = tv.textStorage else { return }
        let at = sourceOffset(forDisplay: tv.selectedRange().location)
        storage.setAttributedString(makeDisplay(source, HTMLSource.folds(in: source)))
        tv.undoManager?.removeAllActions()
        tv.setSelectedRange(NSRange(location: min(displayOffset(forSource: at), storage.length), length: 0))
        highlightNow()
    }

    // MARK: 折起来的格子

    /// 文字视图里的那一段对应的源码（格子换回原文）
    func source(in range: NSRange? = nil) -> String {
        guard let storage = textView?.textStorage else { return saved }
        let r = range ?? NSRange(location: 0, length: storage.length)
        let ns = storage.string as NSString
        var out = ""
        var last = r.location
        storage.enumerateAttribute(.attachment, in: r) { value, run, _ in
            guard let fold = value as? FoldAttachment else { return }
            out += ns.substring(with: NSRange(location: last, length: run.location - last))
            out += ns.substring(with: run).replacingOccurrences(of: "\u{FFFC}", with: fold.original)
            last = NSMaxRange(run)
        }
        out += ns.substring(with: NSRange(location: last, length: NSMaxRange(r) - last))
        return out
    }

    func currentSource() -> String { source() }

    /// 每一格在文字视图里的位置和它代表的源码长度
    private func foldMap() -> [(display: Int, length: Int)] {
        guard let storage = textView?.textStorage else { return [] }
        var out: [(display: Int, length: Int)] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, run, _ in
            guard let fold = value as? FoldAttachment else { return }
            out.append((run.location, fold.original.utf16.count))
        }
        return out
    }

    private func displayOffset(forSource s: Int) -> Int { HTMLSource.displayOffset(forSource: s, folds: foldMap()) }

    private func sourceOffset(forDisplay d: Int) -> Int {
        d + foldMap().filter { $0.display < d }.reduce(0) { $0 + $1.length - 1 }
    }

    /// 点了一格：展开成原文（能撤销）
    func expand(at index: Int) {
        guard let tv = textView, let storage = tv.textStorage, index < storage.length,
              let fold = storage.attribute(.attachment, at: index, effectiveRange: nil) as? FoldAttachment else { return }
        let r = NSRange(location: index, length: 1)
        guard tv.shouldChangeText(in: r, replacementString: fold.original) else { return }
        storage.replaceCharacters(in: r, with: NSAttributedString(string: fold.original, attributes: baseAttributes))
        tv.didChangeText()
        tv.undoManager?.setActionName("展开")
        tv.setSelectedRange(NSRange(location: index, length: 0))
    }

    /// 右键「全部折起来」
    func refold() { replaceAll(with: currentSource()) }

    // MARK: 改了、存

    func edited() {
        scheduleHighlight()
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// 存回原文件（和磁盘上一样就不写）。正在用输入法拼字就等拼完，除非是要关掉了
    func saveNow(force: Bool = false) {
        saveTask?.cancel()
        saveTask = nil
        guard let tv = textView else { return }
        if !force, tv.hasMarkedText() { edited(); return }
        let text = currentSource()
        guard text != saved else { return }
        do {
            try CoordinatedText.write(text, to: url)
            saved = text
            core?.pageSaved(url)
            previewVersion += 1
            DebugLog.write("html source saved: \(url.lastPathComponent) \(text.utf16.count)")
        } catch {
            core?.report("网页存不进去：\(error.localizedDescription)")
        }
    }

    /// 别处改了这个文件（外部工具、另一个程序）：这边没有没存的改动就换成磁盘上的；有的话以这边为准，存的时候盖过去
    func reloadIfChanged(_ urls: [URL]) {
        let path = url.standardizedFileURL.path
        guard textView != nil, urls.contains(where: { $0.standardizedFileURL.path == path }),
              let disk = try? CoordinatedText.read(url), disk != saved, currentSource() == saved else { return }
        saved = disk
        replaceAll(with: disk)
        previewVersion += 1
        DebugLog.write("html source reloaded: \(url.lastPathComponent)")
    }

    // MARK: 标签变淡

    private func scheduleHighlight() {
        highlightTask?.cancel()
        highlightTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.highlightNow()
        }
    }

    /// 标签、注释、展开了的样式 / 脚本画淡（临时属性：不进文字、不进撤销）
    func highlightNow() {
        guard let tv = textView, let lm = tv.layoutManager, let storage = tv.textStorage else { return }
        let full = NSRange(location: 0, length: storage.length)
        lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: full)
        for span in HTMLSource.spans(in: storage.string) {
            let color: NSColor = span.kind == .comment ? .tertiaryLabelColor : .secondaryLabelColor
            lm.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: span.range)
        }
    }

    // MARK: 点网页上的一句

    func jump(to pick: HTMLSource.Pick) {
        let text = currentSource()
        Task {
            let hit = await Task.detached(priority: .userInitiated) { HTMLSource.locate(pick, in: text) }.value
            guard let tv = textView, let storage = tv.textStorage else { return }
            guard let hit else {
                DebugLog.write("html pick: not found \(pick.text.prefix(20))")
                return
            }
            let map = foldMap()
            let at = min(HTMLSource.displayOffset(forSource: hit.offset, folds: map), storage.length)
            let start = HTMLSource.displayOffset(forSource: hit.segment.location, folds: map)
            let end = HTMLSource.displayOffset(forSource: NSMaxRange(hit.segment), folds: map)
            let segment = NSRange(location: min(start, storage.length), length: max(0, min(end, storage.length) - start))
            tv.window?.makeFirstResponder(tv)
            tv.setSelectedRange(NSRange(location: at, length: 0))
            center(segment, in: tv)
            tv.showFindIndicator(for: segment)
            DebugLog.write("html pick: \(pick.text.prefix(20)) → \(hit.offset)")
        }
    }

    /// 那一段不在眼前就滚到正中
    private func center(_ range: NSRange, in tv: NSTextView) {
        guard let lm = tv.layoutManager, let tc = tv.textContainer else { return }
        let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var rect = lm.boundingRect(forGlyphRange: glyphs, in: tc)
        rect.origin.y += tv.textContainerOrigin.y
        let visible = tv.visibleRect
        guard !visible.insetBy(dx: 0, dy: 20).contains(rect) else { return }
        tv.scroll(NSPoint(x: 0, y: max(0, rect.midY - visible.height / 2)))
    }
}

// MARK: - 文字视图

struct HTMLSourceTextEditor: NSViewRepresentable {
    let model: HTMLSourceModel
    let fontSize: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSScrollView {
        // 自己搭 TextKit 1（折起来的格子用 NSTextAttachmentCell 画）
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = true
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        let tv = SourceTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 400), textContainer: container)
        tv.model = model
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainerInset = NSSize(width: 14, height: 12)
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isAutomaticDataDetectionEnabled = false
        tv.isAutomaticTextCompletionEnabled = false
        tv.smartInsertDeleteEnabled = false
        tv.drawsBackground = true
        tv.backgroundColor = .textBackgroundColor
        tv.delegate = context.coordinator
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = tv
        model.install(tv, fontSize: fontSize)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        model.setFontSize(fontSize)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        let model: HTMLSourceModel
        init(model: HTMLSourceModel) { self.model = model }

        func textDidChange(_ notification: Notification) { model.edited() }

        func textView(_ textView: NSTextView, clickedOn cell: any NSTextAttachmentCellProtocol, in cellFrame: NSRect, at charIndex: Int) {
            model.expand(at: charIndex)
        }

        /// 打的字不沾格子的属性（不然光标在格子后面打的字也成了格子的一部分）
        func textView(_ textView: NSTextView, shouldChangeTypingAttributes oldTypingAttributes: [String: Any] = [:],
                      toAttributes newTypingAttributes: [NSAttributedString.Key: Any] = [:]) -> [NSAttributedString.Key: Any] {
            model.baseAttributes
        }
    }
}

/// 源码的文字视图：拷贝出去的是原文（格子换回去），粘进来只要纯文字；右键多一个「全部折起来」
final class SourceTextView: NSTextView {
    weak var model: HTMLSourceModel?

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let model else { return super.writeSelection(to: pboard, types: types) }
        let text = selectedRanges.map { model.source(in: $0.rangeValue) }.joined(separator: "\n")
        pboard.clearContents()
        return pboard.setString(text, forType: .string)
    }

    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let item = NSMenuItem(title: "全部折起来", action: #selector(refoldAll(_:)), keyEquivalent: "")
        item.target = self
        menu.insertItem(.separator(), at: 0)
        menu.insertItem(item, at: 0)
        return menu
    }

    @objc func refoldAll(_ sender: Any?) { model?.refold() }
}

// MARK: - 折起来的一格

/// 一格：记着它代表的原文（存盘、拷贝时换回去）
final class FoldAttachment: NSTextAttachment {
    let original: String

    @MainActor
    init(original: String, fold: HTMLSource.Fold, fontSize: CGFloat) {
        self.original = original
        super.init(data: nil, ofType: nil)
        var thumbnail: NSImage?
        if fold.kind == .data, fold.mime?.hasPrefix("image/") == true, let comma = original.firstIndex(of: ","),
           original[..<comma].lowercased().contains(";base64"),
           let data = Data(base64Encoded: String(original[original.index(after: comma)...]), options: .ignoreUnknownCharacters) {
            thumbnail = NSImage(data: data)
        }
        attachmentCell = FoldCell(label: fold.label, thumbnail: thumbnail, fontSize: fontSize)
    }

    required init?(coder: NSCoder) { fatalError("不从归档里读") }
}

/// 画那一格：浅灰圆角底、小箭头、图片的话一个小缩略图、「样式 · 109 行」
final class FoldCell: NSTextAttachmentCell {
    private let label: String
    private let thumbnail: NSImage?
    private let labelFont: NSFont
    private let thumbSize = NSSize(width: 24, height: 14)

    init(label: String, thumbnail: NSImage?, fontSize: CGFloat) {
        self.label = label
        self.thumbnail = thumbnail
        labelFont = NSFont.systemFont(ofSize: max(9, fontSize - 1.5))
        super.init(textCell: "")
    }

    required init(coder: NSCoder) { fatalError("不从归档里读") }

    private var labelAttributes: [NSAttributedString.Key: Any] { [.font: labelFont, .foregroundColor: NSColor.secondaryLabelColor] }

    override func cellSize() -> NSSize {
        let text = (label as NSString).size(withAttributes: labelAttributes)
        let width = 4 + 8 + 5 + 5 + (thumbnail == nil ? 0 : thumbSize.width + 5) + text.width + 8
        return NSSize(width: ceil(width), height: ceil(labelFont.ascender - labelFont.descender) + 6)
    }

    override func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: labelFont.descender - 3) }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        let box = cellFrame.insetBy(dx: 2, dy: 0)
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
        var x = box.minX + 8
        // 小箭头（点开）
        let chevron = NSBezierPath()
        chevron.move(to: NSPoint(x: x, y: box.midY - 3.5))
        chevron.line(to: NSPoint(x: x + 3.5, y: box.midY))
        chevron.line(to: NSPoint(x: x, y: box.midY + 3.5))
        chevron.lineWidth = 1.5
        chevron.lineCapStyle = .round
        chevron.lineJoinStyle = .round
        NSColor.secondaryLabelColor.setStroke()
        chevron.stroke()
        x += 3.5 + 6
        if let thumbnail, thumbnail.size.width > 0, thumbnail.size.height > 0 {
            let r = NSRect(x: x, y: box.midY - thumbSize.height / 2, width: thumbSize.width, height: thumbSize.height)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: r, xRadius: 2.5, yRadius: 2.5).addClip()
            let scale = max(r.width / thumbnail.size.width, r.height / thumbnail.size.height)
            let size = NSSize(width: thumbnail.size.width * scale, height: thumbnail.size.height * scale)
            thumbnail.draw(in: NSRect(x: r.midX - size.width / 2, y: r.midY - size.height / 2, width: size.width, height: size.height),
                           from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
            x += thumbSize.width + 5
        }
        let text = (label as NSString).size(withAttributes: labelAttributes)
        (label as NSString).draw(at: NSPoint(x: x, y: box.midY - text.height / 2), withAttributes: labelAttributes)
    }
}
#endif
