import FolioKit
import SwiftUI

/// 一个编辑器：读进来交给文字视图，改了就过一会儿自动存。urls 为空时打开示例文稿（不存盘）。
/// 几篇（黏着的一串、多选的几篇）就连着显示在一个编辑器里，中间夹分隔行；存盘时拆回各篇，只写改过的。
/// 一个窗口里可以有两个（第二编辑器），几个窗口也可以开着同一篇：一处存了，别处没改过那篇的就跟着换。
struct EditorScreen: View {
    let urls: [URL]
    /// 打开时光标放到哪篇的开头（在一串里点的那篇）。
    var focus: URL?
    /// 主编辑器还是第二编辑器。
    var slot: EditorSlot = .primary
    @Environment(LibraryModel.self) private var library
    @Environment(SettingsStore.self) private var settings
    @Environment(AIProviderStore.self) private var aiProviders
    @State private var initialText: String?
    @State private var loadError: String?
    /// 点开的那篇还在 iCloud 上：等它下下来（不在主线程上干等）
    @State private var isDownloading = false
    @State private var editor = EditorState()
    /// 各篇上次存（或打开、或换成别处存的）时的内容：存盘时只写变了的；别处存了某篇时，这边那篇没动过才换。
    @State private var saved: [String] = []
    /// 打开时的内容：关掉时变了的那几篇按标题改名。
    @State private var opened: [String] = []
    @AppStorage("counterMetric") private var counterMetric = CounterMetric.words
    @Environment(\.openURL) private var openURL
    /// 点的链接指的那篇找不到了。
    @State private var linkProblem: LinkProblem?

    private var isComposite: Bool { urls.count > 1 }
    /// 在归档了的项目里
    private var isReadOnly: Bool { urls.contains(where: library.isReadOnly) }

    var body: some View {
        content
        .task(id: urls) { await load() }
        .onChange(of: focus) { _, f in jump(to: f) }
        .onChange(of: library.externalChange?.at) { reloadExternalChange() }
        .onChange(of: editor.splitRequest) { split() }
        .onAppear {
            editor.urls = urls
            library.editorStates[slot] = editor
            library.core.register(editor: editor)
            editor.requestAI = { [weak library] in library?.showAIPanel() }
        }
        #if DEBUG
        // 调试：-FolioAITest "原文=>新文;原文=>新文" 打开后 1.5 秒把这几条当 AI 的改法落进去（看淡底、撤销）
        .onChange(of: initialText) { _, text in
            let args = ProcessInfo.processInfo.arguments
            guard let text, let i = args.firstIndex(of: "-FolioAITest"), i + 1 < args.count else { return }
            let proposals = args[i + 1].split(separator: ";").compactMap { pair -> EditProposal? in
                let parts = pair.components(separatedBy: "=>")
                return parts.count == 2 ? EditProposal(original: parts[0], replacement: parts[1]) : nil
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.5))
                let current = editor.currentText?() ?? text
                let r = EditProposals.resolve(proposals, in: current)
                DebugLog.write("ai test: \(r.matches.count) matched, rejected \(r.rejections.map { "\($0.index):\($0.reason)" })")
                editor.pendingBatch = AIEditBatch(r, in: current)
                guard args.contains("-FolioAITestUndo") else { return }
                try? await Task.sleep(for: .seconds(2.5))
                DebugLog.write("ai test: before undo \((editor.currentText?() ?? "").count) chars, tint \(editor.aiTint.count)")
                editor.undoRequest += 1
                try? await Task.sleep(for: .seconds(1))
                let after = editor.currentText?() ?? ""
                DebugLog.write("ai test: after undo same as original: \(after == current), tint \(editor.aiTint.count)")
            }
        }
        #endif
        .onDisappear {
            library.core.unregister(editor: editor)
            if library.editorStates[slot] === editor { library.editorStates[slot] = nil }
        }
        #if os(iOS)
        // 手机上计数器放进导航栏中间，不压在正文上
        .toolbar {
            ToolbarItem(placement: .principal) { counter }
            // 打字时顶栏右边一个醒目的「完成」收键盘（Ulysses 42 iPhone 顶栏；以前在标记工具条最右，要先滑到头）
            if editor.isEditing, UIDevice.current.userInterfaceIdiom == .phone {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { editor.endEditing?() }
                        .buttonStyle(.glassProminent)
                }
            }
        }
        #endif
    }

    #if os(macOS)
    /// 选中一段后浮在它上面的小条（AI 协作设计稿第二段）：改写、精简、扩写、润色直接发；「自己说」打开面板带着选区。
    @ViewBuilder
    private var selectionBar: some View {
        if !isReadOnly, editor.selection.length > 0, let rect = editor.selectionRect {
            let quick: [(String, String)] = [
                ("改写", "把选中的这一段改写一遍：意思不变，更顺、更像作者自己的话。"),
                ("精简", "把选中的这一段精简：去掉多余的字和重复，意思不变。"),
                ("扩写", "把选中的这一段扩写：顺着原来的意思和语气展开，多写一些细节。"),
                ("润色", "润色选中的这一段：只改措辞和标点，不动意思和结构。"),
            ]
            HStack(spacing: 2) {
                ForEach(quick, id: \.0) { title, instruction in
                    Button(title) { library.ai.send(providers: aiProviders, library: library, instruction: instruction) }
                }
                Divider().frame(height: 14)
                Button("自己说…") { library.showAIPanel() }
                if library.ai.isStreaming { ProgressView().controlSize(.mini).padding(.leading, 4) }
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.regularMaterial, in: .capsule)
            .shadow(radius: 2, y: 1)
            .disabled(library.ai.isStreaming)
            .offset(x: max(8, rect.minX - 8), y: max(8, rect.minY - 32))
            .transition(.opacity)
        }
    }
    #endif

    private var content: some View {
        Group {
            if let initialText {
                MarkdownEditor(text: initialText, settings: settings.editor, state: editor, positionKey: positionKey,
                               isEditable: !isReadOnly, onSave: { save($0) }, onClose: { close($0, edited: $1) })
                #if os(macOS)
                .overlay(alignment: .topTrailing) { counter }
                .overlay(alignment: .topLeading) { selectionBar }
                #endif
                .overlay(alignment: .top) {
                    if isReadOnly {
                        Label(urls.contains(where: library.core.isArchived) ? "已归档 · 只读" : "还在从 iCloud 下载 · 先只读",
                              systemImage: urls.contains(where: library.core.isArchived) ? "archivebox" : "icloud.and.arrow.down")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(.thinMaterial, in: .capsule)
                            .padding(.top, 8)
                    }
                }
            } else if let loadError {
                ContentUnavailableView("打不开", systemImage: "exclamationmark.triangle", description: Text(loadError))
            } else if isDownloading {
                ProgressView("正在从 iCloud 下载这篇…")
            } else {
                ProgressView()
            }
        }
        .sheet(item: Binding(get: { editor.linkDraft }, set: { editor.linkDraft = $0 })) { draft in
            linkPicker(draft)
        }
        .sheet(item: Binding(get: { editor.footnoteDraft }, set: { editor.footnoteDraft = $0 })) { draft in
            FootnoteEditor(draft: draft, currentText: { editor.currentText?() ?? "" }, onEdit: { editor.pendingEdit = $0 })
        }
        .alert("找不到链接的那篇", isPresented: Binding(get: { linkProblem != nil }, set: { if !$0 { linkProblem = nil } }), presenting: linkProblem) { p in
            Button("重新指定…") { respecify(p) }
            Button("好", role: .cancel) {}
        } message: { p in
            Text("「\(p.name)」可能被删了，或在 Ithaca 外面改了名。可以重新指定它链到哪篇。")
        }
    }

    private func linkPicker(_ draft: LinkDraft) -> some View {
        let open: (() -> Void)? = draft.existing.map { dest in { follow(dest, at: draft.range.location) } }
        return LinkPicker(draft: draft, onEdit: { editor.pendingEdit = $0 }, onFollow: open)
            .environment(library)
    }

    private func respecify(_ p: LinkProblem) {
        editor.requestLink(text: editor.currentText?() ?? "", selection: NSRange(location: p.location + 1, length: 0))
    }

    // MARK: 别处的改动

    /// 别处改了（另一台设备、别的程序，或改名时顺手改了链接）的那几篇：换成磁盘上的。
    private func reloadExternalChange() {
        guard let change = library.externalChange else { return }
        let changed = Set(change.urls.map(\.standardizedFileURL.path))
        var updates: [Int: String] = [:]
        for i in urls.indices where changed.contains(urls[i].standardizedFileURL.path) {
            if let disk = try? CoordinatedText.read(urls[i]) { updates[i] = disk }
        }
        take(updates)
    }

    /// 另一个编辑器（这个窗口的另一边，或别的窗口）存了其中一篇。
    private func receiveSave(_ url: URL, _ text: String) {
        let path = url.standardizedFileURL.path
        guard let i = urls.firstIndex(where: { $0.standardizedFileURL.path == path }) else { return }
        take([i: text])
    }

    /// 换上别处的新内容：这边自上次存盘后没动过的那几篇才换（这边也改了的以这边为准，存盘时盖过去）。
    /// 只换改了的那段，光标和滚动位置不跳；正在用输入法拼字就等拼完。
    private func take(_ updates: [Int: String]) {
        guard !updates.isEmpty else { return }
        guard let current = editor.currentText?() else {
            // 文字视图还没建好：先记下，建好时就是新的
            for (i, text) in updates where saved.indices.contains(i) { saved[i] = text }
            if initialText != nil, !saved.isEmpty { initialText = isComposite ? CompositeText.join(saved) : saved[0] }
            return
        }
        if editor.isComposing() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { take(updates) }
            return
        }
        let parts = isComposite ? CompositeText.split(current) : [current]
        guard parts.count == urls.count, saved.count == urls.count else { return }
        var next = parts
        for (i, text) in updates where parts.indices.contains(i) && parts[i] == saved[i] {
            next[i] = text
            saved[i] = text
        }
        guard next != parts else { return }
        let full = isComposite ? CompositeText.join(next) : next[0]
        if let apply = editor.applyReplacement { apply(full) } else { editor.replacementText = full }
    }

    /// 记光标位置的键：一篇用路径；几篇连着的用第一篇路径加篇数。
    private var positionKey: String? {
        guard let first = urls.first else { return nil }
        return isComposite ? "\(first.path)#\(urls.count)" : first.path
    }

    /// 编辑器右上角的计数，点一下换指标；选中文字时显示选中部分（蓝色）。几篇连着时是合计。
    private var counter: some View {
        Button { counterMetric = counterMetric.next } label: {
            Text(counterMetric.text(editor.selectionStats ?? editor.stats))
                .font(.caption.monospacedDigit())
                .foregroundStyle(editor.selectionStats == nil ? Color.secondary : Color.blue)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
        .buttonStyle(.plain)
        .help(isComposite ? "\(urls.count) 篇合计。点一下换统计指标" : "点一下换统计指标")
    }

    private func load() async {
        editor.urls = urls
        editor.isComposite = isComposite
        editor.followLink = { destination, location in follow(destination, at: location) }
        editor.followLinkElsewhere = { destination, location in follow(destination, at: location, inSecondEditor: true) }
        editor.receiveSave = { url, text in receiveSave(url, text) }
        editor.onFocus = { [library, slot] in library.activate(slot) }
        editor.takesFocus = slot == library.activeSlot
        #if os(macOS)
        editor.onOptionScroll = { [library, slot] event in library.editorStates[slot.other]?.followScroll?(event) }
        #endif
        editor.sheetAt = { [urls, editor] location in
            guard urls.count > 1 else { return urls.first }
            let starts = editor.currentText.map { CompositeText.segmentStarts(in: $0()) } ?? editor.segmentStarts
            let i = CompositeText.segmentIndex(at: location, starts: starts)
            return urls.indices.contains(i) ? urls[i] : urls.first
        }
        guard !urls.isEmpty else {
            initialText = SampleText.markdown
            editor.textChanged(SampleText.markdown, immediately: true)
            return
        }
        guard await waitForDownload() else { return }
        do {
            let texts = try urls.map { try CoordinatedText.read($0) }
            let text = CompositeText.join(texts)
            saved = texts
            opened = texts
            initialText = text
            editor.textChanged(text, immediately: true)
            let starts = CompositeText.segmentStarts(in: text)
            if let jump = library.pendingJump, slot == library.activeSlot, let i = urls.firstIndex(of: jump.url), starts.indices.contains(i) {
                editor.jumpToTop = jump.toTop
                editor.pendingJump = NSRange(location: starts[i] + jump.range.location, length: jump.range.length)
                library.pendingJump = nil
            } else if isComposite, let focus, focus != urls.first, let i = urls.firstIndex(of: focus), starts.indices.contains(i) {
                editor.jumpToTop = true
                editor.pendingJump = NSRange(location: starts[i], length: 0)
            } else if text.isEmpty, !isReadOnly, slot == library.activeSlot {
                // 空白的一篇（刚新建的）：光标直接放进去，手机上键盘跟着弹出来，马上能写
                editor.pendingJump = NSRange(location: 0, length: 0)
            }
        } catch {
            loadError = error.localizedDescription
        }
    }

    /// 还在 iCloud 上没下下来的几篇：请求下载，每半秒看一次，下好了才读（读占位文件会在主线程上干等下载，界面就卡住）。
    /// 换了别的文稿（任务取消）返回 false；等了五分钟还没下好就报出来。
    private func waitForDownload() async -> Bool {
        let missing = urls.filter(CloudDownloads.isPlaceholder)
        guard !missing.isEmpty else { return true }
        isDownloading = true
        defer { isDownloading = false }
        for url in missing { try? FileManager.default.startDownloadingUbiquitousItem(at: url) }
        for _ in 0..<600 {
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return false }
            if !missing.contains(where: CloudDownloads.isPlaceholder) { return true }
        }
        loadError = "这篇还没从 iCloud 下载下来。看看网络，过一会儿再点开。"
        return false
    }

    /// 在一串里点了另一篇：跳到它的开头。
    private func jump(to url: URL?) {
        guard isComposite, let url, let i = urls.firstIndex(of: url), editor.segmentStarts.indices.contains(i) else { return }
        editor.jumpToTop = true
        editor.pendingJump = NSRange(location: editor.segmentStarts[i], length: 0)
    }

    private func save(_ text: String) {
        guard !urls.isEmpty, !isReadOnly else { return }
        let parts = isComposite ? CompositeText.split(text) : [text]
        guard parts.count == urls.count else {
            // 分隔行被改坏了（正常改不到）：宁可不存，也不把几篇存乱
            loadError = "几篇之间的分隔被改动了，这次没存。关掉再打开就好。"
            return
        }
        do {
            for i in parts.indices where !saved.indices.contains(i) || parts[i] != saved[i] {
                try CoordinatedText.write(parts[i], to: urls[i])
                if saved.indices.contains(i) { saved[i] = parts[i] }
                library.core.didSave(urls[i], text: parts[i], from: editor)
            }
        } catch {
            loadError = "存不进去：\(error.localizedDescription)"
        }
    }

    private func close(_ text: String, edited: Bool) {
        guard !urls.isEmpty else { return }
        guard isComposite else {
            library.core.didClose(urls[0], text: text, edited: edited, original: opened.first)
            return
        }
        let parts = CompositeText.split(text)
        guard parts.count == urls.count else { return }
        for i in parts.indices where opened.indices.contains(i) {
            library.core.didClose(urls[i], text: parts[i], edited: parts[i] != opened[i], original: opened[i])
        }
    }

    // MARK: 跟着链接走

    /// ⌘ 点击 / 右键「打开链接」/ Dashboard：网址交给系统；文稿之间的链接打开那篇（有 #小标题 就跳到那一节）。
    /// 指的那篇找不到：同名的文稿挪到了别处就自动找回、顺手把链接改对；找不到就问用户要不要重新指定。
    /// inSecondEditor：⌥⌘ 点击，在另一个编辑器里打开（和 Ulysses 一样）。
    private func follow(_ destination: String, at location: Int, inSecondEditor: Bool = false) {
        switch SheetLinks.target(of: destination) {
        case .external(let s):
            if let u = URL(string: s) ?? URL(string: s.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? "") { openURL(u) }
        case .empty:
            return
        case .fragment, .local:
            guard let source = editor.sheetAt?(location) ?? urls.first,
                  let (target, fragment) = SheetLinks.resolve(destination, from: source) else { return }
            if FileManager.default.fileExists(atPath: target.path) {
                go(to: target, fragment: fragment, elsewhere: inSecondEditor)
            } else if let found = library.findMoved(target) {
                if let full = editor.currentText?(), let o = SheetLinks.occurrence(at: location + 1, in: full) {
                    let fixed = SheetLinks.destination(from: source, to: found, heading: fragment)
                    editor.pendingEdit = TextEdit(range: o.destinationRange, replacement: fixed,
                                                  selection: NSRange(location: o.destinationRange.location + (fixed as NSString).length, length: 0))
                }
                go(to: found, fragment: fragment, elsewhere: inSecondEditor)
            } else {
                linkProblem = LinkProblem(name: target.deletingPathExtension().lastPathComponent, location: location)
            }
        }
    }

    private func go(to target: URL, fragment: String?, elsewhere: Bool = false) {
        let t = target.standardizedFileURL
        if !elsewhere, let i = urls.firstIndex(where: { $0.standardizedFileURL == t }), let full = editor.currentText?() {
            // 就在这个编辑器里（这一篇，或连着显示的另一篇）：直接跳
            let starts = CompositeText.segmentStarts(in: full)
            let parts = isComposite ? CompositeText.split(full) : [full]
            guard starts.indices.contains(i), parts.indices.contains(i) else { return }
            let r = fragment.flatMap { SheetLinks.headingRange(for: $0, in: parts[i]) }
            editor.jumpToTop = true
            editor.pendingJump = NSRange(location: starts[i] + (r?.location ?? 0), length: 0)
        } else {
            let r = fragment.flatMap { f in (try? CoordinatedText.read(target)).flatMap { SheetLinks.headingRange(for: f, in: $0) } }
            library.open(target, in: elsewhere ? slot.other : slot, jumpTo: NSRange(location: r?.location ?? 0, length: 0), toTop: true)
        }
    }

    /// 在光标处拆开光标所在的那篇（Ulysses 的 Split）：先存，后半截成新的一篇，和原来的黏着。
    private func split() {
        guard !urls.isEmpty, let full = editor.currentText?() else { return }
        editor.flush?()
        let starts = CompositeText.segmentStarts(in: full)
        let i = CompositeText.segmentIndex(at: editor.caretLocation, starts: starts)
        guard urls.indices.contains(i) else { return }
        library.activate(slot)
        library.split(urls[i], at: editor.caretLocation - starts[i])
    }
}

/// 点的链接指的那篇找不到了：叫什么、链接在哪（重新指定用）。
struct LinkProblem: Identifiable {
    let id = UUID()
    var name: String
    var location: Int
}

/// 编辑器的协调者：接文字存储的改动、重排、防抖存盘、通知统计。Mac 和手机共用。
@MainActor
final class EditorCoordinator: NSObject, @preconcurrency NSTextStorageDelegate {
    private(set) var settings = EditorSettings()
    private(set) var styler = MarkdownStyler(theme: .standard)
    /// 打字机设置交给文字视图（底纹、聚焦、固定滚动）。
    var onSettingsChanged: ((EditorSettings) -> Void)?

    /// 设置变了：换主题、整篇重排（只改属性，不动字、不算编辑）。返回要不要重新布局。
    func apply(_ newSettings: EditorSettings, to storage: NSTextStorage) -> Bool {
        if styler.imageResolver == nil { configureImages() }
        guard newSettings != settings else { return false }
        defer { onSettingsChanged?(newSettings) }
        let themeChanged = EditorTheme(settings: newSettings).fontSize != styler.theme.fontSize
            || newSettings.font != settings.font || newSettings.lineHeight != settings.lineHeight
            || newSettings.paragraphSpacing != settings.paragraphSpacing || newSettings.firstLineIndent != settings.firstLineIndent
            || newSettings.lineWidth != settings.lineWidth || newSettings.zoom != settings.zoom || newSettings.fontSize != settings.fontSize
            || newSettings.palette != settings.palette
        settings = newSettings
        imageFragments.textColor = newSettings.palette.text
        if themeChanged {
            styler = MarkdownStyler(theme: EditorTheme(settings: newSettings))
            configureImages()
            styler.styleAll(storage)
        }
        return themeChanged
    }
    var state: EditorState?
    /// 正在落 AI 的一批改法：这期间淡底不跟着挪（做完整批换成新的）
    var isApplyingBatch = false
    /// 上次做到的 undoRequest
    var undoDone = 0
    var onSave: (String) -> Void
    var onClose: (String, Bool) -> Void = { _, _ in }
    /// 记位置用的键（文件路径）；nil 不记（示例文稿）。
    var positionKey: String?
    var currentSelection: () -> NSRange = { NSRange(location: 0, length: 0) }
    /// 打开以来改过没有（关掉时决定要不要按标题改文件名）。
    private(set) var hasEdits = false
    /// 正在用输入法拼字（有 marked text）时不重排，拼完那一下的改动会再触发一次。
    var isComposing: () -> Bool = { false }
    var currentText: () -> String = { "" }
    private var saveTask: Task<Void, Never>?
    private var dirty = false
    private var isClosed = false
    /// 有还没存的改动（这时别处的改动不覆盖我们，存盘时以这边为准）。
    var isDirty: Bool { dirty }
    /// 正在换成磁盘上的内容：这次改动不算编辑、不存盘。
    var isReplacing = false
    /// 几篇连着显示：分隔行不许改，改动碰到分隔就不让改。
    var isComposite = false

    // MARK: 图片

    /// 有图片的段落、画成格子的表格行换成自己画的版式片段（文字视图建好就挂上）。
    let imageFragments = ImageFragmentProvider()
    /// 图片、表格最宽多少点（文字视图给，跟着窗口 / 屏幕宽度变）。
    var imageMaxWidth: () -> CGFloat = { 600 }
    private var lastImageWidth: CGFloat = 0

    /// 排版器遇到图片时问这里：在哪个文件、显示多大；遇到文稿之间的链接时问：指的那篇还在不在；
    /// 遇到表格时问：多宽、光标在不在里面。
    private func configureImages() {
        styler.tableWidth = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return 600 }
                let width = max(120, self.imageMaxWidth())
                self.lastImageWidth = width
                return width
            }
        }
        styler.isEditing = { [weak self] range in
            MainActor.assumeIsolated {
                guard let sel = self?.currentSelection() else { return false }
                return MarkdownStyler.selection(sel, touches: range)
            }
        }
        // 公式用 SwiftMath 排：句子里的和正文一样大，单独一行的大一点
        styler.mathRenderer = { [weak self] latex, display in
            MainActor.assumeIsolated {
                guard let self else { return nil }
                let size = self.styler.theme.fontSize * (display ? 1.15 : 1.0)
                return MathCache.shared.info(latex: latex, display: display, fontSize: size)
            }
        }
        styler.isBrokenLink = { [weak self] destination, location in
            MainActor.assumeIsolated {
                guard let self, let sheet = self.state?.sheetAt?(location),
                      let (url, _) = SheetLinks.resolve(destination, from: sheet) else { return false }
                return !FileManager.default.fileExists(atPath: url.path)
            }
        }
        styler.imageResolver = { [weak self] src, location in
            MainActor.assumeIsolated {
                guard let self, let sheet = self.state?.sheetAt?(location) else { return nil }
                let path = src.hasPrefix("/") ? src : sheet.deletingLastPathComponent().appendingPathComponent(src).path
                guard let size = ImageCache.shared.pointSize(of: path) else { return nil }
                let width = max(120, self.imageMaxWidth())
                self.lastImageWidth = width
                return (path, MarkdownImages.displaySize(size, maxWidth: width, maxHeight: 520))
            }
        }
    }

    /// 宽度变了（转屏、拉窗口）：有图片或表格的话整篇重排一次，跟着缩放。重排了返回 true。
    @discardableResult
    func refreshImagesIfNeeded(in storage: NSTextStorage) -> Bool {
        let width = max(120, imageMaxWidth())
        guard lastImageWidth > 0, abs(width - lastImageWidth) > 1, storage.string.contains("![") || storage.string.contains("|") else { return false }
        lastImageWidth = width
        styler.styleAll(storage)
        return true
    }

    // MARK: 表格

    private var lastSelection = NSRange(location: 0, length: 0)

    /// 光标挪了：离开的那张表格画回格子、那个公式画回公式，进去的变回文字。换了样子返回 true（文字视图要重设打字用的样子，
    /// 不然刚才那格的「看不见的字」会被当成接下来打字的样子，输入法拼字时就看不见）。
    func selectionMoved(to sel: NSRange, in storage: NSTextStorage) -> Bool {
        let old = lastSelection
        lastSelection = sel
        guard !isComposing() else { return false }
        let tables = styler.refreshTables(storage, at: [old.location, NSMaxRange(old), sel.location, NSMaxRange(sel)])
        let math = styler.refreshMath(storage, from: old, to: sel)
        return tables || math
    }

    func allows(_ range: NSRange) -> Bool {
        !isComposite || CompositeText.canEdit(range, in: currentText())
    }

    init(onSave: @escaping (String) -> Void) {
        self.onSave = onSave
    }

    /// 文字视图的存储只在主线程改，@preconcurrency 让这里按主线程跑（不在主线程会当场报错）。
    func textStorage(
        _ textStorage: NSTextStorage,
        didProcessEditing editedMask: TextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        if !isApplyingBatch { state?.textEdited(editedRange, delta: delta) }
        if isReplacing {
            styler.restyle(textStorage, editedRange: editedRange, batched: false)
            state?.textChanged(textStorage.string)
            return
        }
        hasEdits = true
        if !isComposing() {
            styler.restyle(textStorage, editedRange: editedRange, batched: false)
        }
        scheduleSave()
        state?.textChanged(textStorage.string)
    }

    func scheduleSave() {
        dirty = true
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    func flush() {
        guard dirty else { return }
        dirty = false
        saveTask?.cancel()
        onSave(currentText())
    }

    /// 换成别处改过的内容：只换改了的那段（长文整篇换要重排很久），光标跟着挪。不算这边的编辑、不存盘（别处已经存了）。
    /// 要不要换由编辑器页面判断（这边自上次存盘后没动过的那几篇才换）。换了返回新的光标位置。
    func replace(in storage: NSTextStorage, with text: String, selection: NSRange) -> NSRange? {
        guard let change = TextDiff.change(from: storage.string, to: text) else { return nil }
        DebugLog.write("editor took changes from elsewhere: \(change.range.length) → \((change.replacement as NSString).length) chars at \(change.range.location)")
        isReplacing = true
        storage.replaceCharacters(in: change.range, with: change.replacement)
        isReplacing = false
        return TextDiff.adjust(selection, for: change)
    }

    /// 这个编辑器自己的撤销记录（两个编辑器在一个窗口里时各撤各的；换成别处的内容后清掉，位置都对不上了）。
    let undoManager = UndoManager()

    /// 编辑器要关了：先存，记下光标位置，再告诉文稿库。只做一次（退出 App 时先关过，视图拆掉时不再关）。
    func close() {
        guard !isClosed else { return }
        isClosed = true
        flush()
        if let positionKey { CaretMemory.save(currentSelection().location, for: positionKey) }
        onClose(currentText(), hasEdits)
    }

    /// 新打的字先用正文的样子，排版器随后会改成它该有的样子。
    var typingAttributes: [NSAttributedString.Key: Any] {
        let s = NSMutableAttributedString(string: "x")
        styler.styleAll(s)
        return s.attributes(at: 0, effectiveRange: nil)
    }

    /// 正文栏的最大宽度（不含左右留白），标题的 ## 挂在 gutter 里。
    var columnWidth: CGFloat { styler.theme.columnWidth + styler.theme.gutter }
}

#if os(macOS)
typealias TextStorageEditActions = NSTextStorageEditActions
#else
typealias TextStorageEditActions = NSTextStorage.EditActions
#endif

/// 每篇上次的光标位置，存本机（和 Ulysses 一样回到上次停下的地方）。
enum CaretMemory {
    private static let key = "caretPositions"
    private static let limit = 500

    static func load(for path: String) -> Int? {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: Int])?[path]
    }

    static func save(_ location: Int, for path: String) {
        var d = (UserDefaults.standard.dictionary(forKey: key) as? [String: Int]) ?? [:]
        d[path] = location
        if d.count > limit { d = Dictionary(uniqueKeysWithValues: d.shuffled().prefix(limit).map { ($0.key, $0.value) }) }
        UserDefaults.standard.set(d, forKey: key)
    }
}

enum SampleText {
    static let markdown = """
    # 在 Ithaca 里写作

    这是一篇示例文稿，还没打开文稿库时显示在这里，**不会存盘**。随便打字试试手感。

    ## 标记会变淡

    像 Ulysses 一样，**加粗**、*斜体*、`代码` 两边的符号会变淡，标题的井号挂在左边。

    > 引用是这样的：她说「明天见」。

    - 列表的第一项，写得长一点看看折行会不会对齐到项目符号后面，而不是顶到最左边
    - 第二项
      - 第二层

    1. 有序列表
    2. 第二条

    ----

    中文输入法拼字的时候，排版不会打断你；拼完那一下才重新排。

    ```swift
    let **这里** = "代码块里不解析标记"
    ```
    """
}
