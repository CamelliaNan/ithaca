#if os(iOS)
import FolioKit
import UIKit

/// 键盘上方的标记工具条（Ulysses 的 Keyboard Bar）：撤销 / 重做，块级 / 行内 / 对象几组，加清除标记、查找。
/// 照 Ulysses 42 改了三处：撤销 / 重做放最左（不用滑、做不了时变灰）；无序 / 有序 / 缩进 / 退回收进一个「列表」菜单；
/// 收键盘挪到编辑器顶栏的「完成」（EditorScreen）。
final class MarkupBar: UIInputView {
    private weak var textView: FolioUITextView?
    private var undoButton: UIButton?
    private var redoButton: UIButton?

    init(textView: FolioUITextView) {
        self.textView = textView
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: 48), inputViewStyle: .keyboard)
        allowsSelfSizing = true

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)

        let stack = UIStackView(arrangedSubviews: buttons())
        stack.axis = .horizontal
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: 48),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            stack.heightAnchor.constraint(equalToConstant: 40),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - 撤销 / 重做

    /// 撤销栈一变（打字、撤销、重做、AI 落一批）就重算两个按钮能不能点。文字视图的撤销管理器是系统给的，只认它发的。
    override func didMoveToWindow() {
        super.didMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard window != nil else { return }
        for name in [Notification.Name.NSUndoManagerCheckpoint, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange, .NSUndoManagerDidCloseUndoGroup] {
            NotificationCenter.default.addObserver(self, selector: #selector(undoStackChanged(_:)), name: name, object: nil)
        }
        refreshUndoButtons()
    }

    @objc private func undoStackChanged(_ note: Notification) {
        guard let manager = textView?.undoManager, note.object as? UndoManager === manager else { return }
        refreshUndoButtons()
    }

    private func refreshUndoButtons() {
        undoButton?.isEnabled = textView?.undoManager?.canUndo ?? false
        redoButton?.isEnabled = textView?.undoManager?.canRedo ?? false
    }

    private func buttons() -> [UIView] {
        let undo = button("arrow.uturn.backward", "撤销") { $0.undoManager?.undo() }
        let redo = button("arrow.uturn.forward", "重做") { $0.undoManager?.redo() }
        undoButton = undo
        redoButton = redo
        return [
            undo,
            redo,
            separator(),
            menuButton("number", title: "标题", items: (1...6).map { n in
                UIAction(title: String(repeating: "#", count: n) + " \(n) 级标题") { [weak self] _ in self?.textView?.perform(.heading(n)) }
            }),
            button("bold", "加粗") { $0.perform(.strong) },
            button("italic", "斜体") { $0.perform(.emphasis) },
            button("link", "链接") { $0.requestLink() },
            separator(),
            button("text.quote", "引用") { $0.perform(.blockquote) },
            menuButton("list.bullet", title: "列表", items: [
                UIAction(title: "无序列表", image: UIImage(systemName: "list.bullet")) { [weak self] _ in self?.textView?.perform(.unorderedList) },
                UIAction(title: "有序列表", image: UIImage(systemName: "list.number")) { [weak self] _ in self?.textView?.perform(.orderedList) },
                UIAction(title: "缩进", image: UIImage(systemName: "increase.indent")) { [weak self] _ in self?.textView?.indent(outdent: false) },
                UIAction(title: "退回", image: UIImage(systemName: "decrease.indent")) { [weak self] _ in self?.textView?.indent(outdent: true) },
            ]),
            separator(),
            menuButton("ellipsis.curlybraces", title: "更多", items: [
                UIAction(title: "行内代码", image: UIImage(systemName: "chevron.left.forwardslash.chevron.right")) { [weak self] _ in self?.textView?.perform(.code) },
                UIAction(title: "代码块", image: UIImage(systemName: "curlybraces")) { [weak self] _ in self?.textView?.perform(.codeBlock) },
                UIAction(title: "删除线", image: UIImage(systemName: "strikethrough")) { [weak self] _ in self?.textView?.perform(.strikethrough) },
                UIAction(title: "高亮", image: UIImage(systemName: "highlighter")) { [weak self] _ in self?.textView?.perform(.highlight) },
                UIAction(title: "插入脚注", image: UIImage(systemName: "text.append")) { [weak self] _ in self?.textView?.requestFootnote() },
                UIAction(title: "插入公式", image: UIImage(systemName: "function")) { [weak self] _ in
                    guard let tv = self?.textView else { return }
                    tv.apply(MathEditor.insert(text: tv.text, selection: tv.selectedRange))
                },
                UIAction(title: "补上结尾标记", image: UIImage(systemName: "text.badge.checkmark")) { [weak self] _ in self?.textView?.perform(.closeMarkup) },
                UIAction(title: "换成弯引号", image: UIImage(systemName: "quote.opening")) { [weak self] _ in self?.textView?.perform(.curlyQuotes) },
                UIAction(title: "在这里拆开", image: UIImage(systemName: "scissors")) { [weak self] _ in self?.textView?.onSplit?() },
            ]),
            menuButton("photo", title: "插入图片", items: [
                UIAction(title: "从照片…", image: UIImage(systemName: "photo.on.rectangle")) { [weak self] _ in self?.textView?.presentPhotoPicker() },
                UIAction(title: "从文件…", image: UIImage(systemName: "folder")) { [weak self] _ in self?.textView?.presentFilePicker() },
            ]),
            tableButton(),
            button("eraser", "清除标记") { $0.perform(.removeMarkup) },
            button("magnifyingglass", "查找") { $0.findInteraction?.presentFindNavigator(showingReplace: false) },
        ]
    }

    private func button(_ symbol: String, _ label: String, action: @escaping (FolioUITextView) -> Void) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbol)
        config.baseForegroundColor = .label
        let b = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            if let tv = self?.textView { action(tv) }
        })
        b.accessibilityLabel = label
        b.widthAnchor.constraint(equalToConstant: 40).isActive = true
        return b
    }

    private func menuButton(_ symbol: String, title: String, items: [UIAction]) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbol)
        config.baseForegroundColor = .label
        let b = UIButton(configuration: config)
        b.menu = UIMenu(title: title, children: items)
        b.showsMenuAsPrimaryAction = true
        b.accessibilityLabel = title
        b.widthAnchor.constraint(equalToConstant: 40).isActive = true
        return b
    }

    /// 表格：不在表格里只有「插入表格」；在表格里是加删挪行列、对齐、排序。每次点开时现算。
    private func tableButton() -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "tablecells")
        config.baseForegroundColor = .label
        let b = UIButton(configuration: config)
        let items = UIDeferredMenuElement.uncached { [weak self] completion in
            guard let tv = self?.textView else { return completion([]) }
            func act(_ title: String, _ symbol: String?, _ command: TableEditor.Command) -> UIAction {
                UIAction(title: title, image: symbol.map { UIImage(systemName: $0) } ?? nil) { [weak tv] _ in tv?.performTable(command) }
            }
            let insert = UIAction(title: "插入表格", image: UIImage(systemName: "tablecells.badge.ellipsis")) { [weak tv] _ in tv?.insertTable() }
            guard tv.isInTable else { return completion([insert]) }
            completion([
                UIMenu(options: .displayInline, children: [
                    act("下一格", "arrow.right.to.line", .nextCell),
                    UIAction(title: "格子里换行", image: UIImage(systemName: "return")) { [weak tv] _ in tv?.tableLineBreak() },
                ]),
                UIMenu(options: .displayInline, children: [
                    act("在上面插入一行", "arrow.up.to.line", .insertRowAbove),
                    act("在下面插入一行", "arrow.down.to.line", .insertRowBelow),
                    act("在左边插入一列", "arrow.left.to.line", .insertColumnLeft),
                    act("在右边插入一列", "arrow.right.to.line", .insertColumnRight),
                ]),
                UIMenu(title: "移动", image: UIImage(systemName: "arrow.up.and.down.and.arrow.left.and.right"), children: [
                    act("上移这一行", "arrow.up", .moveRowUp),
                    act("下移这一行", "arrow.down", .moveRowDown),
                    act("左移这一列", "arrow.left", .moveColumnLeft),
                    act("右移这一列", "arrow.right", .moveColumnRight),
                ]),
                UIMenu(title: "对齐", image: UIImage(systemName: "text.aligncenter"), children: [
                    act("这一列靠左", "text.alignleft", .align(.left)),
                    act("这一列居中", "text.aligncenter", .align(.center)),
                    act("这一列靠右", "text.alignright", .align(.right)),
                ]),
                UIMenu(title: "排序", image: UIImage(systemName: "arrow.up.arrow.down"), children: [
                    act("按这一列排序（升序）", nil, .sort(ascending: true)),
                    act("按这一列排序（降序）", nil, .sort(ascending: false)),
                ]),
                UIMenu(options: .displayInline, children: [
                    act("删除这一行", "minus.rectangle", .deleteRow),
                    act("删除这一列", "minus.square", .deleteColumn),
                ]),
            ])
        }
        b.menu = UIMenu(title: "表格", children: [items])
        b.showsMenuAsPrimaryAction = true
        b.preferredMenuElementOrder = .fixed
        b.accessibilityLabel = "表格"
        b.widthAnchor.constraint(equalToConstant: 40).isActive = true
        return b
    }

    private func separator() -> UIView {
        let v = UIView()
        v.backgroundColor = .separator
        v.widthAnchor.constraint(equalToConstant: 1).isActive = true
        v.heightAnchor.constraint(equalToConstant: 22).isActive = true
        let wrap = UIStackView(arrangedSubviews: [v])
        wrap.alignment = .center
        wrap.layoutMargins = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        wrap.isLayoutMarginsRelativeArrangement = true
        return wrap
    }
}
#endif
