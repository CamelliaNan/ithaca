#if os(macOS)
import AppKit
#endif
import FolioKit
import Foundation
import Observation

/// 弱引用（窗口、编辑器的名单里用：名单不让它们活着）。
struct Weak<T: AnyObject> {
    weak var value: T?
}

/// 整个文稿库，所有窗口共用一份：根文件夹（书签记住）、侧栏的树、关键词和过滤器、外部文件夹、
/// 监视别处的改动、开着的编辑器名单（同一篇开在几处时一处存了别处跟着换）、关掉后按标题改名、搬家后各窗口跟着换路径。
/// 每个窗口自己看哪个组、选了哪篇、两个编辑器各开着什么，在 LibraryModel 里；增删改移由窗口发起，经这里通知所有窗口。
@MainActor
@Observable
final class LibraryCore {
    /// App 里那一份（快捷指令动作用）
    static var shared: LibraryCore?

    var root: URL?
    var tree: [FolderNode] = []
    /// 归档了的项目（里面只读）
    var archivedPaths: [String] = []
    /// 私密组（任何一层）的路径；锁在 privateLock
    var privatePaths: [String] = []
    let privateLock = PrivateLock()
    /// 最外层的组里设置（.folio.json）还没从 iCloud 下下来的：是不是归档了还不知道，下好之前只读（LibraryStore.foldersAwaitingSettings）
    var awaitingPaths: [String] = []
    /// 外部文件夹和打开的文件。外部文件夹和文稿库里的组一样（写 .folio.json、能设项目、分组、排序、关键词……），
    /// 只差三点：已有文件不按标题改名、删除进系统废纸篓、不进「全部 / 近 7 天 / 收藏」。
    let places = ExternalPlaces()
    var externalTrees: [FolderNode] = []
    /// 侧栏「项目」栏的顺序（文稿库根的 .folio.json，按名字）
    var projectOrder: [String] = []
    /// 正从侧栏里拖着哪个组（拖的时候画落点用；放下或拖到别处就清）。
    /// 这三个只有手机 / iPad 的侧栏用（FolderDropDelegate）；Mac 的侧栏是系统的大纲视图（SidebarOutline），落点系统画
    @ObservationIgnored var draggingFolder: URL?
    /// 放下过几次：每放下一次所有行把自己的落点提示清掉（拖得快时起点那一行收不到「离开」，线会留着）
    var dropEpoch = 0
    /// 上次放下的时间：放下之后系统还会回调一次「悬停」，那一下不画提示（不然线留在那）
    @ObservationIgnored var lastDropAt: Date = .distantPast
    var hasFavorites = false
    /// 关键词颜色、每个关键词用了几篇、全库的过滤器（和侧栏的树一起在后台读）。
    var keywordColors: [String: KeywordColor] = [:]
    var keywordUsage: [String: Int] = [:]
    var filters: [FilterRef] = []
    /// 开着的几篇被别处改了（另一台设备、别的程序、git、改名时顺手改了链接）：编辑器看到就重新读。
    var externalChange: (urls: [URL], at: Date)?
    /// 链接被改写过几次（Dashboard 的「链入」据此重算）。
    var linksVersion = 0
    /// 有文稿存了 / 别处改了几次（导出预览据此重排）。
    var saveCount = 0
    /// 存盘 / 关掉一篇时通知外面（组目标据此重算、记写作历史）。
    @ObservationIgnored var onSheetSaved: ((URL) -> Void)?
    @ObservationIgnored var onSheetClosed: ((URL) -> Void)?
    /// 这次在外部文件夹里新建的文稿：关掉时可以按标题改名（别的外部文件不动）。
    @ObservationIgnored private var createdThisSession: Set<URL> = []
    /// 启动时就出的错（还没有窗口）：第一个窗口出来时报。
    @ObservationIgnored var startupError: String?
    /// 还没有窗口时要做的（快捷指令「打开文稿」冷启动、调试的 -FolioOpenSheet）：第一个窗口出来时做。
    @ObservationIgnored var pendingLaunch: LaunchAction?
    /// 冷启动时从主屏快捷操作来的链接，等第一个窗口出来再做
    @ObservationIgnored var pendingLinks: [URL] = []
    /// 小组件那份数据（WidgetPublisher）：攒着的那次、组目标进度（GoalModel 给）
    @ObservationIgnored var widgetTask: Task<Void, Never>?
    /// Spotlight 索引（SpotlightIndex）攒着的那次
    @ObservationIgnored var spotlightTask: Task<Void, Never>?
    @ObservationIgnored var groupGoal: (URL) -> (progress: GroupGoalProgress, metric: SheetGoal.Metric, daily: Bool)? = { _ in nil }

    private static let bookmarkKey = "libraryRootBookmark"

    /// 在私密组里（锁着没锁着都算）
    func isPrivate(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return privatePaths.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// 在私密组里而且现在锁着：界面上不显示、不给外面读
    func isHidden(_ url: URL) -> Bool { isPrivate(url) && !privateLock.isUnlocked }

    func setPrivate(_ url: URL, _ on: Bool) {
        guard let store = store(for: url) else { return }
        try? store.setPrivate(on, for: url)
        reloadTree()
        for w in allWindows { w.reloadSheets() }
    }

    /// 锁上了：各窗口退出私密组、关掉开着的私密文稿
    private func privateLocked() {
        for w in allWindows { w.leavePrivate() }
    }

    init() {
        privateLock.onLock = { [weak self] in self?.privateLocked() }
        #if os(macOS)
        // 退出 App 时编辑器不会被拆掉：先当作都关掉一次，开着的那几篇才会按标题改名、链接跟着改
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeAllEditors() }
        }
        #endif
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        // 调试：-FolioExportPDF <输入.md> <输出> 导一份就退出（自测导出）；-FolioExportStyle 书稿 选样式，-FolioExportFormat docx 换格式
        if let i = args.firstIndex(of: "-FolioExportPDF"), i + 2 < args.count {
            let (input, output) = (URL(fileURLWithPath: args[i + 1]), URL(fileURLWithPath: args[i + 2]))
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                do {
                    func value(_ flag: String) -> String? {
                        guard let k = args.firstIndex(of: flag), k + 1 < args.count else { return nil }
                        return args[k + 1]
                    }
                    let style = value("-FolioExportStyle").flatMap { name in ExportStyle.builtIn.first { $0.name == name } } ?? .standard
                    let format = value("-FolioExportFormat").flatMap(ExportFormat.init(rawValue:)) ?? .pdf
                    let file = try await ExportService.file(format, urls: [input], title: input.deletingPathExtension().lastPathComponent, style: style, library: self)
                    try file.write(to: output)
                    DebugLog.write("export ok: \(file.files.map { "\($0.count) files" } ?? "\(file.data.count) bytes")")
                } catch {
                    DebugLog.write("export pdf failed: \(error)")
                }
                exit(0)
            }
        }
        // 调试：-FolioSpotlightQuery <词> 直接查系统搜索的索引（标题 / 正文各查一次），结果写进调试日志（查正文搜不到用）
        if let i = args.firstIndex(of: "-FolioSpotlightQuery"), i + 1 < args.count {
            SpotlightIndexer.debugQuery(args[i + 1])
        }
        // 调试：-FolioExternalFolder <路径> 挂一个外部文件夹
        if let i = args.firstIndex(of: "-FolioExternalFolder"), i + 1 < args.count {
            places.addFolder(URL(fileURLWithPath: args[i + 1], isDirectory: true))
        }
        // 调试：启动参数 -FolioLibraryPath <路径> 直接打开（模拟器 / 自测用）
        if let path = UserDefaults.standard.string(forKey: "FolioLibraryPath") {
            if let message = open(root: URL(fileURLWithPath: path, isDirectory: true), remember: false) { startupError = message }
            // 调试：-FolioOpenSheet <路径> 启动后直接打开这一篇
            if let i = args.firstIndex(of: "-FolioOpenSheet"), i + 1 < args.count {
                pendingLaunch = .sheet(URL(fileURLWithPath: args[i + 1]))
            }
            return
        }
        #endif
        restoreRoot()
        if root == nil { reloadTree(); startWatching() }
    }

    var store: LibraryStore? { root.map(LibraryStore.init(root:)) }

    /// 这篇在 Folio 自己的文稿库里吗（「全部 / 近 7 天 / 收藏」、最近打开、小组件只算这里的）。
    func isInLibrary(_ url: URL) -> Bool {
        guard let root else { return false }
        return url.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/")
    }

    /// 这个地址归哪份 .folio.json 体系管：文稿库里的是文稿库那份；外部文件夹里的（含挂进来那一层自己）是以挂载点为根的一份；
    /// 单独「打开文件」的不归谁管（nil：只能读写正文）。
    func store(for url: URL) -> LibraryStore? {
        if isInLibrary(url) { return store }
        return mount(containing: url).map(LibraryStore.init(root:))
    }

    /// 文稿库或某个外部文件夹里的（能写 .folio.json）。
    func isManaged(_ url: URL) -> Bool { store(for: url) != nil }

    /// 这个地址在哪个外部文件夹里（含挂载点自己）。
    func mount(containing url: URL) -> URL? {
        let p = url.standardizedFileURL.path
        return places.folders.first { let m = $0.standardizedFileURL.path; return p == m || p.hasPrefix(m + "/") }
    }

    /// 组目标按这几个根各算各的（GoalModel）：文稿库 + 外部文件夹
    var goalRoots: [URL] { (root.map { [$0] } ?? []) + places.folders }

    /// 文稿库 + 每个外部文件夹各一份（全库改关键词、找过滤器时都要过一遍）。
    var allStores: [LibraryStore] { (store.map { [$0] } ?? []) + places.folders.map(LibraryStore.init(root:)) }

    func meta(for url: URL) -> SheetMeta {
        SheetMeta(store(for: url)?.sheetMeta(url) ?? [:])
    }

    /// 一篇文稿在侧栏里属于哪一项。
    func sidebarItem(containing url: URL) -> SidebarItem {
        let folder = url.deletingLastPathComponent()
        if isInLibrary(url) { return .folder(folder) }
        if places.folders.contains(where: { url.standardizedFileURL.path.hasPrefix($0.standardizedFileURL.path + "/") }) { return .external(folder) }
        return .openFiles
    }

    /// 某篇所在的组，相对文稿库根（搜索结果里显示）。
    func relativeFolder(of url: URL) -> String {
        guard let root else { return "" }
        let base = root.standardizedFileURL.pathComponents
        let parts = url.deletingLastPathComponent().standardizedFileURL.pathComponents
        return parts.starts(with: base) ? parts.dropFirst(base.count).joined(separator: " › ") : url.deletingLastPathComponent().lastPathComponent
    }

    /// 链接指的那篇不在了：文稿库里只有一篇同名的（挪到了别的组）就是它。
    func findMoved(_ missing: URL) -> URL? {
        guard let root else { return nil }
        let name = missing.lastPathComponent.lowercased()
        let hits = LinkIndex.sheets(in: root).filter { $0.lastPathComponent.lowercased() == name }
        return hits.count == 1 ? hits[0] : nil
    }

    // MARK: - 窗口

    @ObservationIgnored private var windows: [Weak<LibraryModel>] = []
    /// 最近用的那个窗口（报错、新窗口照着它开）。
    @ObservationIgnored weak var activeWindow: LibraryModel?
    var allWindows: [LibraryModel] { windows.compactMap(\.value) }

    func register(_ window: LibraryModel) {
        windows.removeAll { $0.value == nil || $0.value === window }
        windows.append(Weak(value: window))
        if activeWindow == nil { activeWindow = window }
    }

    func unregister(_ window: LibraryModel) {
        windows.removeAll { $0.value == nil || $0.value === window }
        if activeWindow === window { activeWindow = allWindows.last }
        // 窗口关了，它开着的那几篇可能已经没有别处开着了
        DispatchQueue.main.async { [weak self] in self?.processPendingCloses() }
    }

    /// 新窗口 / 新标签页从哪个窗口开出来、开在哪：新窗口出来时取走。
    struct WindowSetup {
        var sidebar: SidebarItem?
        var selection: Set<URL>
        var asTab: Bool
        weak var source: LibraryModel?
    }
    @ObservationIgnored var pendingWindowSetup: WindowSetup?

    /// 没有具体窗口可报的错：报给最近用的那个窗口。
    func report(_ message: String) {
        if let w = activeWindow ?? allWindows.first { w.errorMessage = message } else { startupError = message }
    }

    // MARK: - 开着的编辑器

    @ObservationIgnored private var editors: [Weak<EditorState>] = []

    func register(editor: EditorState) {
        editors.removeAll { $0.value == nil || $0.value === editor }
        editors.append(Weak(value: editor))
    }

    func unregister(editor: EditorState) {
        editors.removeAll { $0.value == nil || $0.value === editor }
    }

    private var liveEditors: [EditorState] { editors.compactMap(\.value) }

    /// 开着这篇的编辑器（MCP 来的改法进它：淡底、一步撤销）
    func editor(showing url: URL) -> EditorState? {
        let target = url.standardizedFileURL
        return liveEditors.first { $0.urls.contains { $0.standardizedFileURL == target } }
    }

    /// 所有编辑器马上存盘（合并、拆分、改名、移动之前：免得丢字，也免得别的篇里的链接改完又被旧内容盖回去）。
    func flushEditors() {
        for e in liveEditors { e.flush?() }
    }

    /// 退出 App：都当作关掉（存盘、记光标），再把该改名的马上改了（这时等不到下一轮）。
    func closeAllEditors() {
        for e in liveEditors { e.close?() }
        discardBlankSheets(terminating: true)
        processPendingCloses(terminating: true)
    }

    /// 这篇在哪个窗口的编辑器里开着（看窗口记的，不看视图：视图拆了又建的那一下也算开着）。
    func isOpen(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return allWindows.contains { w in w.panes.contains { p in p.urls.contains { $0.standardizedFileURL.path == path } } }
    }

    /// 编辑器存了一篇：记下存完的样子（监视器据此认出是自己写的），通知组目标，刷新各窗口列表里这一行，
    /// 别的开着同一篇的编辑器马上换成这份。
    func didSave(_ url: URL, text: String, from source: EditorState?) {
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { blankNew[url.standardizedFileURL] = nil }
        stamps[url.standardizedFileURL.path] = FileStamp(url)
        onSheetSaved?(url)
        saveCount += 1
        for w in allWindows { w.sheetSaved(url, text: text) }
        let path = url.standardizedFileURL.path
        for e in liveEditors where e !== source && e.urls.contains(where: { $0.standardizedFileURL.path == path }) {
            e.receiveSave?(url, text)
        }
    }

    /// 源码编辑器存了一个网页：记下存完的样子（监视器不当成别处的改动），列表里那一行（标题、摘要）过一会儿跟着刷新
    func pageSaved(_ url: URL) {
        stamps[url.standardizedFileURL.path] = FileStamp(url)
        ContentCache.shared.invalidate([url])
        saveCount += 1
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    /// Folio 在编辑器之外写了这几篇（folio:// 链接）：记下写完的样子（监视器不再当成别处的改动），
    /// 开着它们的编辑器换上新内容，组目标、列表、搜索、导出预览跟着更新。
    func wroteFiles(_ urls: [URL]) {
        for url in urls {
            stamps[url.standardizedFileURL.path] = FileStamp(url)
            onSheetSaved?(url)
        }
        ContentCache.shared.invalidate(urls)
        saveCount += 1
        noteChanged(urls)
        refresh()
    }

    // MARK: - 关掉后按标题改名

    /// 改过、关掉了、但别处还开着的：等哪都不开着了再改名（不然别处存盘会在旧路径上再建一篇）。
    private struct PendingClose {
        var text: String
        var original: String?
    }
    @ObservationIgnored private var pendingCloses: [URL: PendingClose] = [:]

    /// 编辑器关掉一篇：改过的话，等这一轮界面更新完（换成同一篇的另一个编辑器、两边交换时它还开着），再按标题改文件名。
    func didClose(_ url: URL, text: String, edited: Bool, original: String? = nil) {
        let url = resolveMoved(url).standardizedFileURL
        if blankNew[url] != nil {
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // 新建了没写字就离开：等这一轮界面更新完、哪都不开着了，直接删掉（不改名、不算一次写作）
                pendingCloses[url] = nil
                DispatchQueue.main.async { [weak self] in self?.discardBlankSheets() }
                return
            }
            blankNew[url] = nil
        }
        if edited { onSheetClosed?(url) }
        if var p = pendingCloses[url] {
            p.text = text
            pendingCloses[url] = p
        } else if edited {
            pendingCloses[url] = PendingClose(text: text, original: original)
        } else {
            return
        }
        DispatchQueue.main.async { [weak self] in self?.processPendingCloses() }
    }

    private func processPendingCloses(terminating: Bool = false) {
        for (url, p) in pendingCloses where terminating || !isOpen(url) {
            pendingCloses[url] = nil
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            renameToTitle(url, p)
        }
    }

    /// 文件名跟着第一行走。外部文件夹里只改这次新建的那些，已有的文件不动（那可能是别人的仓库里的 README）。
    private func renameToTitle(_ url: URL, _ p: PendingClose) {
        let title = SheetPreview(text: p.text).title
        do {
            let created = createdThisSession.first { $0.standardizedFileURL == url }
            guard isInLibrary(url) || created != nil, let store = store(for: url) else { return }
            let new = try store.renameSheetToTitle(url, title: title)
            if let created, new != created {
                createdThisSession.remove(created)
                createdThisSession.insert(new)
            }
            if new != url {
                moved(url, to: new)
                refreshSheets()
            }
            // 小标题改了名：链到那一节的链接跟着改（只认按位置对得上的，结构大改就不猜）
            if let original = p.original {
                let renames = SheetLinks.headingRenames(from: original, to: p.text)
                if !renames.isEmpty { store.retargetHeadings(of: new, renames: renames) }
            }
        } catch {
            report(error.localizedDescription)
        }
    }

    func noteCreated(_ url: URL) { createdThisSession.insert(url) }

    // MARK: - 新建了没写字就离开的

    /// 这次新建、还没写过字的（一个字没写就离开的直接删，不进废纸篓）。
    /// 值是新建那一刻的关键词、附注、收藏、目标：离开时变了，说明用户动过，不删。写过字（存过不是空白的内容）就拿掉。
    @ObservationIgnored private var blankNew: [URL: SheetMeta] = [:]

    func noteBlankNew(_ url: URL) { blankNew[url.standardizedFileURL] = meta(for: url) }

    private func discardBlankSheets(terminating: Bool = false) {
        var discarded = false
        for (url, snapshot) in blankNew where terminating || !isOpen(url) {
            blankNew[url] = nil
            guard FileManager.default.fileExists(atPath: url.path), meta(for: url) == snapshot else { continue }
            do {
                let removed = try store(for: url)?.discardBlankSheet(url) ?? LibraryStore.removeBlankFile(url)
                if removed {
                    createdThisSession = createdThisSession.filter { $0.standardizedFileURL != url }
                    discarded = true
                    DebugLog.write("discarded blank new sheet")
                }
            } catch {
                report(error.localizedDescription)
            }
        }
        if discarded && !terminating { refresh() }
    }

    // MARK: - 搬家

    /// 这次搬过家的（旧路径 → 新路径）：编辑器晚一步报「关掉了旧路径那篇」时，认得出是哪篇。
    @ObservationIgnored private var moves: [(old: URL, new: URL)] = []

    /// 一篇文稿或一个组搬了家（改名、移到别的组、组改名）：各窗口跟着换路径。
    func moved(_ old: URL, to new: URL) {
        guard old.standardizedFileURL != new.standardizedFileURL else { return }
        moves.append((old, new))
        if moves.count > 200 { moves.removeFirst(moves.count - 200) }
        pendingCloses = Dictionary(pendingCloses.map { (SheetMoves.remap($0.key, from: old, to: new).standardizedFileURL, $0.value) }) { a, _ in a }
        createdThisSession = Set(createdThisSession.map { SheetMoves.remap($0, from: old, to: new) })
        blankNew = Dictionary(blankNew.map { (SheetMoves.remap($0.key, from: old, to: new).standardizedFileURL, $0.value) }) { a, _ in a }
        for w in allWindows { w.remap(old, to: new) }
    }

    private func resolveMoved(_ url: URL) -> URL {
        var url = url
        for m in moves { url = SheetMoves.remap(url, from: m.old, to: m.new) }
        return url
    }

    // MARK: - 刷新

    /// 文稿库变了（增删改移）：重读侧栏的树，所有窗口重读列表、重算编辑器里显示哪几篇（黏合变了）。
    func refresh() {
        reloadTree()
        refreshSheets()
    }

    func refreshSheets() {
        for w in allWindows {
            w.reloadSheets()
            w.updateEditorTargets()
            // 设定篇是记在各篇附注里的（AI 设定）：附注变了面板跟着重读
            w.ai.reloadRoles()
        }
    }

    // MARK: - 根文件夹

    /// 打开文稿库。打不开返回原因。
    /// remember：记成「上次打开的文稿库」（调试的 -FolioLibraryPath 不记，不然下次正常打开进的是测试库）
    @discardableResult
    func open(root url: URL, remember: Bool = true) -> String? {
        let accessing = url.startAccessingSecurityScopedResource()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            if accessing { url.stopAccessingSecurityScopedResource() }
            return "找不到文稿库：\(url.path)。可能被移走或改名了，请重新选一次。"
        }
        guard accessing || FileManager.default.isReadableFile(atPath: url.path) else {
            return "打不开这个文件夹"
        }
        flushEditors()
        root?.stopAccessingSecurityScopedResource()
        root = url
        if remember { saveBookmark(url) }
        // 收件箱总在（和 Ulysses 一样）。放到后台建：iCloud 里还没下载的 .folio.json 读起来要等下载，等在主线程上界面就卡住（手机上第一次打开时尤其明显）
        Task.detached(priority: .userInitiated) { [weak self] in
            _ = try? LibraryStore(root: url).inbox()
            await self?.refresh()
        }
        downloadFromCloud(url)
        reloadTree()
        startWatching()
        watchLinkRewrites()
        // 链接索引先在后台读一遍：之后改名时找「谁链到了它」就快了
        Task.detached(priority: .utility) { LinkIndex.shared.warm(url) }
        for w in allWindows { w.libraryOpened() }
        drainSharedQueue()
        publishQuickActions()
        return nil
    }

    // MARK: - iCloud 下载

    /// 从 iCloud 下载到这台设备的进度（侧栏和列表顶上显示「正在从 iCloud 下载」和进度条）。
    var cloudProgress = CloudDownloads.Progress.none
    var cloudPending: Int { cloudProgress.pending }
    @ObservationIgnored private var downloadTask: Task<Void, Never>?

    /// 打开文稿库时把还只是占位的文件都请求下载，每隔几秒看一次还剩多少，下好一批就重读侧栏和列表，全下好了停。
    /// 列表、侧栏读的时候不等没下好的（CloudDownloads.localOnly），所以一打开就有，下好一批补一批。
    private func downloadFromCloud(_ root: URL) {
        downloadTask?.cancel()
        downloadTask = Task { [weak self] in
            var last = -1
            for _ in 0..<1200 {   // 最多一小时
                let progress = await Task.detached(priority: .utility) { CloudDownloads.requestAll(under: root) }.value
                guard let self, !Task.isCancelled, self.root?.standardizedFileURL == root.standardizedFileURL else { return }
                if progress != self.cloudProgress { self.cloudProgress = progress }
                if last < 0 { DebugLog.write("cloud downloads: \(progress.pending) of \(progress.total) pending, dataless flag reliable: \(String(describing: CloudDownloads.datalessFlagReliable))") }
                if last >= 0 && progress.pending != last {
                    DebugLog.write("cloud downloads: \(progress.pending) of \(progress.total) left")
                    self.refresh()
                }
                if progress.pending == 0 { return }
                last = progress.pending
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    // MARK: - 分享扩展

    /// 分组列表记进共享的钥匙串：分享扩展选「放进哪个组」用（归档了的项目不列）。
    private func publishGroups() {
        #if os(iOS)
        guard let root else { return }
        func walk(_ nodes: [FolderNode]) -> [String] {
            nodes.filter { $0.project?.archived != true }.flatMap { [FolioURL.identifier(of: $0.url, in: root)] + walk($0.children ?? []) }
        }
        SharedItems.set(strings: walk(tree), for: SharedItems.groups)
        #endif
    }

    /// 分享扩展进不了文稿库时排着队的：放进文稿库（打开文稿库时、回到前台时）。
    func drainSharedQueue() {
        #if os(iOS)
        guard let root, let container = AppGroup.container, !ShareQueue.pending(in: container).isEmpty else { return }
        let created = ShareQueue.drain(into: LibraryStore(root: root), from: container)
        DebugLog.write("share queue drained: \(created.map(\.lastPathComponent))")
        if !created.isEmpty { wroteFiles(created) }
        #endif
    }

    private func saveBookmark(_ url: URL) {
        #if os(macOS)
        let options: URL.BookmarkCreationOptions = [.withSecurityScope]
        #else
        let options: URL.BookmarkCreationOptions = [.minimalBookmark]
        #endif
        if let data = try? url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
        }
        #if os(iOS)
        // 分享扩展拿这个直接写进文稿库（完整书签，不是 minimal 的）
        if let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            SharedItems.set(data, for: SharedItems.libraryBookmark)
        }
        #endif
    }

    private func restoreRoot() {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return }
        #if os(macOS)
        let options: URL.BookmarkResolutionOptions = [.withSecurityScope]
        #else
        let options: URL.BookmarkResolutionOptions = []
        #endif
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: options, relativeTo: nil, bookmarkDataIsStale: &stale) else { return }
        if let message = open(root: url) { startupError = message }
    }

    // MARK: - 侧栏的树

    /// 扫库都在后台做，扫完一次性换上；后发起的扫描作废先前还没回来的。
    @ObservationIgnored private var treeGeneration = 0

    func reloadTree() {
        treeGeneration += 1
        let generation = treeGeneration
        let started = Date()
        let root = self.root
        let externals = places.folders
        Task.detached(priority: .userInitiated) {
            // 还没从 iCloud 下好的 .folio.json 先当空的，不等（下好一批会再来一遍）
            let (nodes, ext, colors, usage, filters, awaiting, privates, projectOrder) = CloudDownloads.$localOnly.withValue(true) {
                let store = root.map(LibraryStore.init(root:))
                // 最外层的组带上项目设置（侧栏分区、图标颜色、归档只读）
                let nodes = (root.map { Self.node(for: $0).children ?? [] } ?? []).map { n in
                    var n = n
                    n.project = store?.project(of: n.url)
                    return n
                }
                // 外部文件夹：挂进来那一层能设项目（记在它自己的 .folio.json），里面的组能设私密
                let extStores = externals.map(LibraryStore.init(root:))
                let ext = zip(externals, extStores).map { url, s in
                    var n = Self.node(for: url)
                    n.project = s.project(of: url)
                    n.isExternal = true
                    return Self.markExternal(n)
                }
                let colors = store?.keywordColors() ?? [:]
                let usage = store?.keywordUsage() ?? [:]
                let filters = ((store?.allFilters() ?? []) + extStores.flatMap { $0.allFilters() }).map { FilterRef(folder: $0.folder, filter: $0.filter) }
                let awaiting = (store?.foldersAwaitingSettings() ?? []).map { $0.standardizedFileURL.path }
                let privates = ((store?.privateFolders() ?? []) + extStores.flatMap { $0.privateFolders() }).map { $0.standardizedFileURL.path }
                return (Self.markPrivate(nodes, privates), Self.markPrivate(ext, privates), colors, usage, filters, awaiting, privates, store?.projectOrder() ?? [])
            }
            await MainActor.run {
                guard generation == self.treeGeneration else { return }
                if self.tree.isEmpty { DebugLog.write("tree loaded in \(Int(Date().timeIntervalSince(started) * 1000)) ms") }
                if privates != self.privatePaths { self.privatePaths = privates }
                self.tree = nodes
                self.archivedPaths = (nodes + ext).filter { $0.project?.archived == true }.map { $0.url.standardizedFileURL.path }
                if awaiting != self.awaitingPaths { self.awaitingPaths = awaiting }
                self.publishGroups()
                self.externalTrees = ext
                self.projectOrder = projectOrder
                self.keywordColors = colors
                self.keywordUsage = usage
                self.filters = filters.sorted { pinyinOrder($0.filter.name, $1.filter.name) }
                self.publishWidgetSnapshot()
                self.updateSpotlight()
            }
        }
    }

    /// 标了私密的组：节点带上标记（侧栏画锁、锁着时不展开）
    private nonisolated static func markPrivate(_ nodes: [FolderNode], _ privates: [String]) -> [FolderNode] {
        nodes.map { n in
            var n = n
            n.isPrivate = privates.contains(n.url.standardizedFileURL.path)
            if let c = n.children { n.children = markPrivate(c, privates) }
            return n
        }
    }

    /// 侧栏「项目」栏的组：文稿库的和外部文件夹的混在一起，按 projectOrder 排，没列的接在后面
    var projectNodes: [FolderNode] {
        let all = (tree + externalTrees).filter { $0.project != nil && $0.project?.archived != true }
        let listed = projectOrder.compactMap { name in all.first { $0.name == name } }
        return listed + all.filter { n in !listed.contains { $0.url == n.url } }
    }

    /// 侧栏里一个组在哪个栏目（拖动排序只在同一栏目里）
    enum SidebarSection { case projects, notes, archived, external }

    func section(of node: FolderNode) -> SidebarSection {
        if let p = node.project { return p.archived ? .archived : .projects }
        return node.isExternal ? .external : .notes
    }

    /// 外部文件夹里的每一层都标上（侧栏的 tag 用 .external，退回上一级时认得出边界）
    private nonisolated static func markExternal(_ node: FolderNode) -> FolderNode {
        var n = node
        n.isExternal = true
        if let c = n.children { n.children = c.map(markExternal) }
        return n
    }

    private nonisolated static func node(for url: URL) -> FolderNode {
        let c = try? LibraryScanner.contents(of: url)
        let children = (c?.folders ?? []).map(node(for:))
        return FolderNode(url: url, name: url.lastPathComponent, sheetCount: c?.sheets.count ?? 0, children: children.isEmpty ? nil : children)
    }

    // MARK: - 外部文件夹

    func addExternalFolder(_ url: URL) {
        places.addFolder(url)
        startWatching()
        reloadTree()
    }

    func removeExternalFolder(_ url: URL) {
        places.removeFolder(url)
        startWatching()
        for w in allWindows {
            if case .external(let f) = w.sidebar, f.path.hasPrefix(url.path) { w.sidebar = root == nil ? nil : .all }
        }
        reloadTree()
    }

    // MARK: - 别处的改动

    @ObservationIgnored private var watcher: FileWatcher?
    /// 上次见到的每个文件的大小和修改时间（打开时扫一遍，自己存盘后也记一笔）。
    /// 监视器收到的事件和它一样就不是改动：自己存的、自动备份时 APFS 克隆（系统会把源文件也报一遍）、Spotlight 之类。
    @ObservationIgnored private var stamps: [String: FileStamp] = [:]
    @ObservationIgnored private var stampScan: Task<Void, Never>?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?

    func startWatching() {
        if watcher == nil { watcher = FileWatcher { [weak self] urls in self?.filesChanged(urls) } }
        let folders = (root.map { [$0] } ?? []) + places.folders
        watcher?.watch(folders)
        stampScan?.cancel()
        stampScan = Task { [weak self] in
            let scanned = await Task.detached(priority: .utility) { FileStamp.scan(folders) }.value
            guard !Task.isCancelled else { return }
            // 扫的时候收到过事件的，以事件那时看到的为准
            self?.stamps.merge(scanned) { seen, _ in seen }
        }
    }

    private func filesChanged(_ urls: [URL]) {
        let changed = urls.filter { url in
            let name = url.lastPathComponent
            if name == ".DS_Store" || name.hasPrefix(".~") { return false }
            let key = url.standardizedFileURL.path
            let now = FileStamp(url)
            defer { stamps[key] = now }
            // 没了的总算改动
            if let now, stamps[key] == now { return false }
            return true
        }
        guard !changed.isEmpty else { return }
        DebugLog.write("watch changed: \(changed.map(\.lastPathComponent))")
        // 别的设备同步过来的改动也要算进组目标
        for url in changed where url.pathExtension.lowercased() == "md" { onSheetSaved?(url) }
        saveCount += 1
        noteChanged(changed)
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    /// 这几篇在磁盘上变了：开着它们的编辑器去重读。
    private func noteChanged(_ urls: [URL]) {
        let paths = Set(urls.map(\.standardizedFileURL.path))
        let open = liveEditors.flatMap(\.urls).filter { paths.contains($0.standardizedFileURL.path) }
        if !open.isEmpty { externalChange = (open, Date()) }
    }

    // MARK: - 链接

    @ObservationIgnored private var linkObserver: NSObjectProtocol?

    /// 改名、移动时顺手改了别的篇里的链接：开着的编辑器重读那几篇，搜索缓存作废，Dashboard 的「链入」重算。
    private func watchLinkRewrites() {
        guard linkObserver == nil else { return }
        linkObserver = NotificationCenter.default.addObserver(forName: LibraryStore.referencesRewritten, object: nil, queue: .main) { [weak self] note in
            let urls = note.userInfo?["urls"] as? [URL] ?? []
            MainActor.assumeIsolated { self?.referencesRewritten(urls) }
        }
    }

    private func referencesRewritten(_ urls: [URL]) {
        ContentCache.shared.invalidate(urls)
        noteChanged(urls)
        linksVersion += 1
    }
}
