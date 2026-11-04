#if os(iOS)
import FolioKit
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct MarkdownEditor: UIViewRepresentable {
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

    func makeUIView(context: Context) -> FolioUITextView {
        let coordinator = context.coordinator
        let textView = FolioUITextView(usingTextLayoutManager: true)
        coordinator.onSettingsChanged = { [weak textView] s in textView?.typewriter = s }
        _ = coordinator.apply(settings, to: NSTextStorage())
        textView.columnWidth = coordinator.columnWidth
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.backgroundColor = settings.palette.background
        textView.textLayoutManager?.delegate = coordinator.imageFragments
        coordinator.imageMaxWidth = { [weak textView, weak coordinator] in
            guard let tv = textView, let c = coordinator else { return 600 }
            let inset = tv.textContainerInset
            // 刚建好时还没有宽度：先按屏幕宽估（手机上就是它），免得图片按宽栏留了空、排好后整篇往上缩
            let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.bounds.width }.first
            let width = tv.bounds.width > 0 ? tv.bounds.width : (screen ?? tv.columnWidth)
            let column = min(tv.columnWidth, width - inset.left - inset.right - 10)
            return column - c.styler.theme.gutter - 6
        }
        textView.onInsertImage = { [weak state] data, ext, location in
            guard let sheet = state?.sheetAt?(location) else { return nil }
            return try? ImageAssets.save(data, ext: ext, besides: sheet)
        }

        textView.textStorage.setAttributedString(NSAttributedString(string: text))
        coordinator.styler.styleAll(textView.textStorage)
        textView.textStorage.delegate = coordinator
        textView.typingAttributes = coordinator.typingAttributes
        textView.delegate = coordinator
        textView.isFindInteractionEnabled = true
        textView.inputAccessoryView = MarkupBar(textView: textView)
        textView.installTableTap()
        coordinator.isComposing = { [weak textView] in textView?.markedTextRange != nil }
        coordinator.currentText = { [weak textView] in textView?.text ?? "" }
        coordinator.currentSelection = { [weak textView] in textView?.selectedRange ?? NSRange(location: 0, length: 0) }
        state?.flush = { [weak coordinator] in coordinator?.flush() }
        textView.onSplit = { [weak state] in state?.splitRequest += 1 }
        state?.currentText = { [weak textView] in textView?.text ?? "" }
        state?.isComposing = { [weak textView] in textView?.markedTextRange != nil }
        state?.focus = { [weak textView] in _ = textView?.becomeFirstResponder() }
        state?.endEditing = { [weak textView] in _ = textView?.resignFirstResponder() }
        state?.applyReplacement = { [weak textView, weak coordinator] text in
            guard let tv = textView, let c = coordinator,
                  let sel = c.replace(in: tv.textStorage, with: text, selection: tv.selectedRange) else { return }
            if sel != tv.selectedRange { tv.selectedRange = sel }
            tv.undoManager?.removeAllActions()
        }
        // 要跳到某处（点了一串里的某篇、搜索结果）时，不回到上次的位置
        if state?.pendingJump == nil, let key = positionKey, let loc = CaretMemory.load(for: key), loc <= (text as NSString).length {
            DispatchQueue.main.async {
                textView.selectedRange = NSRange(location: loc, length: 0)
                textView.scrollRangeToVisible(NSRange(location: loc, length: 0))
            }
        }
        return textView
    }

    func updateUIView(_ uiView: FolioUITextView, context: Context) {
        context.coordinator.onSave = onSave
        context.coordinator.onClose = onClose
        if uiView.isEditable != isEditable { uiView.isEditable = isEditable }
        if context.coordinator.apply(settings, to: uiView.textStorage) {
            uiView.columnWidth = context.coordinator.columnWidth
            uiView.typingAttributes = context.coordinator.typingAttributes
            uiView.setNeedsLayout()
        }
        if let text = state?.replacementText {
            DispatchQueue.main.async {
                if let sel = context.coordinator.replace(in: uiView.textStorage, with: text, selection: uiView.selectedRange) {
                    uiView.selectedRange = sel
                    uiView.undoManager?.removeAllActions()
                }
                state?.replacementText = nil
            }
        }
        if let edit = state?.pendingEdit {
            DispatchQueue.main.async {
                // 界面可能连着刷新几次、排了几次队：只做一次
                guard state?.pendingEdit == edit else { return }
                state?.pendingEdit = nil
                uiView.apply(edit)
            }
        }
        if let batch = state?.pendingBatch {
            DispatchQueue.main.async {
                guard state?.pendingBatch == batch else { return }
                state?.pendingBatch = nil
                uiView.apply(batch)
            }
        }
        if let tint = state?.aiTint, uiView.aiTint != tint {
            uiView.aiTint = tint
        }
        if let n = state?.undoRequest, n > 0, n != context.coordinator.undoDone {
            context.coordinator.undoDone = n
            DispatchQueue.main.async { uiView.undoManager?.undo(); DebugLog.write("ai: undo → \(uiView.text.count) chars") }
        }
        if let sel = state?.pendingSelect {
            DispatchQueue.main.async {
                if NSMaxRange(sel) <= (uiView.text as NSString).length { uiView.selectedRange = sel }
                uiView.scrollRangeToVisible(sel)
                state?.pendingSelect = nil
            }
        }
        if let jump = state?.pendingJump {
            let toTop = state?.jumpToTop ?? false
            DispatchQueue.main.async {
                uiView.selectedRange = NSRange(location: jump.location, length: 0)
                uiView.becomeFirstResponder()
                if toTop {
                    // 刚建好的视图还没排版、键盘弹出时又会把光标拉进视野：排好再滚，键盘稳了再滚一次
                    uiView.layoutIfNeeded()
                    uiView.scrollToTop(jump.location)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { uiView.scrollToTop(jump.location) }
                } else {
                    uiView.scrollRangeToVisible(jump)
                }
                state?.pendingJump = nil
                state?.jumpToTop = false
            }
        }
    }

    static func dismantleUIView(_ uiView: FolioUITextView, coordinator: EditorCoordinator) {
        coordinator.close()
    }
}

extension EditorCoordinator: UITextViewDelegate {
    func textViewDidChangeSelection(_ textView: UITextView) {
        let r = textView.selectedRange
        if selectionMoved(to: r, in: textView.textStorage) {
            textView.typingAttributes = typingAttributes
        }
        state?.selectionChanged(r.length > 0 ? (textView.text as NSString).substring(with: r) : "")
        state?.caretMoved(to: r.location)
        if state?.selection != r { state?.selection = r }
        (textView as? FolioUITextView)?.updateTypewriter(scroll: true)
    }

    func textViewDidChange(_ textView: UITextView) {
        (textView as? FolioUITextView)?.updateTypewriter(scroll: true)
    }

    /// 光标进来：这个编辑器成了活动的。
    func textViewDidBeginEditing(_ textView: UITextView) {
        state?.onFocus?()
        state?.isEditing = true
    }

    /// 光标离开（收键盘、去了别的窗口）：马上存，别处开着同一篇的就能马上换成这份。
    func textViewDidEndEditing(_ textView: UITextView) {
        flush()
        state?.isEditing = false
    }

    /// 点一下 / 选中字后出来的菜单：光标在链接里时最前面加「打开链接」「改链接…」，在脚注上加「编辑脚注…」；
    /// 后面加「拷贝为」「粘贴为」（智能拷贝粘贴）。
    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        var front: [UIMenuElement] = []
        if range.length == 0, Footnotes.reference(at: range.location, in: textView.text) != nil {
            front.append(UIAction(title: "编辑脚注…", image: UIImage(systemName: "text.append")) { [weak self] _ in
                self?.state?.requestFootnote(text: textView.text, selection: textView.selectedRange)
            })
        } else if let o = SheetLinks.occurrence(at: range.location, in: textView.text),
                  range.location > o.range.location, NSMaxRange(range) <= NSMaxRange(o.range) {
            front.append(UIAction(title: "打开链接", image: UIImage(systemName: "arrow.up.right")) { [weak self] _ in
                self?.state?.followLink?(o.destination, o.range.location)
            })
            front.append(UIAction(title: "改链接…", image: UIImage(systemName: "link")) { [weak self] _ in
                self?.state?.requestLink(text: textView.text, selection: NSRange(location: o.range.location + 1, length: 0))
            })
        }
        if range.length > 0 {
            front.append(UIAction(title: "AI…", image: UIImage(systemName: "sparkles")) { [weak self] _ in
                self?.state?.requestAI?()
            })
        }
        return UIMenu(children: front + suggestedActions + [copyAsMenu(textView, range), pasteAsMenu(textView)])
    }

    private func copyAsMenu(_ textView: UITextView, _ range: NSRange) -> UIMenu {
        let formats: [(String, CopyFormat)] = [("Markdown", .markdown), ("网页（HTML）", .html), ("纯文本", .plainText), ("富文本（贴进 Word / Pages）", .richText)]
        return UIMenu(title: "拷贝为", image: UIImage(systemName: "doc.on.doc"), children: formats.map { name, format in
            UIAction(title: name) { [weak self] _ in
                let text = textView.text as NSString
                let md = range.length > 0 ? text.substring(with: range) : textView.text ?? ""
                let base = self?.state?.sheetAt?(range.location)?.deletingLastPathComponent()
                SmartClipboard.copy(format, markdown: md, base: base)
            }
        })
    }

    private func pasteAsMenu(_ textView: UITextView) -> UIMenu {
        UIMenu(title: "粘贴为", image: UIImage(systemName: "doc.on.clipboard"), children: PasteFormat.allCases.map { format in
            UIAction(title: format.title) { _ in
                guard let tv = textView as? FolioUITextView, var text = SmartClipboard.text(format), !text.isEmpty else { return }
                let r = tv.selectedRange
                if format == .codeBlock { text = MarkupEditor.codeBlock(text, in: tv.text, at: r.location) }
                tv.apply(TextEdit(range: r, replacement: text, selection: NSRange(location: r.location + (text as NSString).length, length: 0)))
            }
        })
    }

    /// 回车：列表 / 引用里续一项（Smart Lists）。
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        // 几篇连着显示时：碰到分隔行的改动不让改
        guard allows(range) else { return false }
        guard text == "\n", let tv = textView as? FolioUITextView, !tv.isApplyingEdit, tv.markedTextRange == nil,
              let edit = TableEditor.smartReturn(text: tv.text, selection: range)
                ?? MarkupEditor.smartReturn(text: tv.text, selection: range) else { return true }
        tv.apply(edit)
        return false
    }
}

/// 正文栏居中、有最大宽度（iPad 横屏时两边留白）。手机上左边留得比 Mac 窄，标题井号仍然挂在槽里。
final class FolioUITextView: UITextView {
    var columnWidth: CGFloat = 724
    private var keyObserver: NSObjectProtocol?

    /// 只读（归档了的项目）时不出标记工具条：能选、能拷，不能改。
    override var inputAccessoryView: UIView? {
        get { isEditable ? super.inputAccessoryView : nil }
        set { super.inputAccessoryView = newValue }
    }

    /// iPad 上几个窗口并排：这个窗口不在前面了（去了另一个窗口打字）也马上存。
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        keyObserver = nil
        guard let window else { return }
        keyObserver = NotificationCenter.default.addObserver(forName: UIWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { (self?.delegate as? EditorCoordinator)?.flush() }
        }
    }
    /// 工具条「在这里拆开」。
    var onSplit: (() -> Void)?
    private(set) var isApplyingEdit = false
    var typewriter = EditorSettings() {
        didSet {
            guard typewriter != oldValue else { return }
            if typewriter.palette != oldValue.palette {
                backgroundColor = typewriter.palette.background
                lineMarkerView?.backgroundColor = typewriter.palette.text.withAlphaComponent(0.05)
            }
            setNeedsLayout()
            updateTypewriter(scroll: false)
        }
    }
    private var lastFocus: NSRange?

    /// 当前行底纹。第一次用到时才建（这个类经 init(usingTextLayoutManager:) 工厂方法创建，带初值的视图属性实测拿不稳）。
    private var lineMarkerView: UIView?

    private func lineMarker() -> UIView {
        if let v = lineMarkerView { return v }
        let v = UIView()
        v.backgroundColor = typewriter.palette.text.withAlphaComponent(0.05)
        v.isUserInteractionEnabled = false
        v.isHidden = true
        // 放在文字上面：TextKit 2 的文字画布自带不透明底，放下面会被挡住；颜色很淡，不碍读
        addSubview(v)
        lineMarkerView = v
        return v
    }

    // MARK: 打字机

    func updateTypewriter(scroll: Bool) {
        lastFocus = textLayoutManager?.folioApplyFocus(text: text, caret: selectedRange.location, mode: typewriter.highlight,
                                                       dim: typewriter.palette.text.withAlphaComponent(0.28), previous: lastFocus)
        applyTint()
        updateLineMarker()
        if scroll, let fraction = typewriter.fixedScrolling.fraction, markedTextRange == nil, let caret = caretLine() {
            // 可见高度只扣导航栏、键盘这些挡着的；为固定滚动多留的那半屏（contentInset.bottom）不算
            let obscuredBottom = adjustedContentInset.bottom - contentInset.bottom
            let visible = bounds.height - adjustedContentInset.top - obscuredBottom
            var y = caret.midY - visible * fraction - adjustedContentInset.top
            y = min(max(y, -adjustedContentInset.top), max(-adjustedContentInset.top, contentSize.height - bounds.height + adjustedContentInset.bottom))
            setContentOffset(CGPoint(x: contentOffset.x, y: y), animated: false)
        }
    }

    private func caretLine() -> CGRect? {
        guard let pos = selectedTextRange?.start else { return nil }
        let r = caretRect(for: pos)
        return r.isNull || r.isInfinite ? nil : r
    }

    private func updateLineMarker() {
        guard typewriter.lineMarker, selectedRange.length == 0, let caret = caretLine() else {
            lineMarkerView?.isHidden = true
            return
        }
        let marker = lineMarker()
        marker.isHidden = false
        // 行高倍数多出来的空白排在字上方，所以从光标底边往上量一行字高，不从光标顶边量
        let lineHeight = font?.lineHeight ?? caret.height
        marker.frame = CGRect(x: 0, y: caret.maxY - lineHeight - 6, width: bounds.width, height: lineHeight + 10)
    }

    // MARK: 跳转

    /// 跳到远处之前，先把文首到那里排好版：TextKit 2 对没排过的部分只估高度，
    /// 长文直接滚会落到错的地方（实测：七万字的章节里查找，跳过去屏幕上看不到命中处）。
    private func layoutThrough(_ offset: Int) {
        guard let tlm = textLayoutManager, let tcm = tlm.textContentManager,
              let end = tcm.location(tcm.documentRange.location, offsetBy: min(max(offset, 0), (text as NSString).length)),
              let range = NSTextRange(location: tcm.documentRange.location, end: end) else { return }
        tlm.ensureLayout(for: range)
    }

    override func scrollRangeToVisible(_ range: NSRange) {
        layoutThrough(NSMaxRange(range))
        super.scrollRangeToVisible(range)
    }

    /// 系统查找开始时先把整篇排好版，跳到第几处都准（查找会话本身还是系统的，替换照常）。
    override func findInteraction(_ interaction: UIFindInteraction, sessionFor view: UIView) -> UIFindSession? {
        layoutThrough((text as NSString).length)
        return super.findInteraction(interaction, sessionFor: view)
    }

    /// 把这个位置所在的行放到屏幕顶上（留一点空）。
    func scrollToTop(_ location: Int) {
        layoutThrough(location + 1)
        guard let pos = position(from: beginningOfDocument, offset: location) else { return }
        let r = caretRect(for: pos)
        guard !r.isNull, !r.isInfinite else { return }
        let maxY = max(-adjustedContentInset.top, contentSize.height - bounds.height + adjustedContentInset.bottom)
        let y = min(max(r.minY - adjustedContentInset.top - 24, -adjustedContentInset.top), maxY)
        setContentOffset(CGPoint(x: contentOffset.x, y: y), animated: false)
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
        textLayoutManager?.folioApplyTint(aiTint, color: typewriter.palette.aiChanged, previous: lastTint ?? [], length: (text as NSString).length)
        lastTint = aiTint
    }

    /// AI 的一批改法：一个撤销组里逐条做（撤销一下全回），做完淡底换成这批的，光标停在第一处。
    func apply(_ batch: AIEditBatch) {
        let coordinator = delegate as? EditorCoordinator
        coordinator?.isApplyingBatch = true
        undoManager?.beginUndoGrouping()
        for edit in batch.edits { apply(edit) }
        undoManager?.endUndoGrouping()
        coordinator?.isApplyingBatch = false
        coordinator?.state?.aiTint = batch.tint
        aiTint = batch.tint
        if let first = batch.tint.first {
            selectedRange = NSRange(location: first.location, length: 0)
            scrollRangeToVisible(first)
        }
    }

    /// 改字走 UITextInput 的 replace，能撤销，也会触发重排和存盘。只挪光标的（表格里跳格）不算改字。
    func apply(_ edit: TextEdit) {
        if edit.range.length == 0, edit.replacement.isEmpty {
            selectedRange = edit.selection
            scrollRangeToVisible(edit.selection)
            return
        }
        if let c = delegate as? EditorCoordinator, !c.allows(edit.range) { return }
        guard let start = position(from: beginningOfDocument, offset: edit.range.location),
              let end = position(from: start, offset: edit.range.length),
              let range = textRange(from: start, to: end) else { return }
        isApplyingEdit = true
        replace(range, withText: edit.replacement)
        isApplyingEdit = false
        selectedRange = edit.selection
        scrollRangeToVisible(edit.selection)
    }

    func perform(_ command: MarkupCommand) {
        if let edit = MarkupEditor.apply(command, text: text, selection: selectedRange) { apply(edit) }
    }

    /// 工具条「插入脚注」：光标在脚注上就改它。
    func requestFootnote() {
        (delegate as? EditorCoordinator)?.state?.requestFootnote(text: text, selection: selectedRange)
    }

    /// 链接按钮 / ⌘K：弹出链接面板（光标在已有的链接里就是改它）。
    func requestLink() {
        (delegate as? EditorCoordinator)?.state?.requestLink(text: text, selection: selectedRange)
    }

    func indent(outdent: Bool) {
        if let edit = MarkupEditor.indent(text: text, selection: selectedRange, outdent: outdent) { apply(edit) }
    }

    // MARK: 表格

    /// 光标在表格里吗。
    var isInTable: Bool { MarkdownTable.at(selectedRange.location, in: text) != nil }

    func performTable(_ command: TableEditor.Command) {
        if let edit = TableEditor.apply(command, text: text, selection: selectedRange) { apply(edit) }
    }

    func insertTable() {
        apply(TableEditor.insertTable(text: text, selection: selectedRange))
    }

    /// 格子里换行（写成 <br>）。
    func tableLineBreak() {
        if let edit = TableEditor.lineBreak(text: text, selection: selectedRange) { apply(edit) }
    }

    private var tableTap: TableTap?

    /// 点画成格子的表格：光标进点到的那一格。点在表格上时系统自己的点按让开（它会把光标放到那一行末尾的竖线外面）。
    func installTableTap() {
        let handler = TableTap(textView: self)
        let tap = UITapGestureRecognizer(target: handler, action: #selector(TableTap.tapped(_:)))
        tap.delegate = handler
        addGestureRecognizer(tap)
        tableTap = handler
    }

    /// 这个点（文字视图坐标）落在画成格子的表格行上：返回那一格内容末尾的位置。
    func tableCaret(at point: CGPoint) -> Int? {
        guard let tlm = textLayoutManager, let tcm = tlm.textContentManager else { return nil }
        let p = CGPoint(x: point.x - textContainerInset.left, y: point.y - textContainerInset.top)
        guard let fragment = tlm.textLayoutFragment(for: p) as? TableRowFragment else { return nil }
        let frame = fragment.layoutFragmentFrame
        guard let offset = fragment.caretOffset(at: CGPoint(x: p.x - frame.minX, y: p.y - frame.minY)) else { return nil }
        return tcm.offset(from: tcm.documentRange.location, to: fragment.rangeInElement.location) + offset
    }

    /// 外接键盘的快捷键，和 Mac 一样。
    override var keyCommands: [UIKeyCommand]? {
        func cmd(_ title: String, _ input: String, _ flags: UIKeyModifierFlags, _ action: Selector) -> UIKeyCommand {
            let c = UIKeyCommand(title: title, action: action, input: input, modifierFlags: flags)
            c.wantsPriorityOverSystemBehavior = true
            return c
        }
        // 表格的几个只在光标在表格里时才接管（不然 ⇧↩ 之类照常）
        let table = isInTable ? [
            cmd("格子里换行", "\r", .shift, #selector(keyTableBreak)),
            cmd("在上面插入一行", UIKeyCommand.inputUpArrow, [.control, .alternate], #selector(keyRowAbove)),
            cmd("在下面插入一行", UIKeyCommand.inputDownArrow, [.control, .alternate], #selector(keyRowBelow)),
            cmd("在左边插入一列", UIKeyCommand.inputLeftArrow, [.control, .alternate], #selector(keyColumnLeft)),
            cmd("在右边插入一列", UIKeyCommand.inputRightArrow, [.control, .alternate], #selector(keyColumnRight)),
            cmd("上移这一行", UIKeyCommand.inputUpArrow, [.control, .command], #selector(keyMoveRowUp)),
            cmd("下移这一行", UIKeyCommand.inputDownArrow, [.control, .command], #selector(keyMoveRowDown)),
            cmd("左移这一列", UIKeyCommand.inputLeftArrow, [.control, .command], #selector(keyMoveColumnLeft)),
            cmd("右移这一列", UIKeyCommand.inputRightArrow, [.control, .command], #selector(keyMoveColumnRight)),
        ] : []
        return table + [
            cmd("加粗", "b", .command, #selector(keyStrong)),
            cmd("斜体", "i", .command, #selector(keyEmphasis)),
            cmd("链接", "k", .command, #selector(keyLink)),
            cmd("清除标记", "l", .command, #selector(keyRemoveMarkup)),
            cmd("补上结尾标记", UIKeyCommand.inputEscape, [], #selector(keyCloseMarkup)),
            cmd("一级标题", "1", [.command, .alternate], #selector(keyH1)),
            cmd("二级标题", "2", [.command, .alternate], #selector(keyH2)),
            cmd("三级标题", "3", [.command, .alternate], #selector(keyH3)),
            cmd("缩进", "\t", [], #selector(keyIndent)),
            cmd("退回", "\t", .shift, #selector(keyOutdent)),
        ]
    }

    @objc private func keyStrong() { perform(.strong) }
    @objc private func keyEmphasis() { perform(.emphasis) }
    @objc private func keyLink() { requestLink() }
    @objc private func keyRemoveMarkup() { perform(.removeMarkup) }
    /// iPad 外接键盘的 Esc：补上开了没合上的标记（Ulysses 的 Smart Tags）
    @objc private func keyCloseMarkup() { if markedTextRange == nil { perform(.closeMarkup) } }
    @objc private func keyH1() { perform(.heading(1)) }
    @objc private func keyH2() { perform(.heading(2)) }
    @objc private func keyH3() { perform(.heading(3)) }
    @objc private func keyIndent() {
        if let edit = TableEditor.apply(.nextCell, text: text, selection: selectedRange)
            ?? MarkupEditor.indent(text: text, selection: selectedRange, outdent: false) {
            apply(edit)
        } else {
            insertText("\t")
        }
    }
    @objc private func keyOutdent() {
        if let edit = TableEditor.apply(.previousCell, text: text, selection: selectedRange) { apply(edit) } else { indent(outdent: true) }
    }
    @objc private func keyTableBreak() { tableLineBreak() }
    @objc private func keyRowAbove() { performTable(.insertRowAbove) }
    @objc private func keyRowBelow() { performTable(.insertRowBelow) }
    @objc private func keyColumnLeft() { performTable(.insertColumnLeft) }
    @objc private func keyColumnRight() { performTable(.insertColumnRight) }
    @objc private func keyMoveRowUp() { performTable(.moveRowUp) }
    @objc private func keyMoveRowDown() { performTable(.moveRowDown) }
    @objc private func keyMoveColumnLeft() { performTable(.moveColumnLeft) }
    @objc private func keyMoveColumnRight() { performTable(.moveColumnRight) }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 窄屏（手机）：左边贴边一点、让标题井号挂进槽里，右边留出和正文对称的空白
        let compact = bounds.width < columnWidth + 40
        let side = max(4, (bounds.width - columnWidth) / 2)
        let inset = UIEdgeInsets(top: 24, left: compact ? 2 : side, bottom: 48, right: compact ? 18 : side)
        if textContainerInset != inset { textContainerInset = inset }
        // 固定滚动时文末多留半屏
        let overscroll = typewriter.fixedScrolling != .off ? bounds.height * 0.5 : 0
        if contentInset.bottom != overscroll { contentInset.bottom = overscroll }
        updateLineMarker()
        // 转屏、分屏改了宽度：图片跟着缩放
        if let c = delegate as? EditorCoordinator {
            let storage = textStorage
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // 重排前记下屏幕顶上那个字，重排后让它还在顶上
                let top = self.closestPosition(to: CGPoint(x: 60, y: self.contentOffset.y + self.adjustedContentInset.top + 30))
                    .map { self.offset(from: self.beginningOfDocument, to: $0) }
                if c.refreshImagesIfNeeded(in: storage), let top { self.scrollToTop(top) }
            }
        }
    }

    // MARK: 图片：粘贴、从照片 / 文件插入

    /// 存好图片、返回写进正文的相对路径（存在光标所在那篇旁边的 assets/）。
    var onInsertImage: ((Data, String, Int) -> String?)?

    func insertImage(_ data: Data, type: UTType?) {
        guard let (d, ext) = ImageData.normalized(data, type: type),
              let path = onInsertImage?(d, ext, selectedRange.location) else { return }
        apply(MarkupEditor.insertBlock(ImageAssets.markdown(for: path), text: text, selection: selectedRange))
    }

    override func paste(_ sender: Any?) {
        let pb = UIPasteboard.general
        if pb.hasImages, !pb.hasStrings, let image = pb.image, let png = image.pngData() {
            insertImage(png, type: .png)
            return
        }
        super.paste(sender)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)), UIPasteboard.general.hasImages { return true }
        return super.canPerformAction(action, withSender: sender)
    }

    private var presenter: UIViewController? {
        var vc = window?.rootViewController
        while let p = vc?.presentedViewController { vc = p }
        return vc
    }

    func presentPhotoPicker() {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 0
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        presenter?.present(picker, animated: true)
    }

    func presentFilePicker() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        presenter?.present(picker, animated: true)
    }
}

/// 点画成格子的表格：只认点在表格行上的点按；这时文字视图自己的点按要等它不成才算。
final class TableTap: NSObject, UIGestureRecognizerDelegate {
    private weak var textView: FolioUITextView?

    init(textView: FolioUITextView) {
        self.textView = textView
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let tv = textView else { return false }
        return tv.tableCaret(at: touch.location(in: tv)) != nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        guard let tv = textView, let view = other.view else { return false }
        return other is UITapGestureRecognizer && view.isDescendant(of: tv)
    }

    @objc func tapped(_ recognizer: UITapGestureRecognizer) {
        guard let tv = textView, recognizer.state == .ended, let caret = tv.tableCaret(at: recognizer.location(in: tv)) else { return }
        if !tv.isFirstResponder { tv.becomeFirstResponder() }
        tv.selectedRange = NSRange(location: min(caret, (tv.text as NSString).length), length: 0)
    }
}

extension FolioUITextView: PHPickerViewControllerDelegate, UIDocumentPickerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        for result in results {
            let provider = result.itemProvider
            let type = provider.registeredContentTypes.first { $0.conforms(to: .image) } ?? .image
            provider.loadDataRepresentation(for: type) { [weak self] data, _ in
                guard let data else { return }
                Task { @MainActor in self?.insertImage(data, type: type) }
            }
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        for u in urls {
            if let d = try? Data(contentsOf: u) { insertImage(d, type: UTType(filenameExtension: u.pathExtension)) }
        }
    }
}
#endif
