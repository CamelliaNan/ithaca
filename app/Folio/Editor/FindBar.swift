#if os(macOS)
import AppKit
import FolioKit
import WebKit

/// 查找条背后「怎么找」：网页用脚本找、PDF 用 PDFKit 找。回来的是（第几处, 共几处），没找到是 (0, 0)
@MainActor
protocol FindEngine: AnyObject {
    var placeholder: String { get }
    /// 收起查找条后光标回到这里
    var contentView: NSView? { get }
    func search(_ query: String, _ done: @escaping (Int, Int) -> Void)
    func step(_ direction: Int, _ done: @escaping (Int, Int) -> Void)
    func clear()
    func selectedText(_ done: @escaping (String?) -> Void)
}

/// 内容外面套一层：⌘F 时顶上出一条查找条（网页、PDF 都用它）
final class FindHost: NSView {
    let content: NSView
    let findBar: FindBar

    init(content: NSView, engine: FindEngine) {
        self.content = content
        findBar = FindBar(engine: engine)
        super.init(frame: .zero)
        addSubview(content)
        addSubview(findBar)
        findBar.isHidden = true
        findBar.onVisibilityChange = { [weak self] in self?.needsLayout = true }
    }

    required init?(coder: NSCoder) { fatalError("不从归档里读") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let barHeight: CGFloat = findBar.isVisible ? 36 : 0
        findBar.isHidden = !findBar.isVisible
        findBar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: barHeight)
        content.frame = NSRect(x: 0, y: barHeight, width: bounds.width, height: max(0, bounds.height - barHeight))
    }
}

/// 查找条：输入就找、所有匹配标出来、当前这处滚到眼前；「第 2 处 / 共 5 处」；
/// 回车 / ⌘G 下一个，⇧回车 / ⇧⌘G 上一个，⌘E 用选中的字找，Esc / 「完成」收起
final class FindBar: NSView, NSSearchFieldDelegate {
    private let engine: FindEngine
    private let field = NSSearchField()
    private let count = NSTextField(labelWithString: "")
    private let previous = NSButton()
    private let next = NSButton()
    private let done = NSButton(title: "完成", target: nil, action: nil)
    private(set) var isVisible = false
    var onVisibilityChange: (() -> Void)?

    init(engine: FindEngine) {
        self.engine = engine
        super.init(frame: .zero)
        field.placeholderString = engine.placeholder
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.translatesAutoresizingMaskIntoConstraints = false
        count.font = .systemFont(ofSize: 11)
        count.textColor = .secondaryLabelColor
        count.translatesAutoresizingMaskIntoConstraints = false
        for (button, symbol, label, action) in [(previous, "chevron.left", "上一个", #selector(goPrevious)), (next, "chevron.right", "下一个", #selector(goNext))] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.bezelStyle = .accessoryBarAction
            button.isBordered = true
            button.target = self
            button.action = action
            button.toolTip = label
            button.translatesAutoresizingMaskIntoConstraints = false
        }
        done.bezelStyle = .accessoryBarAction
        done.target = self
        done.action = #selector(close)
        done.translatesAutoresizingMaskIntoConstraints = false
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        for v in [field, count, previous, next, done, line] { addSubview(v) }
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
            field.widthAnchor.constraint(equalToConstant: 240),
            count.leadingAnchor.constraint(equalTo: field.trailingAnchor, constant: 10),
            count.centerYAnchor.constraint(equalTo: centerYAnchor),
            previous.leadingAnchor.constraint(equalTo: count.trailingAnchor, constant: 8),
            previous.centerYAnchor.constraint(equalTo: centerYAnchor),
            next.leadingAnchor.constraint(equalTo: previous.trailingAnchor, constant: 2),
            next.centerYAnchor.constraint(equalTo: centerYAnchor),
            done.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            done.centerYAnchor.constraint(equalTo: centerYAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("不从归档里读") }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }

    // MARK: 打开、收起

    /// ⌘F：打开（开着就把光标放回输入框、全选）
    func show() {
        if !isVisible {
            isVisible = true
            onVisibilityChange?()
        }
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        if !field.stringValue.isEmpty { search() }
    }

    @objc func close() {
        guard isVisible else { return }
        isVisible = false
        onVisibilityChange?()
        engine.clear()
        window?.makeFirstResponder(engine.contentView)
    }

    /// 用选中的字找（⌘E）
    func useSelection() {
        engine.selectedText { [weak self] text in
            guard let self, let text, !text.isEmpty else { return }
            self.field.stringValue = text
            self.show()
        }
    }

    /// 内容重读了、换页了：开着就照原来的字再标一遍
    func contentDidLoad() {
        if isVisible, !field.stringValue.isEmpty { search() }
    }

    // MARK: 找

    @objc func goNext() { step(1) }
    @objc func goPrevious() { step(-1) }

    func step(_ direction: Int) {
        if !isVisible { show() }
        guard !field.stringValue.isEmpty else { return }
        engine.step(direction) { [weak self] in self?.showCount($0, $1, "step(\(direction))") }
    }

    private func search() {
        let query = field.stringValue
        guard !query.isEmpty else {
            engine.clear()
            showCount(0, 0, "clear")
            return
        }
        engine.search(query) { [weak self] in self?.showCount($0, $1, "search(\(query))") }
    }

    private func showCount(_ current: Int, _ total: Int, _ what: String) {
        count.stringValue = field.stringValue.isEmpty ? "" : total == 0 ? "没有找到" : "第 \(current) 处 / 共 \(total) 处"
        previous.isEnabled = total > 1
        next.isEnabled = total > 1
        #if DEBUG
        DebugLog.write("find: \(what.prefix(30)) → \(current)/\(total)")
        #endif
    }

    // MARK: 输入框

    func controlTextDidChange(_ obj: Notification) { search() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            step(NSEvent.modifierFlags.contains(.shift) ? -1 : 1)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            close()
            return true
        default:
            return false
        }
    }

    /// 编辑菜单「查找」那几项（NSTextFinder.Action 的编号：1 查找…、2 下一个、3 上一个、7 用所选内容查找、11 收起）
    func perform(tag: Int) -> Bool {
        switch tag {
        case NSTextFinder.Action.showFindInterface.rawValue: show()
        case NSTextFinder.Action.nextMatch.rawValue: step(1)
        case NSTextFinder.Action.previousMatch.rawValue: step(-1)
        case NSTextFinder.Action.setSearchString.rawValue: useSelection()
        case NSTextFinder.Action.hideFindInterface.rawValue: close()
        default: return false
        }
        return true
    }

    static func handles(tag: Int) -> Bool { [1, 2, 3, 7, 11].contains(tag) }

    #if DEBUG
    /// 自测：找这几个字，再跳到下一处，看日志里的「第几处 / 共几处」
    func selfTest(_ query: String) {
        show()
        field.stringValue = query
        search()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.step(1) }
    }
    #endif
}

// MARK: - 网页

/// 网页里找：不分大小写（样式、脚本里的不算），用 CSS Highlight 标出来（网页本身不动）；
/// 全部标黄、当前这处标橙并滚到眼前，在折叠段落（details）里就展开
final class WebFindEngine: FindEngine {
    private weak var webView: WKWebView?
    init(webView: WKWebView) { self.webView = webView }

    var placeholder: String { "在网页里查找" }
    var contentView: NSView? { webView }

    func search(_ query: String, _ done: @escaping (Int, Int) -> Void) {
        guard let data = try? JSONEncoder().encode(query), let literal = String(data: data, encoding: .utf8) else { return }
        run("search(\(literal))", done)
    }

    func step(_ direction: Int, _ done: @escaping (Int, Int) -> Void) { run("step(\(direction))", done) }

    func clear() { run("clear()") { _, _ in } }

    func selectedText(_ done: @escaping (String?) -> Void) {
        webView?.evaluateJavaScript("String(window.getSelection())") { value, _ in
            MainActor.assumeIsolated { done(value as? String) }
        }
    }

    private func run(_ call: String, _ done: @escaping (Int, Int) -> Void) {
        webView?.evaluateJavaScript(Self.script + "window.__folioFind.\(call)") { value, _ in
            MainActor.assumeIsolated {
                let pair = (value as? [NSNumber])?.map(\.intValue) ?? [0, 0]
                done(pair.first ?? 0, pair.count > 1 ? pair[1] : 0)
            }
        }
    }

    private static let script = """
    window.__folioFind = window.__folioFind || (() => {
      let ranges = [], index = -1;
      const style = document.createElement('style');
      style.textContent = '::highlight(folio-find){background-color:rgba(255,214,10,.45)} ::highlight(folio-find-current){background-color:#FF9F0A;color:#000}';
      document.documentElement.appendChild(style);
      const paint = () => {
        if (!window.CSS || !CSS.highlights) return;
        if (ranges.length) CSS.highlights.set('folio-find', new Highlight(...ranges)); else CSS.highlights.delete('folio-find');
        if (index < 0) { CSS.highlights.delete('folio-find-current'); return; }
        const r = ranges[index];
        CSS.highlights.set('folio-find-current', new Highlight(r));
        const holder = r.startContainer.parentElement;
        const folded = holder && holder.closest('details:not([open])');
        if (folded) folded.open = true;
        const box = r.getBoundingClientRect();
        if (box.top < 40 || box.bottom > innerHeight - 40) window.scrollBy({top: box.top - innerHeight / 3, behavior: 'instant'});
      };
      const result = () => [index + 1, ranges.length];
      return {
        search(q) {
          ranges = []; index = -1;
          if (q) {
            const needle = q.toLocaleLowerCase();
            const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, { acceptNode: n => {
              const p = n.parentElement;
              return p && !p.closest('script,style,noscript,template') ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_REJECT;
            }});
            for (let n = w.nextNode(); n; n = w.nextNode()) {
              const hay = n.textContent.toLocaleLowerCase();
              for (let i = hay.indexOf(needle); i >= 0; i = hay.indexOf(needle, i + needle.length)) {
                const r = new Range(); r.setStart(n, i); r.setEnd(n, Math.min(i + q.length, n.textContent.length)); ranges.push(r);
              }
            }
            index = ranges.length ? 0 : -1;
          }
          paint(); return result();
        },
        step(d) { if (ranges.length) { index = (index + d + ranges.length) % ranges.length; paint(); } return result(); },
        clear() { ranges = []; index = -1; paint(); return result(); }
      };
    })();
    """
}
#endif
