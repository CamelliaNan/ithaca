#if os(macOS)
import AppKit
#endif
import FolioKit
import SwiftUI
import Foundation
import Observation

/// 侧栏里选中的东西。
enum SidebarItem: Hashable, Sendable {
    case all, recent, favorites, trash
    case folder(URL)
    /// 外部文件夹（或它里面的子文件夹）
    case external(URL)
    /// 单独打开的文件
    case openFiles
    /// 用了某个关键词的所有文稿（关键词管理里点进去）
    case keyword(String)
    /// 过滤器：所在的组、id、名字
    case filter(URL, String, String)

    var title: String {
        switch self {
        case .all: "全部"
        case .recent: "近 7 天"
        case .favorites: "收藏"
        case .trash: "废纸篓"
        case .folder(let url), .external(let url): url.lastPathComponent
        case .openFiles: "打开文件"
        case .keyword(let k): "关键词：\(k)"
        case .filter(_, _, let name): name
        }
    }
}

/// 侧栏里的一个文件夹（Ulysses 的项目 / 分组）。
struct FolderNode: Identifiable, Hashable, Sendable {
    var url: URL
    var name: String
    var sheetCount: Int
    var children: [FolderNode]?
    /// 文稿库最外层的组设成了项目（侧栏分「项目」「笔记」「归档」）
    var project: ProjectInfo?
    /// 私密组：侧栏带锁，锁着时不展开、不列文稿
    var isPrivate = false
    /// 在外部文件夹里（含挂进来那一层自己）：侧栏 tag 用 .external，挂载点不能改名、不能扔废纸篓
    var isExternal = false
    var id: URL { url }
    /// 侧栏里对应的项
    var sidebarItem: SidebarItem { isExternal ? .external(url) : .folder(url) }
}

/// 侧栏里的一个过滤器（和它所在的组）。
struct FilterRef: Identifiable, Hashable, Sendable {
    var folder: URL
    var filter: SheetFilter
    var id: String { filter.id }
    var sidebarItem: SidebarItem { .filter(folder, filter.id, filter.name) }
}

/// 正在编辑的过滤器：在哪个组里，改哪一个（nil 是新建）。
struct FilterDraft: Identifiable {
    var folder: URL
    var filter: SheetFilter?
    var id: String { filter?.id ?? "new-" + folder.path }
}

/// 要给哪几篇加 / 去关键词。
struct KeywordTarget: Identifiable {
    var urls: [URL]
    var id: String { urls.map(\.path).joined(separator: "|") }
}

/// 黏着的一串里这篇在哪：列表左边画一条竖线连起来。
enum GluePosition: Sendable { case first, middle, last }

/// 文稿列表里的一行。
struct SheetItem: Identifiable, Sendable {
    var url: URL
    var preview: SheetPreview
    var modified: Date
    var created: Date = .distantPast
    var meta: SheetMeta
    /// 设了单篇目标的：进度（列表里画个小圈，Ulysses §2.4）
    var goal: (fraction: Double, state: TextStatistics.GoalState)?
    var glue: GluePosition?
    /// 还在 iCloud 上没下载下来：标题先用文件名，摘要写「正在从 iCloud 下载」
    var inCloud = false
    /// 同一个文件夹里同名的另一版（汇报.md ↔ 汇报.html），列表里标出来、右键能跳过去
    var twin: URL?
    var id: URL { url }
}

/// 窗口里的两个编辑器：主编辑器和第二编辑器（⌥⌘3）。
enum EditorSlot: Int, Hashable, Sendable {
    case primary, secondary
    var other: EditorSlot { self == .primary ? .secondary : .primary }
}

/// 在改源码的网页：哪个文件、开在哪一边
struct PageSource: Equatable {
    var url: URL
    var slot: EditorSlot
}

/// 只看网页时那一边的网页：能不能后退 / 前进、现在显示的是哪个地址
struct PageNavigation: Equatable {
    var canGoBack = false
    var canGoForward = false
    var current: URL?
}

/// PDF 翻到第几页、一共几页
struct PDFPosition: Equatable {
    var page: Int
    var count: Int
}

/// 要网页后退（-1）/ 前进（+1）：serial 加一就走一步
struct PageNavigationRequest: Equatable {
    var serial = 0
    var step = 0
}

/// 一个编辑器开着什么：列表里选的、显示的几篇（黏着的话是整串）、光标放到哪篇开头。
struct EditorPane: Equatable {
    var selection: Set<URL> = []
    var urls: [URL] = []
    var focus: URL?
}

/// 一个窗口眼前的文稿库：侧栏选了哪项、列表里有哪些、两个编辑器各开着哪篇、弹出了什么、浏览历史。
/// 文稿库本身（根文件夹、树、监视器、开着的编辑器名单）所有窗口共用，在 LibraryCore；这里的增删改移经它做，做完它通知所有窗口。
@MainActor
@Observable
final class LibraryModel {
    let core: LibraryCore
    /// AI 面板（跟着活动编辑器里那篇；对话按篇存）
    let ai = AIPanelModel()

    init(core: LibraryCore) {
        self.core = core
    }

    /// ⌥⌘A / 选区浮条：打开右栏切到 AI，焦点给输入框
    func showAIPanel() {
        UserDefaults.standard.set(true, forKey: "showDashboard")
        UserDefaults.standard.set("ai", forKey: "inspectorTab")
        ai.focusRequest += 1
    }

    /// 窗口出来了：登记，照着开它的那个窗口（或上次）摆好，读列表。
    func attach() {
        guard !isAttached else { return }
        isAttached = true
        core.register(self)
        if let setup = core.pendingWindowSetup {
            core.pendingWindowSetup = nil
            pendingTabSource = setup.asTab ? setup.source : nil
            sidebar = setup.sidebar
            if !setup.selection.isEmpty { selection = setup.selection }
        } else if core.root != nil {
            sidebar = .all
        } else if !core.places.folders.isEmpty {
            reloadSheets()
        }
        if let message = core.startupError {
            core.startupError = nil
            errorMessage = message
        }
        if let action = core.pendingLaunch {
            core.pendingLaunch = nil
            show(action)
        }
        let links = core.pendingLinks
        core.pendingLinks = []
        for url in links { core.handle(url, in: self) }
        #if os(macOS)
        mergeIntoTab()
        #endif
        #if DEBUG
        AIScriptRunner.startIfRequested(library: self)
        #endif
    }

    func detach() {
        isAttached = false
        core.unregister(self)
    }

    @ObservationIgnored private var isAttached = false
    /// 新标签页：并到这个窗口的标签里（Mac）。
    @ObservationIgnored var pendingTabSource: LibraryModel?
    #if os(macOS)
    /// 这个窗口（标签页并进来、新窗口照着它开时用）。
    @ObservationIgnored weak var window: NSWindow? {
        didSet { if !tabTitle.isEmpty { window?.tab.title = tabTitle } }
    }
    /// 标签页上显示的：活动编辑器里那篇的标题（窗口标题还是组名）。
    @ObservationIgnored var tabTitle = "" {
        didSet { if tabTitle != oldValue, !tabTitle.isEmpty { window?.tab.title = tabTitle } }
    }
    #endif

    // MARK: - 共用的文稿库

    var root: URL? { core.root }
    /// 侧栏用的树：私密组锁着时不露子组和篇数
    var tree: [FolderNode] { core.privateLock.isUnlocked ? core.tree : Self.hidingPrivate(core.tree) }

    private static func hidingPrivate(_ nodes: [FolderNode]) -> [FolderNode] {
        nodes.map { n in
            var n = n
            if n.isPrivate { n.children = nil; n.sheetCount = 0 } else if let c = n.children { n.children = hidingPrivate(c) }
            return n
        }
    }

    /// 侧栏选的组是私密的而且锁着
    var isViewingLockedPrivate: Bool {
        if case .folder(let f) = sidebar { return core.isHidden(f) }
        return false
    }

    /// 私密组锁上了：退出它、关掉开着的私密文稿、选区里的去掉
    func leavePrivate() {
        if case .folder(let f) = sidebar, core.isPrivate(f) { sidebar = .all }
        selection = selection.filter { !core.isPrivate($0) }
        for i in panes.indices where panes[i].urls.contains(where: { core.isPrivate($0) }) {
            panes[i] = EditorPane()
        }
        reloadSheets()
    }
    var places: ExternalPlaces { core.places }
    var externalTrees: [FolderNode] { core.externalTrees }
    var hasFavorites: Bool { core.hasFavorites }
    var keywordColors: [String: KeywordColor] { core.keywordColors }
    var keywordUsage: [String: Int] { core.keywordUsage }
    var filters: [FilterRef] { core.filters }
    var externalChange: (urls: [URL], at: Date)? { core.externalChange }
    var linksVersion: Int { core.linksVersion }
    var store: LibraryStore? { core.store }
    /// 这个地址归哪份 .folio.json 体系管（文稿库 / 某个外部文件夹）；「打开文件」的不归谁管
    func store(for url: URL) -> LibraryStore? { core.store(for: url) }
    /// 眼前这个组归哪份管（没选组时是文稿库）
    var currentStore: LibraryStore? { currentFolder.flatMap(store(for:)) ?? store }
    func isInLibrary(_ url: URL) -> Bool { core.isInLibrary(url) }
    func isManaged(_ url: URL) -> Bool { core.isManaged(url) }
    func findMoved(_ missing: URL) -> URL? { core.findMoved(missing) }
    func relativeFolder(of url: URL) -> String { core.relativeFolder(of: url) }
    func sidebarItem(containing url: URL) -> SidebarItem { core.sidebarItem(containing: url) }

    // MARK: - 这个窗口

    var sidebar: SidebarItem? {
        didSet {
            guard sidebar != oldValue, !isRemapping else { return }
            selection = []
            reloadSheets()
        }
    }
    @ObservationIgnored private var isRemapping = false

    var sheets: [SheetItem] = []
    var trashItems: [TrashItem] = []
    var isLoading = false
    /// 等用户确认要合并的几篇。
    var mergeCandidate: Set<URL>?
    var isKeywordManagerPresented = false
    var editingFilter: FilterDraft?
    var assigningKeywords: KeywordTarget?
    /// 正在选什么（文件选择器）：文稿库位置 / 外部文件夹 / 打开文件 / 要导入的项目 zip / 要导入的文稿（可以选几个）。
    enum ImportMode { case root, externalFolder, file, projectZip, sheets }
    var importing: ImportMode? {
        didSet { if let importing { lastImporting = importing } }
    }
    /// 最近一次在选什么：选好时系统先把 isPresented 设成 false（importing 跟着清掉）再回调，回调里靠它知道选的是什么
    /// （手机上选了文稿库没反应就是这个原因）。
    @ObservationIgnored var lastImporting: ImportMode?
    var errorMessage: String?
    /// 正在改名的分组（弹出改名框）。
    var renamingFolder: URL?
    /// 侧栏里展开了的组（Mac 的大纲视图、手机的 List 都按它展开）。
    var expandedFolders: Set<URL> = []
    /// 正在看哪个组的「目标与统计」、备份窗开着没有（每个窗口自己弹）。
    var showingGoals: GoalModel.ShownFolder?
    var isBackupsPresented = false

    func toggleExpanded(_ url: URL) {
        if expandedFolders.contains(url) { expandedFolders.remove(url) } else { expandedFolders.insert(url) }
    }

    // MARK: - 两个编辑器

    /// 主编辑器、第二编辑器各开着什么。第二编辑器关着时它是空的。
    var panes = [EditorPane(), EditorPane()]
    var showsSecondEditor = false
    /// 工具栏「刷新」点了一下：开着的网页重新读文件（HTMLPageView 看着它）
    var pageReloadRequest = 0
    /// 在改源码的那个网页、开在哪一边（Mac：左边源码、右边网页）。换了一篇就回到只看
    var pageSource: PageSource?
    /// 只看网页时（Mac）：每一边的网页能不能后退 / 前进、现在在哪（网页报上来，工具栏和 ⌘[ ⌘] 看它）
    var pageNavigation: [EditorSlot: PageNavigation] = [:]
    /// 每一边的 PDF 翻到第几页（PDF 报上来，工具栏显示）
    var pdfPosition: [EditorSlot: PDFPosition] = [:]
    /// 要那一边的网页后退 / 前进一步（加一次就走一步）
    var pageNavigationRequest: [EditorSlot: PageNavigationRequest] = [:]
    /// 只看网页时的缩放（⌘+ / ⌘- / ⌘0）：所有网页一个大小，记住
    var pageZoom: Double = UserDefaults.standard.object(forKey: "pageZoom") as? Double ?? 1 {
        didSet { UserDefaults.standard.set(pageZoom, forKey: "pageZoom") }
    }
    /// 活动的那个编辑器（光标在里面）：列表里点的开在它里面，Dashboard、导出、拆分跟着它。
    var activeSlot: EditorSlot = .primary
    /// 两个编辑器各自的状态（编辑器页面建好时放进来）。
    var editorStates: [EditorSlot: EditorState] = [:]
    static let maxEditorSheets = 50

    /// 列表里选中的：活动的那个编辑器的。
    var selection: Set<URL> {
        get { panes[activeSlot.rawValue].selection }
        set { setSelection(newValue, in: activeSlot) }
    }

    /// 活动的编辑器里显示哪几篇：选了一篇就是它（黏着的话是整串），多选就是选的几篇（最多 50 篇，和 Ulysses 一样）。
    var editorURLs: [URL] { panes[activeSlot.rawValue].urls }
    var activeEditor: EditorState? { editorStates[activeSlot] }

    /// 活动的编辑器里打开的那篇：只选了一篇时。
    var openSheet: URL? { selection.count == 1 ? selection.first : nil }

    func setSelection(_ new: Set<URL>, in slot: EditorSlot) {
        let i = slot.rawValue
        let old = panes[i].selection
        if new != old { panes[i].selection = new }
        if slot == activeSlot, new.count == 1, let s = new.first, s != old.first || old.count != 1 { recordVisit(s) }
        updateEditorTarget(slot)
    }

    /// 光标进了这个编辑器：它成了活动的。
    func activate(_ slot: EditorSlot) {
        guard slot == .primary || showsSecondEditor, activeSlot != slot else { return }
        activeSlot = slot
    }

    func toggleSecondEditor() {
        if showsSecondEditor { closeSecondEditor() } else { openInSecondEditor(panes[EditorSlot.primary.rawValue].selection) }
    }

    /// 在第二编辑器里打开（没开就开出来），它成了活动的。
    /// 一篇文稿和它的网页版并排：文稿在左（主编辑器），网页在右（第二编辑器）。手机上没有第二编辑器，就直接跳到另一版
    func showSideBySide(_ url: URL) {
        guard let twin = HTMLPages.twin(of: url) else { return }
        let (sheet, page) = HTMLPages.isPage(url) ? (twin, url) : (url, twin)
        #if os(macOS)
        setSelection([sheet], in: .primary)
        openInSecondEditor([page])
        activeSlot = .primary   // 光标留在文稿那边（AI 面板、仪表盘跟着它）
        #else
        reveal(twin, jumpTo: nil)
        #endif
    }

    func openInSecondEditor(_ urls: Set<URL>) {
        showsSecondEditor = true
        setSelection(urls, in: .secondary)
        activeSlot = .secondary
    }

    func closeSecondEditor() {
        guard showsSecondEditor else { return }
        core.flushEditors()
        activeSlot = .primary
        showsSecondEditor = false
        setSelection([], in: .secondary)
    }

    /// 光标挪到另一个编辑器。
    func focusOtherEditor() {
        guard showsSecondEditor else { return }
        activeSlot = activeSlot.other
        editorStates[activeSlot]?.focus?()
    }

    /// 两边交换（活动的还是原来那篇）。
    func swapEditors() {
        guard showsSecondEditor else { return }
        core.flushEditors()
        panes.swapAt(0, 1)
        activeSlot = activeSlot.other
    }

    /// 菜单「在光标处拆开」：活动的编辑器拆。
    func requestSplit() {
        activeEditor?.splitRequest += 1
    }

    func updateEditorTargets() {
        updateEditorTarget(.primary)
        updateEditorTarget(.secondary)
    }

    func updateEditorTarget(_ slot: EditorSlot) {
        let i = slot.rawValue
        let sel = panes[i].selection
        var urls: [URL] = []
        var focus: URL?
        if sel.count > 1 {
            let ordered = ordered(sel, fallback: panes[i].urls)
            if ordered.count <= Self.maxEditorSheets { urls = ordered }
            focus = urls.first
        } else if let one = sel.first {
            urls = store(for: one)?.cluster(containing: one) ?? [one]
            focus = one
        }
        // 网页只能一篇单独看（HTMLPageView）；和文稿一起多选时，编辑器里只连着显示那几篇文稿
        if urls.count > 1 { urls.removeAll(where: ViewOnlyFiles.isViewOnly) }
        if urls != panes[i].urls { panes[i].urls = urls }
        if focus != panes[i].focus { panes[i].focus = focus }
        if let source = pageSource, source.slot == slot, urls != [source.url] { pageSource = nil }
    }

    // MARK: - 改网页源码（Mac）

    /// 活动的那一边开着 PDF（就一个）
    var activePDF: URL? {
        let urls = panes[activeSlot.rawValue].urls
        return urls.count == 1 && PDFFiles.isPDF(urls[0]) ? urls[0] : nil
    }

    /// 活动的那一边开着网页（就一个）
    var activePage: URL? {
        let urls = panes[activeSlot.rawValue].urls
        return urls.count == 1 && HTMLPages.isPage(urls[0]) ? urls[0] : nil
    }

    /// 这一边的这个网页在改源码
    func showsSource(_ url: URL, in slot: EditorSlot) -> Bool { pageSource == PageSource(url: url, slot: slot) }

    /// 活动的那一边：只看 ↔ 改源码（工具栏「源码」、⌥⌘U）。点链接走开了（不在这个文件上）不能改
    func toggleSource() {
        guard let page = activePage else { return }
        if showsSource(page, in: activeSlot) { pageSource = nil; return }
        guard !pageBrowsedAway else { return }
        pageSource = PageSource(url: page, slot: activeSlot)
    }

    // MARK: - 只看网页像浏览器（Mac）

    /// 活动的那一边只看着网页（不在改源码）
    private var viewingPage: Bool { activePage.map { !showsSource($0, in: activeSlot) } ?? false }

    /// 在网页里点链接走开了：现在显示的不是这个文件
    var pageBrowsedAway: Bool {
        guard let page = activePage, let current = pageNavigation[activeSlot]?.current else { return false }
        return !(current.isFileURL && current.standardizedFileURL.path == page.standardizedFileURL.path)
    }

    /// 网页里能后退 / 前进一步（⌘[ ⌘] 先走网页里的，走到头再照旧跳文稿）
    func pageCanStep(_ step: Int) -> Bool {
        guard viewingPage, let nav = pageNavigation[activeSlot] else { return false }
        return step < 0 ? nav.canGoBack : nav.canGoForward
    }

    func pageStep(_ step: Int) {
        var request = pageNavigationRequest[activeSlot] ?? PageNavigationRequest()
        request.serial += 1
        request.step = step
        pageNavigationRequest[activeSlot] = request
    }

    /// 只看网页、看 PDF 时 ⌘+ / ⌘- / ⌘0 缩放它（改源码、看文稿时还是编辑器的字号）
    var zoomsPage: Bool { viewingPage || activePDF != nil }

    static let pageZoomSteps: [Double] = [0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3]

    /// 放大（+1）、缩小（-1）、回到 100%（0）
    func zoomPage(_ direction: Int) {
        let steps = Self.pageZoomSteps
        if direction == 0 { pageZoom = 1 }
        else if direction > 0 { pageZoom = steps.first { $0 > pageZoom + 0.001 } ?? steps[steps.count - 1] }
        else { pageZoom = steps.last { $0 < pageZoom - 0.001 } ?? steps[0] }
    }

    /// 网页能读到哪：文稿库、外部文件夹里的能读整个库 / 外部文件夹（旁边的图片样式、链到别的网页都行）；单独打开的只拿得到这一个文件
    func pageReadAccess(for url: URL) -> URL {
        store(for: url)?.root ?? url
    }

    /// 多选的几篇按列表顺序；有的不在眼前的列表里（第二编辑器开着别的组的）就照它原来的顺序。
    private func ordered(_ sel: Set<URL>, fallback: [URL]) -> [URL] {
        let inList = selectedInOrder(sel)
        guard inList.count < sel.count else { return inList }
        let kept = fallback.filter(sel.contains)
        return kept + sel.subtracting(kept).sorted { $0.path < $1.path }
    }

    /// 这篇在这个窗口的哪个编辑器里开着。
    func shows(_ url: URL) -> Bool {
        panes.contains { $0.urls.contains(url) }
    }

    // MARK: - 别的窗口 / 文稿库通知过来的

    /// 文稿库换了位置：回到「全部」。
    func libraryOpened() {
        if sidebar == .all { reloadSheets() } else { sidebar = .all }
    }

    /// 一篇存了：列表里这一行的标题和摘要跟着变。
    func sheetSaved(_ url: URL, text: String) {
        guard let i = sheets.firstIndex(where: { $0.url == url }) else { return }
        sheets[i].preview = SheetPreview(text: String(text.prefix(2000)))
        sheets[i].modified = Date()
        if let g = sheets[i].meta.goal {
            let stats = TextStatistics(markdown: text)
            sheets[i].goal = (stats.progress(toward: g), stats.goalState(g))
        }
    }

    /// 文稿 / 组搬了家：选中的、编辑器里的、侧栏选的、历史里的都换成新路径（编辑器会按新路径重新打开）。
    func remap(_ old: URL, to new: URL) {
        let f = { (u: URL) in SheetMoves.remap(u, from: old, to: new) }
        isRemapping = true
        defer { isRemapping = false }
        switch sidebar {
        case .folder(let u): if f(u) != u { sidebar = .folder(f(u)) }
        case .external(let u): if f(u) != u { sidebar = .external(f(u)) }
        case .filter(let u, let id, let name): if f(u) != u { sidebar = .filter(f(u), id, name) }
        default: break
        }
        for slot in [EditorSlot.primary, .secondary] {
            let p = panes[slot.rawValue]
            let sel = Set(p.selection.map(f))
            let urls = p.urls.map(f)
            guard sel != p.selection || urls != p.urls else { continue }
            panes[slot.rawValue].urls = urls
            panes[slot.rawValue].focus = p.focus.map(f)
            panes[slot.rawValue].selection = sel
            updateEditorTarget(slot)
        }
        history = history.map(f)
        expandedFolders = Set(expandedFolders.map(f))
        if let r = renamingFolder { renamingFolder = f(r) }
    }

    /// 列表重读完：编辑器里开着的篇已经不在了的（别处删了、扔进了废纸篓）就关掉。
    private func dropMissing() {
        for slot in [EditorSlot.primary, .secondary] {
            let sel = panes[slot.rawValue].selection
            let kept = sel.filter { FileManager.default.fileExists(atPath: $0.path) }
            if kept.count != sel.count { setSelection(kept, in: slot) }
        }
    }

    var currentFolder: URL? {
        switch sidebar {
        case .folder(let url), .external(let url): url
        default: nil
        }
    }

    var isExternalContext: Bool {
        if case .external = sidebar { return true }
        return false
    }

    /// 当前组的子分组（iPhone / iPad 上列在文稿列表顶上，一层层往里点）。
    var subfolders: [FolderNode] {
        guard let folder = currentFolder else { return [] }
        func find(_ nodes: [FolderNode]) -> FolderNode? {
            for n in nodes {
                if n.url == folder { return n }
                if let hit = find(n.children ?? []) { return hit }
            }
            return nil
        }
        return find(tree + externalTrees)?.children ?? []
    }

    /// 上一级：当前组的父组（到文稿库根为止）。
    var parentFolder: URL? {
        guard let folder = currentFolder else { return nil }
        let parent = folder.deletingLastPathComponent()
        if case .external = sidebar {
            // 外部文件夹：退到它挂进来的那一层为止
            return places.folders.contains { parent.standardizedFileURL.path.hasPrefix($0.standardizedFileURL.path) } ? parent : nil
        }
        guard let root else { return nil }
        return parent.standardizedFileURL.path == root.standardizedFileURL.path ? nil : parent
    }

    /// 上一级对应的侧栏项（文稿库里的组 / 外部文件夹）。
    var parentItem: SidebarItem? {
        guard let p = parentFolder else { return nil }
        return isExternalContext ? .external(p) : .folder(p)
    }

    /// 组（文稿库里的、外部文件夹里的）有排序方式（存在 .folio.json）；「全部」这类没有。
    var sortMode: SortMode? {
        guard let f = currentFolder, let store = store(for: f) else { return nil }
        return store.sortMode(of: f)
    }
    /// .folio.json 还没从 iCloud 下好时不让拖动排序：眼前的顺序是没读到用户的手动顺序时排的，拖一下会盖掉原来的
    var canReorder: Bool {
        guard sortMode?.allowsReordering ?? false, let folder = currentFolder else { return false }
        return !CloudDownloads.isPlaceholder(folder.appendingPathComponent(".folio.json"))
    }

    // MARK: - 导出

    var exportFile: ExportFile?
    var isExporting = false
    /// 手机 / iPad 上的导出预览（Mac 是单独的窗口）
    var previewTarget: ExportTarget?

    func export(_ urls: [URL], as format: ExportFormat, title: String, style: ExportStyle, author: String) {
        guard !urls.isEmpty else { return }
        core.flushEditors()
        Task {
            do {
                exportFile = try await ExportService.file(format, urls: urls, title: title, style: style, author: author, library: core)
                isExporting = true
            } catch {
                errorMessage = "导出没成功：\(error.localizedDescription)"
            }
        }
    }

    func copy(_ urls: [URL], as format: CopyFormat) {
        core.flushEditors()
        do {
            try ExportService.copy(format, urls: urls, library: core)
        } catch {
            errorMessage = "复制没成功：\(error.localizedDescription)"
        }
    }

    /// 菜单里的导出预览、快速导出导什么：活动的编辑器里那几篇，没开着就是列表里选的。
    var exportTarget: ExportTarget? {
        let urls = editorURLs.isEmpty ? selectedInOrder(selection) : editorURLs
        guard let first = urls.first else { return nil }
        let title = urls.count > 1 ? (sidebar?.title ?? first.deletingPathExtension().lastPathComponent) : first.deletingPathExtension().lastPathComponent
        return ExportTarget(urls: urls, title: title)
    }

    /// 列表里选中的几篇，按列表顺序。
    func selectedInOrder(_ urls: Set<URL>) -> [URL] {
        sheets.map(\.url).filter(urls.contains)
    }

    // MARK: - 搜索 / 跳转

    var isQuickOpenPresented = false
    /// 眼前这个组所在项目的「模板」组里的文稿（「从模板新建」列的；随列表一起读）
    var templates: [URL] = []
    /// 正在新建 / 改的项目（弹出项目面板）
    var editingProject: ProjectDraft?
    /// 快速打开一出来就填上这些字（folio://search）。
    @ObservationIgnored var quickOpenQuery: String?
    /// 这次快速打开只在眼前这个组里找（⌥⌘O，Ulysses §3.7）
    @ObservationIgnored var quickOpenInGroup = false
    /// 打开后要跳去的位置（搜索结果、链接点进来时）。toTop：那一行放到屏幕顶上（链接跳到某一节）。
    var pendingJump: (url: URL, range: NSRange, toTop: Bool)?

    /// 快速打开搜的范围：文稿库 + 外部文件夹 + 打开的文件。
    /// 搜索范围（快速打开、AI「加几篇」、MCP）：文稿库 + 外部文件夹 + 打开的文件；私密组里的不搜（锁没锁都不搜）
    nonisolated static func searchScope(root: URL?, externals: [URL], files: [URL]) -> [URL] {
        let hidden = root.map { LibraryStore(root: $0).privateFolders().map { $0.standardizedFileURL.path + "/" } } ?? []
        let inside = (root.map { LibraryIndex.entries(in: $0).map(\.url) } ?? [])
            .filter { u in !hidden.contains { u.standardizedFileURL.path.hasPrefix($0) } }
        return inside + externals.flatMap { LibraryIndex.entries(in: $0).map(\.url) } + files.filter { !ViewOnlyFiles.isViewOnly($0) }
    }

    /// 打开某一篇（在活动的编辑器里）：侧栏切到它所在的组，选中它；range 不为空就跳过去。
    func reveal(_ url: URL, jumpTo range: NSRange?, toTop: Bool = false) {
        // 私密组锁着：先验证，过了再开
        if core.isHidden(url) {
            Task { if await core.privateLock.unlock() { self.reveal(url, jumpTo: range, toTop: toTop) } }
            return
        }
        pendingJump = range.map { (url, $0, toTop) }
        let item = sidebarItem(containing: url)
        if sidebar != item { sidebar = item }
        selection = [url]
    }

    /// 在指定的编辑器里打开某一篇（第二编辑器没开就开出来）：⌥⌘ 点击链接。
    func open(_ url: URL, in slot: EditorSlot, jumpTo range: NSRange?, toTop: Bool = false) {
        if slot == .secondary, !showsSecondEditor {
            showsSecondEditor = true
        }
        activeSlot = slot
        reveal(url, jumpTo: range, toTop: toTop)
    }

    // MARK: - 新窗口 / 新标签页

    /// 下一个开出来的窗口照着这个窗口摆：同一个组，选中这几篇（空的就不选）。
    func prepareNewWindow(selecting urls: Set<URL> = [], asTab: Bool = false) {
        core.flushEditors()
        core.pendingWindowSetup = .init(sidebar: urls.isEmpty ? sidebar : (urls.count == 1 ? sidebarItem(containing: urls.first!) : sidebar),
                                        selection: urls, asTab: asTab, source: self)
    }

    // MARK: - 翻篇 / 历史

    /// 列表里的上一篇 / 下一篇（⌥⌘↑ / ⌥⌘↓）。
    func selectAdjacent(_ offset: Int) {
        guard !sheets.isEmpty else { return }
        let i = openSheet.flatMap { s in sheets.firstIndex { $0.url == s } } ?? (offset > 0 ? -1 : sheets.count)
        let j = i + offset
        guard sheets.indices.contains(j) else { return }
        selection = [sheets[j].url]
    }

    /// 浏览历史（⌘[ / ⌘]）。
    @ObservationIgnored private var history: [URL] = []
    private var historyIndex = -1
    @ObservationIgnored private var navigatingHistory = false

    private func recordVisit(_ url: URL) {
        guard !navigatingHistory else { return }
        if historyIndex >= 0, history.indices.contains(historyIndex), history[historyIndex] == url { return }
        history = Array(history.prefix(historyIndex + 1)) + [url]
        if history.count > 100 { history.removeFirst(history.count - 100) }
        historyIndex = history.count - 1
        core.noteVisited(url)
    }

    var canGoBack: Bool { pageCanStep(-1) || historyIndex > 0 }
    var canGoForward: Bool { pageCanStep(1) || historyIndex < history.count - 1 }

    /// 网页里点过链接的先在网页里退，退到头了再跳回上一篇文稿
    func goBack() { if pageCanStep(-1) { pageStep(-1) } else { navigateHistory(-1) } }
    func goForward() { if pageCanStep(1) { pageStep(1) } else { navigateHistory(1) } }

    private func navigateHistory(_ step: Int) {
        let j = historyIndex + step
        guard history.indices.contains(j) else { return }
        let url = history[j]
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        historyIndex = j
        navigatingHistory = true
        defer { navigatingHistory = false }
        // 跳到那篇所在的组
        sidebar = sidebarItem(containing: url)
        selection = [url]
    }

    // MARK: - 根文件夹

    func open(root url: URL) {
        if let message = core.open(root: url) {
            errorMessage = message
            importing = nil
        }
    }

    // MARK: - 读

    /// 扫库都在后台做，扫完一次性换上；后发起的扫描作废先前还没回来的。
    @ObservationIgnored private var sheetsGeneration = 0

    func reloadSheets() {
        sheetsGeneration += 1
        let generation = sheetsGeneration
        let sidebar = self.sidebar
        let root = self.root
        let files = places.files
        let externals = places.folders
        // 私密组锁着：列表空着（上面盖的是 PrivateLockedView）
        if isViewingLockedPrivate {
            sheets = []
            trashItems = []
            isLoading = false
            return
        }
        isLoading = true
        let started = Date()
        Task.detached(priority: .userInitiated) {
            // 还没从 iCloud 下好的先只列文件名，不等下载（「全部」以前要等全库下完才出来）
            let (loaded, templates) = CloudDownloads.$localOnly.withValue(true) {
                (Self.load(sidebar, root: root, files: files, externals: externals), Self.templates(for: sidebar, root: root, externals: externals))
            }
            await MainActor.run {
                guard generation == self.sheetsGeneration else { return }
                if self.sheets.isEmpty { DebugLog.write("list loaded in \(Int(Date().timeIntervalSince(started) * 1000)) ms: \(loaded.sheets.count) sheets") }
                self.sheets = loaded.sheets
                if templates != self.templates { self.templates = templates }
                self.trashItems = loaded.trash
                if let f = loaded.hasFavorites, f != self.core.hasFavorites { self.core.hasFavorites = f }
                self.dropMissing()
                self.isLoading = false
            }
        }
    }

    /// 全库的文稿，归档了的项目、项目「模板」组里的不算（「全部」「近 7 天」「收藏」「关键词」里不出现）。
    nonisolated static func activeEntries(_ root: URL) -> [SheetEntry] {
        let hidden = LibraryStore(root: root).foldersOutsideGlobalLists().map { $0.standardizedFileURL.path + "/" }
        let all = LibraryIndex.entries(in: root)
        guard !hidden.isEmpty else { return all }
        return all.filter { e in !hidden.contains { e.url.standardizedFileURL.path.hasPrefix($0) } }
    }

    private nonisolated static func load(_ sidebar: SidebarItem?, root: URL?, files: [URL], externals: [URL]) -> (sheets: [SheetItem], trash: [TrashItem], hasFavorites: Bool?) {
        let entries: [SheetEntry]
        var hasFavorites: Bool?
        switch sidebar {
        case .none:
            entries = []
        case .trash:
            // 文稿库的废纸篓 + 各外部文件夹退回来的（系统不给进废纸篓时）
            guard let root else { return ([], [], nil) }
            let trash = ([root] + externals).flatMap { LibraryStore(root: $0).trashedItems() }.sorted { $0.trashedAt > $1.trashedAt }
            return ([], trash, nil)
        case .folder(let folder), .external(let folder):
            // 黏合记在组自己的 .folio.json 里，文稿库和外部文件夹一样读；这一层的网页（.html，只看不改）接在文稿后面
            let list = LibraryIndex.entries(inFolder: folder)
            return (Self.items(list, clusters: LibraryStore(root: folder).glueClusters(in: folder)) + Self.items(ViewOnlyFiles.entries(inFolder: folder), clusters: []), [], nil)
        case .openFiles:
            entries = LibraryIndex.entries(forFiles: files)
        case .keyword(let k):
            guard let root else { return ([], [], nil) }
            entries = activeEntries(root).filter { $0.meta.keywords.contains(k) }
        case .filter(let folder, let id, _):
            guard let filter = LibraryStore(root: folder).filters(in: folder).first(where: { $0.id == id }) else { return ([], [], nil) }
            entries = FilterRunner.run(filter, under: folder) { ContentCache.shared.text(of: $0) }
        case .all, .recent, .favorites:
            guard let root else { return ([], [], nil) }
            let all = activeEntries(root)
            hasFavorites = all.contains { $0.meta.favorite }
            entries = sidebar == .recent ? LibraryIndex.recent(all, days: 7)
                : sidebar == .favorites ? LibraryIndex.favorites(all) : all
        }
        return (items(entries, clusters: []), [], hasFavorites)
    }

    /// 列表行；在一个组里时标出黏着的（和上下相邻的同在一串才连线）。
    private nonisolated static func items(_ entries: [SheetEntry], clusters: [[String]]) -> [SheetItem] {
        let names = entries.map(\.url.lastPathComponent)
        func together(_ a: Int, _ b: Int) -> Bool {
            guard names.indices.contains(a), names.indices.contains(b) else { return false }
            return clusters.contains { $0.contains(names[a]) && $0.contains(names[b]) }
        }
        return entries.enumerated().map { i, e in
            let up = together(i - 1, i), down = together(i, i + 1)
            let glue: GluePosition? = up && down ? .middle : down ? .first : up ? .last : nil
            if e.inCloudOnly {
                return SheetItem(url: e.url, preview: SheetPreview(text: e.url.deletingPathExtension().lastPathComponent),
                                 modified: e.modified, created: e.created, meta: e.meta, glue: glue, inCloud: true)
            }
            // 网页：标题用 <title>，摘要是正文的字（头里的样式往往很长，多读一些）
            if HTMLPages.isPage(e.url) {
                return SheetItem(url: e.url, preview: HTMLPages.preview(of: readPrefix(e.url, bytes: 65536), fallbackTitle: e.url.deletingPathExtension().lastPathComponent),
                                 modified: e.modified, created: e.created, meta: e.meta, twin: HTMLPages.twin(of: e.url))
            }
            // PDF：标题用文件名，摘要是页数和第一页开头的字
            if PDFFiles.isPDF(e.url) {
                return SheetItem(url: e.url, preview: PDFFiles.preview(of: e.url), modified: e.modified, created: e.created, meta: e.meta)
            }
            var goal: (Double, TextStatistics.GoalState)?
            if let g = e.meta.goal, let text = ContentCache.shared.text(of: e.url) {
                let stats = TextStatistics(markdown: text)
                goal = (stats.progress(toward: g), stats.goalState(g))
            }
            return SheetItem(url: e.url, preview: SheetPreview(text: readPrefix(e.url)), modified: e.modified, created: e.created,
                             meta: e.meta, goal: goal, glue: glue, twin: HTMLPages.twin(of: e.url))
        }
    }

    /// 列表只要标题和摘要：读开头一小段，大文件不整篇读。
    nonisolated static func readPrefix(_ url: URL, bytes: Int = 4096) -> String {
        guard let h = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? h.close() }
        let data = (try? h.read(upToCount: bytes)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - 黏合 / 合并 / 拆分

    func glue(_ urls: Set<URL>) {
        guard let first = urls.first, let store = store(for: first), writable(urls) else { return }
        core.flushEditors()
        perform {
            try store.glue(selectedInOrder(urls))
            core.refresh()
        }
    }

    func unglue(_ urls: Set<URL>) {
        guard let first = urls.first, let store = store(for: first), writable(urls) else { return }
        core.flushEditors()
        perform {
            try store.unglue(Array(urls))
            core.refresh()
        }
    }

    /// 选中的几篇（同一组里、归 .folio.json 管的）是否能黏。
    func canGlue(_ urls: Set<URL>) -> Bool {
        urls.count >= 2 && urls.allSatisfy(isManaged) && Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL }).count == 1
    }

    func isGlued(_ url: URL) -> Bool {
        sheets.first { $0.url == url }?.glue != nil
    }

    func merge(_ urls: Set<URL>) {
        guard let first = urls.first, let store = store(for: first), writable(urls) else { return }
        core.flushEditors()
        perform {
            let merged = try store.merge(selectedInOrder(urls))
            core.refresh()
            selection = [merged]
        }
    }

    /// 在 offset 处拆开（编辑器调用：已经存好盘了）。拆完选中新的那篇。
    func split(_ url: URL, at offset: Int) {
        guard let store = store(for: url), writable([url]) else { return }
        core.flushEditors()
        perform {
            guard let new = try store.split(url, at: offset) else { return }
            core.refresh()
            selection = [new]
        }
    }

    // MARK: - 新建

    func newSheet(material: Bool = false) {
        if let folder = currentFolder, !writable([folder]) { return }
        guard let store = currentStore, sidebar != .openFiles else { return }
        perform {
            let folder = try currentFolder ?? store.inbox()
            let url = try store.createSheet(in: folder)
            // 外部文件夹里：只有这次新建的才在关掉时按标题改名
            if isExternalContext { core.noteCreated(url) }
            // 在「关键词：x」里新建的，带上这个关键词，不然新的那篇不在眼前的列表里
            if case .keyword(let k) = sidebar { try store.addKeywords([k], to: [url]) }
            // 素材文稿（Ulysses ⌃⌥⌘N）：不参与导出和统计
            if material { try store.updateSheetMeta(url) { $0["material"] = true } }
            core.refresh()
            core.noteBlankNew(url)
            selection = [url]
        }
    }

    // MARK: - 外部文件夹 / 打开文件

    func addExternalFolder(_ url: URL) {
        core.addExternalFolder(url)
        sidebar = .external(url)
    }

    func removeExternalFolder(_ url: URL) {
        core.removeExternalFolder(url)
    }

    func openFile(_ url: URL) {
        places.addFile(url)
        sidebar = .openFiles
        reloadSheets()
        selection = [url]
    }

    func newFolder(in parent: URL? = nil) {
        guard let target = parent ?? currentFolder ?? root, let store = store(for: target), writable([target]) else { return }
        perform {
            let url = try store.createFolder(in: target, name: "新分组")
            core.reloadTree()
            sidebar = sidebarItem(forFolder: url)
            renamingFolder = url
        }
    }

    /// 一个组在侧栏里对应的项：外部文件夹里的是 .external
    func sidebarItem(forFolder url: URL) -> SidebarItem {
        core.mount(containing: url) == nil ? .folder(url) : .external(url)
    }

    // MARK: - 改

    func renameFolder(_ url: URL, to name: String) {
        // 外部文件夹挂进来那一层不改名（书签指着它）
        guard let store = store(for: url), !places.folders.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }), writable([url]) else { return }
        core.flushEditors()   // 组改名会改别的篇里的链接：先把正在写的存下来
        perform {
            let new = try store.renameFolder(url, to: name)
            core.moved(url, to: new)
            core.refresh()
        }
    }

    func setSortMode(_ mode: SortMode) {
        guard let folder = currentFolder, let store = store(for: folder) else { return }
        perform {
            try store.setSortMode(mode, of: folder)
            core.refreshSheets()
        }
    }

    func toggleFavorite(_ urls: Set<URL>) { toggle("favorite", urls) }
    func toggleMaterial(_ urls: Set<URL>) { toggle("material", urls) }

    /// 收藏 / 素材 / 复制都要写 .folio.json：文稿库和外部文件夹里的都行，「打开文件」的不行。
    private func toggle(_ key: String, _ urls: Set<URL>) {
        let urls = urls.filter(isManaged)
        guard !urls.isEmpty, writable(urls) else { return }
        let turnOn = urls.contains { url in !(store(for: url)?.sheetMeta(url)[key] as? Bool ?? false) }
        perform {
            for url in urls { try store(for: url)?.updateSheetMeta(url) { $0[key] = turnOn ? true : nil } }
            core.refreshSheets()
        }
    }

    func duplicate(_ urls: Set<URL>) {
        let urls = urls.filter(isManaged)
        guard !urls.isEmpty, writable(urls) else { return }
        core.flushEditors()
        perform {
            var copies: Set<URL> = []
            for url in urls { if let store = store(for: url) { copies.insert(try store.duplicateSheet(url)) } }
            core.refresh()
            selection = copies
        }
    }

    // MARK: - 附注（关键字 / 附注 / 目标）

    func meta(for url: URL) -> SheetMeta {
        sheets.first { $0.url == url }?.meta ?? core.meta(for: url)
    }

    /// 改了几次创建日期（Dashboard 跟着重读文件日期）
    var datesVersion = 0

    /// 这个窗口显示哪几栏（Ulysses §3.8 视图切换 ⌘1 / ⌘2 / ⌘3，§3.4 隐藏界面 ⌘.）
    /// 默认「自动」：和以前一样由系统决定（iPad 竖屏时侧栏收起），按 ⌘1 才是三栏都显示
    var columnVisibility: NavigationSplitViewVisibility = .automatic
    /// 隐藏界面之前是什么样（再按一次 ⌘. 回去）
    @ObservationIgnored private var visibilityBeforeHiding: NavigationSplitViewVisibility = .automatic

    func toggleInterface() {
        if columnVisibility == .detailOnly {
            columnVisibility = visibilityBeforeHiding == .detailOnly ? .automatic : visibilityBeforeHiding
        } else {
            visibilityBeforeHiding = columnVisibility
            columnVisibility = .detailOnly
        }
    }

    /// 调整创建日期（Ulysses §2.1）：改文件本身的创建日期，列表按创建日期排的组跟着重排。
    func setCreationDate(_ date: Date, for url: URL) {
        guard isManaged(url), writable([url]) else { return }
        perform {
            try FileManager.default.setAttributes([.creationDate: date], ofItemAtPath: url.path)
            datesVersion += 1
            core.refreshSheets()
        }
    }

    func updateMeta(_ url: URL, _ mutate: (inout [String: Any]) -> Void) {
        guard let store = store(for: url), writable([url]) else { return }
        perform {
            try store.updateSheetMeta(url, mutate)
            let meta = SheetMeta(store.sheetMeta(url))
            // 目标改了，列表里的进度圈跟着变
            var goal: (Double, TextStatistics.GoalState)?
            if let g = meta.goal, let text = try? CoordinatedText.read(url) {
                let stats = TextStatistics(markdown: text)
                goal = (stats.progress(toward: g), stats.goalState(g))
            }
            for w in core.allWindows {
                if let i = w.sheets.firstIndex(where: { $0.url == url }) {
                    w.sheets[i].meta = meta
                    w.sheets[i].goal = goal
                }
            }
            if meta.favorite { core.hasFavorites = true }
        }
    }

    // MARK: - 移动 / 排序

    /// 文稿库和外部文件夹之间也能搬（和 Ulysses 一样）；附注跟着走。只有文稿（.md）能这样搬，组不行。
    func move(_ urls: [URL], to folder: URL) {
        let urls = urls.filter { $0.pathExtension.lowercased() == "md" }
        guard isManaged(folder), urls.allSatisfy(isManaged) else { return }
        // 从项目的「模板」组拖出去是复制（和 Ulysses 一样），模板留着
        let templates = urls.filter { store(for: $0)?.isTemplate($0) == true && $0.deletingLastPathComponent().standardizedFileURL != folder.standardizedFileURL }
        guard writable([folder] + urls.filter { !templates.contains($0) }) else { return }
        core.flushEditors()
        perform {
            for url in urls.reversed() where url.deletingLastPathComponent().standardizedFileURL != folder.standardizedFileURL {
                guard let store = store(for: url) else { continue }
                if templates.contains(url) {
                    try store.copySheet(url, to: folder)
                    continue
                }
                // 清单是按文件夹记的，跨文稿库 / 外部文件夹搬也一样；只有改别的篇里链接那一步只在原来那边做
                let new = try store.moveSheet(url, to: folder, at: 0)
                core.moved(url, to: new)
            }
            core.refresh()
        }
    }

    /// 拖到一个组上的哪里：上沿（排到它前面）/ 中间（放进它里面）/ 下沿（排到它后面）
    enum DropZone { case before, into, after }

    func sidebarNode(_ url: URL) -> FolderNode? {
        // 按路径比（拖拽经系统转一圈回来的地址结尾可能少个 /）
        let path = url.standardizedFileURL.path
        func find(_ nodes: [FolderNode]) -> FolderNode? {
            for n in nodes {
                if n.url.standardizedFileURL.path == path { return n }
                if let hit = find(n.children ?? []) { return hit }
            }
            return nil
        }
        return find(core.tree + core.externalTrees)
    }

    func isMount(_ url: URL) -> Bool { places.folders.contains { $0.standardizedFileURL.path == url.standardizedFileURL.path } }

    /// 这个组能不能放到目标的这个位置（拖的时候画落点、放下时都用它）
    func canDropFolder(_ dragged: URL, on target: FolderNode, zone: DropZone) -> Bool {
        let d = dragged.standardizedFileURL.path, t = target.url.standardizedFileURL.path
        guard d != t, !t.hasPrefix(d + "/"), sidebarNode(dragged) != nil else { return false }
        // 外部文件夹挂进来那一层也能放进别的组：那是真把这个文件夹搬进去（和访达一样），搬完就不再是外部文件夹
        if zone == .into { return store(for: target.url) != nil }
        // 中间：放进目标的父组；目标是挂进来那一层时只有「项目」栏能混排
        if isMount(target.url) { return core.section(of: target) == .projects || isMount(dragged) }
        return true
    }

    /// 侧栏里把一个组拖放到另一个组上（文件管理器那种）：
    /// 中间 = 放进它里面（排最后）；上沿 / 下沿 = 插到它前面 / 后面（放进它的父组）。
    /// 「项目」栏最外层的顺序按名字记在文稿库根（文稿库的组和外部文件夹能混排）；外部文件夹挂进来那几层按挂载顺序；
    /// 别的都是父组 .folio.json 里的顺序。拖到「项目」栏里就成了项目，拖到「笔记」栏里就不是了；放进别的组里也不再是项目。
    func dropFolder(_ dragged: URL, on target: FolderNode, zone: DropZone) {
        guard canDropFolder(dragged, on: target, zone: zone), let a = sidebarNode(dragged) else { return }
        let targetSection = core.section(of: target)
        core.flushEditors()
        perform {
            if zone == .into {
                guard let store = store(for: dragged), writable([dragged, target.url]) else { return }
                let new = try store.moveFolder(dragged, into: target.url, at: nil)
                try self.store(for: new)?.setProject(nil, for: new)
                if isMount(dragged) { places.removeFolder(dragged) }   // 搬进去了就不再是挂着的外部文件夹
                core.moved(dragged, to: new)
                expandedFolders.insert(target.url)
                core.startWatching()
                core.refresh()
                return
            }
            let isTopProjects = targetSection == .projects && target.project != nil
            if isTopProjects, let store {
                // 「项目」栏最外层：先保证它是最外层的项目，再按名字排
                var moved = dragged
                if !isMount(dragged), let root, let s = self.store(for: dragged) {
                    if dragged.deletingLastPathComponent().standardizedFileURL != root.standardizedFileURL {
                        moved = try s.moveFolder(dragged, into: root, at: nil)
                        core.moved(dragged, to: moved)
                    }
                    if store.project(of: moved) == nil { try store.setProject(ProjectInfo(), for: moved) }
                } else if isMount(dragged), self.store(for: dragged)?.project(of: dragged) == nil {
                    try self.store(for: dragged)?.setProject(ProjectInfo(icon: "folder"), for: dragged)
                }
                var names = core.projectNodes.map(\.name).filter { $0 != a.name && $0 != moved.lastPathComponent }
                if !names.contains(target.name) { names.append(target.name) }
                let i = names.firstIndex(of: target.name) ?? names.count
                names.insert(moved.lastPathComponent, at: zone == .after ? i + 1 : i)
                try store.setProjectOrder(names)
                core.refresh()
                return
            }
            if isMount(target.url) {
                // 「外部文件夹」栏：换挂载顺序
                guard isMount(dragged) else { return }
                if zone == .before {
                    places.moveFolder(dragged, before: target.url)
                } else if let i = places.folders.firstIndex(where: { $0.standardizedFileURL == target.url.standardizedFileURL }), i + 1 < places.folders.count {
                    places.moveFolder(dragged, before: places.folders[i + 1])
                } else {
                    places.moveFolder(dragged, before: URL(fileURLWithPath: "/nowhere"))
                }
                core.reloadTree()
                return
            }
            // 放进目标的父组，排在目标前 / 后
            let parent = target.url.deletingLastPathComponent()
            guard let store = store(for: dragged), writable([dragged, parent]) else { return }
            let siblings = ((try? LibraryScanner.contents(of: parent).folders) ?? []).map(\.lastPathComponent).filter { $0 != dragged.lastPathComponent || parent.standardizedFileURL != dragged.deletingLastPathComponent().standardizedFileURL }
            let i = siblings.firstIndex(of: target.name) ?? siblings.count
            let new = try store.moveFolder(dragged, into: parent, at: zone == .after ? i + 1 : i)
            if isMount(dragged) { places.removeFolder(dragged); core.startWatching() }
            core.moved(dragged, to: new)
            // 进了「笔记」栏（或别的组里）就不再是项目；拖进「项目」栏的在上面处理过了
            if let s = self.store(for: new), s.project(of: new) != nil, targetSection != .projects || parent.standardizedFileURL != root?.standardizedFileURL {
                try s.setProject(nil, for: new)
            }
            core.refresh()
        }
    }

    func reorder(from source: IndexSet, to destination: Int) {
        guard let folder = currentFolder, let store = store(for: folder), canReorder, writable([folder]) else { return }
        var urls = sheets.map(\.url)
        urls.move(fromOffsets: source, toOffset: destination)
        perform {
            try store.setSheetOrder(urls.map(\.lastPathComponent), in: folder)
            core.refreshSheets()
        }
    }

    // MARK: - 废纸篓

    /// 组里的网页扔进系统废纸篓（能从访达找回；文稿库自己的废纸篓只列文稿）
    func trashPages(_ urls: [URL]) {
        guard writable(urls) else { return }
        perform {
            for url in urls { try PlainFiles.trash(url) }
            selection.subtract(urls)
            reloadSheets()
        }
    }

    func trash(_ urls: Set<URL>) {
        guard sidebar == .openFiles || writable(urls) else { return }
        core.flushEditors()
        perform {
            for url in urls {
                if sidebar == .openFiles {
                    places.removeFile(url)  // 「打开文件」里只是从列表拿掉，不删文件
                } else if isInLibrary(url), let store {
                    try store.trash(url)
                } else if let store = store(for: url) {
                    try store.trashToSystem(url)  // 外部文件夹：系统废纸篓，能找回；清单里那条去掉
                } else {
                    try PlainFiles.trash(url)
                }
            }
            selection.subtract(urls)
            core.refresh()
        }
    }

    func trashFolder(_ url: URL) {
        // 外部文件夹挂进来那一层：只是从侧栏拿掉，文件不动
        if places.folders.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }) {
            removeExternalFolder(url)
            return
        }
        // 归档了的项目整个扔掉可以（和 Ulysses 一样），里面的组不行
        guard let store = store(for: url), core.archivedPaths.contains(url.standardizedFileURL.path) || writable([url]) else { return }
        core.flushEditors()
        perform {
            if isInLibrary(url) { try store.trash(url) } else { try store.trashToSystem(url) }
            for w in core.allWindows {
                switch w.sidebar {
                case .folder(let f), .external(let f): if f.path.hasPrefix(url.path) { w.sidebar = .all }
                default: break
                }
            }
            core.refresh()
        }
    }

    func restore(_ item: TrashItem) {
        guard store != nil else { return }
        core.flushEditors()
        perform {
            try LibraryStore(root: item.root).restore(item)
            core.refresh()
        }
    }

    func deleteFromTrash(_ item: TrashItem) {
        guard store != nil else { return }
        perform {
            try LibraryStore(root: item.root).deleteFromTrash(item)
            core.refresh()
        }
    }

    func emptyTrash() {
        guard store != nil else { return }
        perform {
            for s in core.allStores { try s.emptyTrash() }
            core.refresh()
        }
    }

    // MARK: - 关键词 / 过滤器

    func renameKeyword(_ old: String, to new: String) {
        guard store != nil else { return }
        perform {
            for s in core.allStores { try s.renameKeyword(old, to: new) }
            // 列表先改，全库重扫完再校正（大文库要一两秒）
            let target = new.trimmingCharacters(in: .whitespaces)
            if let n = core.keywordUsage.removeValue(forKey: old) { core.keywordUsage[target, default: 0] += n }
            for w in core.allWindows where w.sidebar == .keyword(old) { w.sidebar = .keyword(target) }
            core.refresh()
        }
    }

    func deleteKeyword(_ keyword: String) {
        guard store != nil else { return }
        perform {
            for s in core.allStores { try s.deleteKeyword(keyword) }
            core.keywordUsage[keyword] = nil
            for w in core.allWindows where w.sidebar == .keyword(keyword) { w.sidebar = .all }
            core.refresh()
        }
    }

    func setKeywordColor(_ color: KeywordColor?, for keyword: String) {
        guard let store else { return }
        perform {
            try store.setKeywordColor(color, for: keyword)
            core.keywordColors[keyword] = color
        }
    }

    /// 多篇一起加 / 去关键词（文稿库和外部文件夹里的都行；「打开文件」的不行）。
    func addKeywords(_ keywords: [String], to urls: [URL]) {
        guard writable(urls) else { return }
        let managed = urls.filter(isManaged)
        guard !managed.isEmpty, !keywords.isEmpty else { return }
        perform {
            for url in managed { try store(for: url)?.addKeywords(keywords, to: [url]) }
            core.refresh()
        }
    }

    func removeKeywords(_ keywords: [String], from urls: [URL]) {
        guard writable(urls) else { return }
        perform {
            for url in urls.filter(isManaged) { try store(for: url)?.removeKeywords(keywords, from: [url]) }
            core.refresh()
        }
    }

    func saveFilter(_ filter: SheetFilter, in folder: URL) {
        guard let store = store(for: folder) else { return }
        perform {
            try store.saveFilter(filter, in: folder)
            let item = SidebarItem.filter(folder, filter.id, filter.name)
            for w in core.allWindows {
                if case .filter(_, let id, _) = w.sidebar, id == filter.id, w.sidebar != item {
                    w.sidebar = item
                } else if w.sidebar == item {
                    w.reloadSheets()
                }
            }
            core.reloadTree()
        }
    }

    func deleteFilter(_ ref: FilterRef) {
        guard let store = store(for: ref.folder) else { return }
        perform {
            try store.deleteFilter(id: ref.filter.id, in: ref.folder)
            for w in core.allWindows {
                if case .filter(_, let id, _) = w.sidebar, id == ref.filter.id { w.sidebar = .all }
            }
            core.reloadTree()
        }
    }

    // MARK: - 备份

    /// 从备份恢复一篇 / 一个分组 / 整份：只往文稿库里添，不覆盖现有的。返回放到了哪。
    @discardableResult
    func restore(fromBackup item: URL, backupRoot: URL) throws -> URL {
        guard let store else { throw CocoaError(.fileNoSuchFile) }
        let dest = try store.restore(fromBackup: item, backupRoot: backupRoot)
        core.refresh()
        return dest
    }

    /// 恢复完带用户去看：文稿就打开它，分组就切到那个组。
    func show(restored url: URL) {
        if url.pathExtension.lowercased() == "md" {
            reveal(url, jumpTo: nil)
        } else {
            expandedFolders.insert(url.deletingLastPathComponent())
            sidebar = .folder(url)
        }
    }

    // MARK: -

    func perform(_ action: () throws -> Void) {
        do {
            try action()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
