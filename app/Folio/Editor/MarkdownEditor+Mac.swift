#if os(macOS)
import AppKit
import FolioKit
import SwiftUI
import UniformTypeIdentifiers

struct MarkdownEditor: NSViewRepresentable {
    let text: String
    var settings = EditorSettings()
    var state: EditorState?
    var positionKey: String?
    /// 归档了的项目里的：只能看、选、拷，不能改
    var isEditable = true
    let onSave: (String) -> Void
    var onClose: (String, Bool) -> Void = { _, _ in }

    func makeCoordinator() -> EditorCoordinator {
        let c = EditorCoordinator(onSave: onSave)
        c.onClose = onClose
        c.state = state
        c.positionKey = positionKey
        c.isComposite = state?.isComposite ?? false
        return c
    }

    func makeNSView(context: Context) -> NSScrollView {
        let coordinator = context.coordinator
        let textView = FolioTextView(usingTextLayoutManager: true)
        coordinator.onSettingsChanged = { [weak textView] s in textView?.typewriter = s }
        _ = coordinator.apply(settings, to: NSTextStorage())
        textView.columnWidth = coordinator.columnWidth
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isContinuousSpellCheckingEnabled = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.drawsBackground = true
        textView.backgroundColor = settings.palette.background
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.textLayoutManager?.delegate = coordinator.imageFragments
        coordinator.imageMaxWidth = { [weak textView, weak coordinator] in
            guard let tv = textView, let c = coordinator else { return 600 }
            let column = tv.bounds.width > 0 ? min(tv.columnWidth, tv.bounds.width - 48) : tv.columnWidth
            return column - c.styler.theme.gutter - 8
        }
        textView.onInsertImage = { [weak state] data, ext, location in
            guard let sheet = state?.sheetAt?(location) else { return nil }
            return try? ImageAssets.save(data, ext: ext, besides: sheet)
        }

        if let storage = textView.textStorage {
            storage.setAttributedString(NSAttributedString(string: text))
            coordinator.styler.styleAll(storage)
            storage.delegate = coordinator
        }
        textView.typingAttributes = coordinator.typingAttributes
        textView.delegate = coordinator
        coordinator.isComposing = { [weak textView] in textView?.hasMarkedText() ?? false }
        coordinator.currentText = { [weak textView] in textView?.string ?? "" }
        coordinator.currentSelection = { [weak textView] in textView?.selectedRange() ?? NSRange(location: 0, length: 0) }
        state?.flush = { [weak coordinator] in coordinator?.flush() }
        state?.close = { [weak coordinator] in coordinator?.close() }
        state?.currentText = { [weak textView] in textView?.string ?? "" }
        state?.isComposing = { [weak textView] in textView?.hasMarkedText() ?? false }
        state?.focus = { [weak textView] in textView?.window?.makeFirstResponder(textView) }
        state?.applyReplacement = { [weak textView, weak coordinator] text in
            guard let tv = textView, let c = coordinator, let storage = tv.textStorage,
                  let sel = c.replace(in: storage, with: text, selection: tv.selectedRange()) else { return }
            if sel != tv.selectedRange() { tv.setSelectedRange(sel) }
            c.undoManager.removeAllActions()
        }
        // 要跳到某处（点了一串里的某篇、搜索结果）时，不回到上次的位置
        if state?.pendingJump == nil, let key = positionKey, let loc = CaretMemory.load(for: key), loc <= (text as NSString).length {
            DispatchQueue.main.async {
                textView.setSelectedRange(NSRange(location: loc, length: 0))
                textView.scrollRangeToVisible(NSRange(location: loc, length: 0))
            }
        }

        let scroll = FolioScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = textView
        // 按着 ⌥ 滚动：另一个编辑器跟着滚（Ulysses 的第二编辑器也是这样）
        scroll.onOptionScroll = { [weak state] event in state?.onOptionScroll?(event) }
        state?.followScroll = { [weak scroll] event in scroll?.follow(event) }
        // 第二编辑器里不活动的那个建好时不抢光标
        if state?.takesFocus ?? true {
            DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        }
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.onSave = onSave
        context.coordinator.onClose = onClose
        if let textView = nsView.documentView as? NSTextView, textView.isEditable != isEditable { textView.isEditable = isEditable }
        if let textView = nsView.documentView as? FolioTextView, let storage = textView.textStorage,
           context.coordinator.apply(settings, to: storage) {
            textView.columnWidth = context.coordinator.columnWidth
            textView.typingAttributes = context.coordinator.typingAttributes
            textView.setFrameSize(textView.frame.size)
        }
        if let text = state?.replacementText, let textView = nsView.documentView as? FolioTextView, let storage = textView.textStorage {
            DispatchQueue.main.async {
                if let sel = context.coordinator.replace(in: storage, with: text, selection: textView.selectedRange()) {
                    textView.setSelectedRange(sel)
                    context.coordinator.undoManager.removeAllActions()
                }
                state?.replacementText = nil
            }
        }
        if let edit = state?.pendingEdit, let textView = nsView.documentView as? FolioTextView {
            DispatchQueue.main.async {
                // 界面可能连着刷新几次、排了几次队：只做一次
                guard state?.pendingEdit == edit else { return }
                state?.pendingEdit = nil
                textView.apply(edit)
                textView.window?.makeFirstResponder(textView)
            }
        }
        if let batch = state?.pendingBatch, let textView = nsView.documentView as? FolioTextView {
            DispatchQueue.main.async {
                guard state?.pendingBatch == batch else { return }
                state?.pendingBatch = nil
                textView.apply(batch)
                textView.window?.makeFirstResponder(textView)
            }
        }
        if let tint = state?.aiTint, let textView = nsView.documentView as? FolioTextView, textView.aiTint != tint {
            textView.aiTint = tint
        }
        if let n = state?.undoRequest, n > 0, n != context.coordinator.undoDone, let textView = nsView.documentView as? FolioTextView {
            context.coordinator.undoDone = n
            DispatchQueue.main.async { textView.undoManager?.undo(); DebugLog.write("ai: undo → \(textView.string.count) chars") }
        }
        if let sel = state?.pendingSelect, let textView = nsView.documentView as? FolioTextView {
            DispatchQueue.main.async {
                if NSMaxRange(sel) <= (textView.string as NSString).length { textView.setSelectedRange(sel) }
                textView.scrollRangeToVisible(sel)
                state?.pendingSelect = nil
            }
        }
        if let jump = state?.pendingJump, let textView = nsView.documentView as? FolioTextView {
            let toTop = state?.jumpToTop ?? false
            DispatchQueue.main.async {
                textView.setSelectedRange(NSRange(location: jump.location, length: 0))
                if toTop { textView.scrollToTop(jump.location) } else { textView.scrollRangeToVisible(jump) }
                textView.window?.makeFirstResponder(textView)
                state?.pendingJump = nil
                state?.jumpToTop = false
            }
        }
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: EditorCoordinator) {
        coordinator.close()
    }
}

extension EditorCoordinator: NSTextViewDelegate {
    func undoManager(for view: NSTextView) -> UndoManager? { undoManager }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard let textView = notification.object as? NSTextView else { return }
        let r = textView.selectedRange()
        if let storage = textView.textStorage, selectionMoved(to: r, in: storage) {
            textView.typingAttributes = typingAttributes
        }
        state?.selectionChanged(r.length > 0 ? (textView.string as NSString).substring(with: r) : "")
        state?.caretMoved(to: r.location)
        if state?.selection != r { state?.selection = r }
        state?.selectionRect = r.length > 0 ? Self.selectionRect(r, in: textView) : nil
    }

    /// 选区第一行在滚动视图里的位置（左上角原点，给 SwiftUI 的叠层用）
    private static func selectionRect(_ r: NSRange, in textView: NSTextView) -> CGRect? {
        guard let window = textView.window, let scroll = textView.enclosingScrollView else { return nil }
        let screen = textView.firstRect(forCharacterRange: r, actualRange: nil)
        guard screen != .zero else { return nil }
        let inScroll = scroll.convert(window.convertFromScreen(screen), from: nil)
        let flippedY = scroll.isFlipped ? inScroll.minY : scroll.bounds.height - inScroll.maxY
        return CGRect(x: inScroll.minX, y: flippedY, width: inScroll.width, height: inScroll.height)
    }

    /// 几篇连着显示时：碰到分隔行的改动不让改（只改样子的不管）。
    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        replacementString == nil || allows(affectedCharRange)
    }

    func textView(_ textView: NSTextView, shouldChangeTextInRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
        replacementStrings == nil || affectedRanges.allSatisfy { allows($0.rangeValue) }
    }
}

/// 编辑器的滚动视图：按着 ⌥ 滚动时让另一个编辑器跟着滚。
final class FolioScrollView: NSScrollView {
    var onOptionScroll: ((NSEvent) -> Void)?
    private var following = false

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        if !following, event.modifierFlags.contains(.option) { onOptionScroll?(event) }
    }

    /// 另一个编辑器滚了这一下：跟着滚（不再传回去）。
    func follow(_ event: NSEvent) {
        following = true
        super.scrollWheel(with: event)
        following = false
    }
}

/// 正文栏居中、有最大宽度，窗口拉宽两边留白，和 Ulysses 一样。标记命令、Smart Lists 也在这里。
final class FolioTextView: NSTextView {
    var columnWidth: CGFloat = 724

    // MARK: 焦点

    /// 光标进来：这个编辑器成了活动的（第二编辑器）。
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { editorState?.onFocus?() }
        return ok
    }

    /// 光标离开（点了另一个编辑器、列表、弹框）：马上存，另一处开着同一篇的就能马上换成这份。
    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { (delegate as? EditorCoordinator)?.flush() }
        return ok
    }

    private var keyObserver: NSObjectProtocol?

    /// 窗口不在最前面了（去了另一个窗口）：也马上存。
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        keyObserver = nil
        guard let window else { return }
        keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { (self?.delegate as? EditorCoordinator)?.flush() }
        }
    }
    var typewriter = EditorSettings() {
        didSet {
            guard typewriter != oldValue else { return }
            if typewriter.palette != oldValue.palette { backgroundColor = typewriter.palette.background }
            needsDisplay = true  // 底纹开 / 关都要重画一次
            updateTypewriter(scroll: false)
            setFrameSize(frame.size)
        }
    }

    // MARK: 打字机

    private var lastFocus: NSRange?

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if !stillSelecting { updateTypewriter(scroll: true) }
    }

    override func didChangeText() {
        super.didChangeText()
        updateTypewriter(scroll: true)
    }

    func updateTypewriter(scroll: Bool) {
        if typewriter.lineMarker { needsDisplay = true }
        lastFocus = textLayoutManager?.folioApplyFocus(text: string, caret: selectedRange().location, mode: typewriter.highlight,
                                                       dim: typewriter.palette.text.withAlphaComponent(0.28), previous: lastFocus)
        applyTint()
        if scroll, let fraction = typewriter.fixedScrolling.fraction, !hasMarkedText() { keepCaret(at: fraction) }
    }

    /// 光标所在行在屏幕上的位置（本视图坐标）。
    func caretLineRect() -> NSRect? {
        guard let window else { return nil }
        let screen = firstRect(forCharacterRange: NSRange(location: selectedRange().location, length: 0), actualRange: nil)
        guard screen != .zero else { return nil }
        return convert(window.convertFromScreen(screen), from: nil)
    }

    private func keepCaret(at fraction: CGFloat) {
        guard let scroll = enclosingScrollView, let caret = caretLineRect() else { return }
        let clip = scroll.contentView
        var y = caret.midY - clip.bounds.height * fraction
        y = min(max(y, 0), max(0, frame.height - clip.bounds.height))
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scroll.reflectScrolledClipView(clip)
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard typewriter.lineMarker, selectedRange().length == 0, let caret = caretLineRect() else { return }
        typewriter.palette.text.withAlphaComponent(0.06).setFill()
        let lineHeight = font.map { $0.ascender - $0.descender + $0.leading } ?? caret.height
        NSRect(x: 0, y: caret.maxY - lineHeight - 6, width: bounds.width, height: lineHeight + 10).fill()
    }

    /// 排版后的正文高度（不含为固定滚动多留的空白）。
    private var contentHeight: CGFloat {
        (textLayoutManager?.usageBoundsForTextContainer.height ?? 0) + textContainerInset.height * 2
    }

    /// 跳到远处之前，先把文首到那里排好版：TextKit 2 对没排过的部分只估高度，长文直接滚会落到错的地方
    /// （手机上实测查找跳不到命中处）。查找栏、快速打开的跳转、恢复光标位置都走这里。
    override func scrollRangeToVisible(_ range: NSRange) {
        if let tlm = textLayoutManager, let tcm = tlm.textContentManager,
           let end = tcm.location(tcm.documentRange.location, offsetBy: min(NSMaxRange(range), (string as NSString).length)),
           let upTo = NSTextRange(location: tcm.documentRange.location, end: end) {
            tlm.ensureLayout(for: upTo)
        }
        super.scrollRangeToVisible(range)
    }

    /// 把这个位置所在的行放到可见区域顶上（留一点空）。
    func scrollToTop(_ location: Int) {
        scrollRangeToVisible(NSRange(location: location, length: 0))   // 先排好版
        guard let tlm = textLayoutManager, let tcm = tlm.textContentManager,
              let loc = tcm.location(tcm.documentRange.location, offsetBy: location),
              let fragment = tlm.textLayoutFragment(for: loc) else { return }
        let y = fragment.layoutFragmentFrame.minY + textContainerOrigin.y - 24
        scroll(NSPoint(x: 0, y: max(0, y)))
    }

    // MARK: AI 改文

    /// AI 改过的地方（淡底）。改字后绘制属性会丢，updateTypewriter 每次重画。
    /// ⚠️ 这个视图是系统 usingTextLayoutManager: 工厂方法建的，Swift 加的存储属性不跑默认值（内存全零）：只能用 Optional（nil 就是全零），不能写 `= []`
    var aiTint: [NSRange] {
        get { tintStorage ?? [] }
        set { let old = tintStorage ?? []; tintStorage = newValue; if newValue != old { applyTint() } }
    }
    private var tintStorage: [NSRange]?
    private var lastTint: [NSRange]?

    private func applyTint() {
        textLayoutManager?.folioApplyTint(aiTint, color: typewriter.palette.aiChanged, previous: lastTint ?? [], length: (string as NSString).length)
        lastTint = aiTint
    }

    /// AI 的一批改法：一个撤销组里逐条做（⌘Z 一下全回），做完淡底换成这批的，光标停在第一处。
    func apply(_ batch: AIEditBatch) {
        let coordinator = delegate as? EditorCoordinator
        coordinator?.isApplyingBatch = true
        undoManager?.beginUndoGrouping()
        for edit in batch.edits { apply(edit) }
        undoManager?.endUndoGrouping()
        coordinator?.isApplyingBatch = false
        editorState?.aiTint = batch.tint
        aiTint = batch.tint
        if let first = batch.tint.first {
            setSelectedRange(NSRange(location: first.location, length: 0))
            scrollRangeToVisible(first)
        }
    }

    /// 改字走 shouldChangeText / didChangeText，能撤销，也会触发重排和存盘。只挪光标的（表格里跳格）不算改字。
    func apply(_ edit: TextEdit) {
        if edit.range.length == 0, edit.replacement.isEmpty {
            setSelectedRange(edit.selection)
            scrollRangeToVisible(edit.selection)
            return
        }
        guard shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return }
        textStorage?.replaceCharacters(in: edit.range, with: edit.replacement)
        didChangeText()
        setSelectedRange(edit.selection)
        scrollRangeToVisible(edit.selection)
    }

    func perform(_ command: MarkupCommand) {
        if let edit = MarkupEditor.apply(command, text: string, selection: selectedRange()) { apply(edit) }
    }

    override func insertNewline(_ sender: Any?) {
        if !hasMarkedText(), let edit = TableEditor.smartReturn(text: string, selection: selectedRange())
            ?? MarkupEditor.smartReturn(text: string, selection: selectedRange()) {
            apply(edit)
        } else {
            super.insertNewline(sender)
        }
    }

    /// 表格里 ⇧↩：格子里换行（写成 <br>）。
    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 36 || event.keyCode == 76, mods == .shift, !hasMarkedText(),
           let edit = TableEditor.lineBreak(text: string, selection: selectedRange()) {
            apply(edit)
            return
        }
        super.keyDown(with: event)
    }

    override func insertTab(_ sender: Any?) {
        if let edit = TableEditor.apply(.nextCell, text: string, selection: selectedRange())
            ?? MarkupEditor.indent(text: string, selection: selectedRange(), outdent: false) {
            apply(edit)
        } else {
            super.insertTab(sender)
        }
    }

    override func insertBacktab(_ sender: Any?) {
        if let edit = TableEditor.apply(.previousCell, text: string, selection: selectedRange())
            ?? MarkupEditor.indent(text: string, selection: selectedRange(), outdent: true) {
            apply(edit)
        } else {
            super.insertBacktab(sender)
        }
    }

    // MARK: 表格

    @objc func folioInsertTable(_ sender: Any?) {
        apply(TableEditor.insertTable(text: string, selection: selectedRange()))
    }

    func performTable(_ command: TableEditor.Command) {
        if let edit = TableEditor.apply(command, text: string, selection: selectedRange()) { apply(edit) } else { NSSound.beep() }
    }

    @objc func folioTableRowAbove(_ sender: Any?) { performTable(.insertRowAbove) }
    @objc func folioTableRowBelow(_ sender: Any?) { performTable(.insertRowBelow) }
    @objc func folioTableColumnLeft(_ sender: Any?) { performTable(.insertColumnLeft) }
    @objc func folioTableColumnRight(_ sender: Any?) { performTable(.insertColumnRight) }
    @objc func folioTableDeleteRow(_ sender: Any?) { performTable(.deleteRow) }
    @objc func folioTableDeleteColumn(_ sender: Any?) { performTable(.deleteColumn) }
    @objc func folioTableMoveRowUp(_ sender: Any?) { performTable(.moveRowUp) }
    @objc func folioTableMoveRowDown(_ sender: Any?) { performTable(.moveRowDown) }
    @objc func folioTableMoveColumnLeft(_ sender: Any?) { performTable(.moveColumnLeft) }
    @objc func folioTableMoveColumnRight(_ sender: Any?) { performTable(.moveColumnRight) }
    @objc func folioTableAlignLeft(_ sender: Any?) { performTable(.align(.left)) }
    @objc func folioTableAlignCenter(_ sender: Any?) { performTable(.align(.center)) }
    @objc func folioTableAlignRight(_ sender: Any?) { performTable(.align(.right)) }
    @objc func folioTableSortAscending(_ sender: Any?) { performTable(.sort(ascending: true)) }
    @objc func folioTableSortDescending(_ sender: Any?) { performTable(.sort(ascending: false)) }

    /// 点在画成格子的表格上：光标进点到的那一格（内容末尾），表格随即变回文字。不是就 nil。
    private func tableCaret(at point: NSPoint) -> Int? {
        guard let tlm = textLayoutManager, let tcm = tlm.textContentManager else { return nil }
        let p = CGPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        guard let fragment = tlm.textLayoutFragment(for: p) as? TableRowFragment else { return nil }
        let frame = fragment.layoutFragmentFrame
        guard let offset = fragment.caretOffset(at: CGPoint(x: p.x - frame.minX, y: p.y - frame.minY)) else { return nil }
        return tcm.offset(from: tcm.documentRange.location, to: fragment.rangeInElement.location) + offset
    }

    // 菜单（格式）经响应链送到这里
    @objc func folioStrong(_ sender: Any?) { perform(.strong) }
    @objc func folioEmphasis(_ sender: Any?) { perform(.emphasis) }
    @objc func folioCode(_ sender: Any?) { perform(.code) }
    @objc func folioStrikethrough(_ sender: Any?) { perform(.strikethrough) }
    @objc func folioHighlight(_ sender: Any?) { perform(.highlight) }
    @objc func folioLink(_ sender: Any?) { requestLink() }
    @objc func folioHeading1(_ sender: Any?) { perform(.heading(1)) }
    @objc func folioHeading2(_ sender: Any?) { perform(.heading(2)) }
    @objc func folioHeading3(_ sender: Any?) { perform(.heading(3)) }
    @objc func folioBlockquote(_ sender: Any?) { perform(.blockquote) }
    @objc func folioUnorderedList(_ sender: Any?) { perform(.unorderedList) }
    @objc func folioOrderedList(_ sender: Any?) { perform(.orderedList) }
    @objc func folioCodeBlock(_ sender: Any?) { perform(.codeBlock) }
    @objc func folioRemoveMarkup(_ sender: Any?) { perform(.removeMarkup) }
    @objc func folioCurlyQuotes(_ sender: Any?) {
        if let edit = MarkupEditor.apply(.curlyQuotes, text: string, selection: selectedRange()) { apply(edit) } else { NSSound.beep() }
    }

    /// Esc（系统送来的是 cancelOperation，Mac 上实测，不是 complete）：光标前有开了没合上的标记就补上
    /// （Ulysses 的 Smart Tags），不然照系统的来。补全单词还是 ⌥Esc。
    override func cancelOperation(_ sender: Any?) {
        if !hasMarkedText(), let edit = MarkupEditor.apply(.closeMarkup, text: string, selection: selectedRange()) {
            apply(edit)
        } else {
            super.cancelOperation(sender)
        }
    }
    @objc func folioInsertFootnote(_ sender: Any?) { editorState?.requestFootnote(text: string, selection: selectedRange()) }
    @objc func folioInsertMath(_ sender: Any?) { apply(MathEditor.insert(text: string, selection: selectedRange())) }

    // MARK: 智能拷贝粘贴

    /// 拷贝哪段：选了字就是选的，没选就是整篇。
    private var copyTarget: String {
        let r = selectedRange()
        return r.length > 0 ? (string as NSString).substring(with: r) : string
    }

    private func smartCopy(_ format: CopyFormat) {
        let base = editorState?.sheetAt?(selectedRange().location)?.deletingLastPathComponent()
        SmartClipboard.copy(format, markdown: copyTarget, base: base)
    }

    private func smartPaste(_ format: PasteFormat) {
        guard var text = SmartClipboard.text(format), !text.isEmpty else { NSSound.beep(); return }
        let r = selectedRange()
        if format == .codeBlock { text = MarkupEditor.codeBlock(text, in: string, at: r.location) }
        apply(TextEdit(range: r, replacement: text, selection: NSRange(location: r.location + (text as NSString).length, length: 0)))
    }

    @objc func folioCopyAsMarkdown(_ sender: Any?) { smartCopy(.markdown) }
    @objc func folioCopyAsHTML(_ sender: Any?) { smartCopy(.html) }
    @objc func folioCopyAsPlainText(_ sender: Any?) { smartCopy(.plainText) }
    @objc func folioCopyAsRichText(_ sender: Any?) { smartCopy(.richText) }
    @objc func folioCopyAgain(_ sender: Any?) { smartCopy(SmartClipboard.lastCopy) }
    @objc func folioPasteFromRichText(_ sender: Any?) { smartPaste(.richText) }
    @objc func folioPasteFromMarkdown(_ sender: Any?) { smartPaste(.markdownOrHTML) }
    @objc func folioPastePlainText(_ sender: Any?) { smartPaste(.plainText) }
    @objc func folioPasteCodeBlock(_ sender: Any?) { smartPaste(.codeBlock) }
    @objc func folioPasteRaw(_ sender: Any?) { smartPaste(.raw) }
    @objc func folioPasteAgain(_ sender: Any?) { smartPaste(SmartClipboard.lastPaste) }

    /// ⇧⌘C：在光标处弹出「拷贝为」菜单（和 Ulysses 一样）。
    @objc func folioCopyMenu(_ sender: Any?) {
        popUp(title: "拷贝为", items: [
            ("Markdown", #selector(folioCopyAsMarkdown(_:))), ("网页（HTML）", #selector(folioCopyAsHTML(_:))),
            ("纯文本", #selector(folioCopyAsPlainText(_:))), ("富文本（贴进 Word / Pages）", #selector(folioCopyAsRichText(_:))),
        ])
    }

    /// ⇧⌘V：在光标处弹出「粘贴为」菜单。
    @objc func folioPasteMenu(_ sender: Any?) {
        popUp(title: "粘贴为", items: [
            (PasteFormat.richText.title, #selector(folioPasteFromRichText(_:))), (PasteFormat.markdownOrHTML.title, #selector(folioPasteFromMarkdown(_:))),
            (PasteFormat.plainText.title, #selector(folioPastePlainText(_:))), (PasteFormat.codeBlock.title, #selector(folioPasteCodeBlock(_:))),
            (PasteFormat.raw.title, #selector(folioPasteRaw(_:))),
        ])
    }

    private func popUp(title: String, items: [(String, Selector)]) {
        let menu = NSMenu(title: title)
        let header = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for (name, action) in items {
            let item = NSMenuItem(title: name, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        let at = caretLineRect().map { NSPoint(x: $0.minX, y: $0.maxY + 4) } ?? NSPoint(x: 40, y: 40)
        menu.popUp(positioning: nil, at: at, in: self)
    }

    // MARK: 链接

    private var editorState: EditorState? { (delegate as? EditorCoordinator)?.state }

    /// ⌘K：弹出链接面板（光标在已有的链接里就是改它）。
    func requestLink() {
        editorState?.requestLink(text: string, selection: selectedRange())
    }

    /// 这个点上的链接（不含图片）。点在链接文字或标记上都算。
    private func link(at point: NSPoint) -> SheetLinks.Occurrence? {
        let index = characterIndexForInsertion(at: point)
        guard let o = SheetLinks.occurrence(at: index, in: string), index > o.range.location, index < NSMaxRange(o.range) else { return nil }
        return o
    }

    /// ⌘ 点击链接：跟着走（Ulysses 也是 ⌘ 点击）；⌥⌘ 点击在另一个编辑器里打开。
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), let o = link(at: convert(event.locationInWindow, from: nil)) {
            if event.modifierFlags.contains(.option) {
                editorState?.followLinkElsewhere?(o.destination, o.range.location)
            } else {
                editorState?.followLink?(o.destination, o.range.location)
            }
            return
        }
        if event.clickCount == 1, event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
           let caret = tableCaret(at: convert(event.locationInWindow, from: nil)) {
            window?.makeFirstResponder(self)
            setSelectedRange(NSRange(location: caret, length: 0))
            return
        }
        // 点脚注（Ulysses 也是点开）：光标放到它后面，弹框改内容
        if event.clickCount == 1, event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
           let note = footnote(at: convert(event.locationInWindow, from: nil)) {
            window?.makeFirstResponder(self)
            setSelectedRange(NSRange(location: NSMaxRange(note.range), length: 0))
            editorState?.requestFootnote(text: string, selection: selectedRange())
            return
        }
        super.mouseDown(with: event)
    }

    /// 这个点上的脚注引用（[^1]）。
    private func footnote(at point: NSPoint) -> (label: String, range: NSRange)? {
        let index = characterIndexForInsertion(at: point)
        return Footnotes.reference(at: index, in: string) ?? Footnotes.reference(at: index + 1, in: string)
    }

    /// 右键点在链接上：最上面多两项「打开链接」「改链接…」；点在脚注上：「编辑脚注…」。
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        if let note = footnote(at: convert(event.locationInWindow, from: nil)) {
            let edit = NSMenuItem(title: "编辑脚注…", action: #selector(editFootnoteFromMenu(_:)), keyEquivalent: "")
            edit.representedObject = NSMaxRange(note.range)
            edit.target = self
            menu.insertItem(edit, at: 0)
            menu.insertItem(.separator(), at: 1)
            return menu
        }
        guard let o = link(at: convert(event.locationInWindow, from: nil)) else { return menu }
        let open = NSMenuItem(title: "打开链接", action: #selector(openLinkFromMenu(_:)), keyEquivalent: "")
        open.representedObject = o.range.location
        open.target = self
        let edit = NSMenuItem(title: "改链接…", action: #selector(editLinkFromMenu(_:)), keyEquivalent: "")
        edit.representedObject = o.range.location
        edit.target = self
        menu.insertItem(open, at: 0)
        menu.insertItem(edit, at: 1)
        menu.insertItem(.separator(), at: 2)
        return menu
    }

    @objc private func openLinkFromMenu(_ sender: NSMenuItem) {
        guard let loc = sender.representedObject as? Int, let o = SheetLinks.occurrence(at: loc + 1, in: string) else { return }
        editorState?.followLink?(o.destination, o.range.location)
    }

    @objc private func editFootnoteFromMenu(_ sender: NSMenuItem) {
        guard let loc = sender.representedObject as? Int else { return }
        setSelectedRange(NSRange(location: loc, length: 0))
        editorState?.requestFootnote(text: string, selection: selectedRange())
    }

    @objc private func editLinkFromMenu(_ sender: NSMenuItem) {
        guard let loc = sender.representedObject as? Int else { return }
        editorState?.requestLink(text: string, selection: NSRange(location: loc + 1, length: 0))
    }

    // MARK: 图片：粘贴、拖进来、菜单插入

    /// 存好图片、返回写进正文的相对路径（存在光标所在那篇旁边的 assets/）。
    var onInsertImage: ((Data, String, Int) -> String?)?

    @discardableResult
    func insertImage(_ data: Data, type: UTType?) -> Bool {
        guard let (d, ext) = ImageData.normalized(data, type: type),
              let path = onInsertImage?(d, ext, selectedRange().location) else { return false }
        apply(MarkupEditor.insertBlock(ImageAssets.markdown(for: path), text: string, selection: selectedRange()))
        return true
    }

    private static let imageFileOptions: [NSPasteboard.ReadingOptionKey: Any] = [
        .urlReadingFileURLsOnly: true,
        .urlReadingContentsConformToTypes: [UTType.image.identifier],
    ]

    /// 剪贴板 / 拖进来的东西里有图片（图片文件，或截图那种只有图片数据、没有文字的）。
    private static func hasImage(_ pb: NSPasteboard) -> Bool {
        pb.canReadObject(forClasses: [NSURL.self], options: imageFileOptions)
            || (pb.string(forType: .string) == nil && pb.availableType(from: [.png, .tiff]) != nil)
    }

    private func insertImages(from pb: NSPasteboard) -> Bool {
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: Self.imageFileOptions) as? [URL], !urls.isEmpty {
            var inserted = false
            for u in urls {
                if let d = try? Data(contentsOf: u), insertImage(d, type: UTType(filenameExtension: u.pathExtension)) { inserted = true }
            }
            return inserted
        }
        guard pb.string(forType: .string) == nil else { return false }
        if let d = pb.data(forType: .png) { return insertImage(d, type: .png) }
        if let d = pb.data(forType: .tiff) { return insertImage(d, type: .tiff) }
        return false
    }

    // 纯文本编辑器默认只认文字：剪贴板里只有图片时「粘贴」是灰的、⌘V 没反应，拖图片数据进来也不接。把图片也算进能读的类型
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        super.readablePasteboardTypes + [.png, .tiff]
    }

    override func paste(_ sender: Any?) {
        if insertImages(from: .general) { return }
        super.paste(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        if Self.hasImage(pb) {
            let point = convert(sender.draggingLocation, from: nil)
            setSelectedRange(NSRange(location: characterIndexForInsertion(at: point), length: 0))
            if insertImages(from: pb) { return true }
        }
        return super.performDragOperation(sender)
    }

    @objc func folioInsertImage(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.message = "选要插进来的图片（会复制一份到这篇文稿旁边的 assets 文件夹）"
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self else { return }
            for u in panel.urls {
                if let d = try? Data(contentsOf: u) { self.insertImage(d, type: UTType(filenameExtension: u.pathExtension)) }
            }
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        var size = newSize
        // 固定滚动时文末多留半屏，最后几行也能滚到中间（Ulysses 的 Overscroll）
        if typewriter.fixedScrolling != .off, let clip = enclosingScrollView?.contentView {
            size.height = max(size.height, contentHeight + clip.bounds.height * 0.5)
        }
        super.setFrameSize(size)
        let side = max(24, (newSize.width - columnWidth) / 2)
        if textContainerInset.width != side {
            textContainerInset = NSSize(width: side, height: 48)
        }
        // 窗口窄过正文栏时图片跟着缩
        if let c = delegate as? EditorCoordinator, let storage = textStorage {
            DispatchQueue.main.async { c.refreshImagesIfNeeded(in: storage) }
        }
    }
}
#endif
