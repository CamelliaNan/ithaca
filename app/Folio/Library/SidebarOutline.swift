#if os(macOS)
import AppKit
import FolioKit
import SwiftUI
import UniformTypeIdentifiers

// Mac 侧栏：系统的大纲视图（NSOutlineView，访达、邮件、Ulysses 的侧栏都是它）。
// SwiftUI 的 List 拖放不够丝滑（Ulysses 怎么拖都行）：每一行自己算落点、自己画线，
// 放下后等整棵树重读才变；换成系统的以后，落点线 / 整行高亮、拖到边上滚动、放下后行滑过去都是系统做的，停在收起来的组上展开是这里加的。
// 要显示什么还是 SidebarView 从模型里拼好（SidebarRow），这里只管画、选中、展开、右键菜单和拖放；增删改移照旧走 LibraryModel。
// 手机 / iPad 还是 SwiftUI 的 List（FolderRow + FolderDropDelegate）。

/// 侧栏的栏目（trash / openFiles 没有标题，只是和上一栏隔开一点）
enum SidebarSectionID: String {
    case library, projects, filters, archived, trash, external, openFiles
}

/// 侧栏里点了就做事、不能选中的行
enum SidebarAction: Equatable {
    case newProject, addExternalFolder
}

/// 侧栏的一行（值类型，SidebarView 每次从模型拼一份新的，和上一份一样就什么都不做）
struct SidebarRow: Equatable {
    enum Kind: Equatable {
        case header(SidebarSectionID)
        case item(SidebarItem)
        case filter(FilterRef)
        /// 组（children 去掉了，子组在 SidebarRow.children）
        case folder(FolderNode)
        case action(SidebarAction)
    }

    struct Goal: Equatable {
        var fraction: Double
        var state: TextStatistics.GoalState
        var help: String
    }

    var id: String
    var kind: Kind
    var title: String
    var icon = ""
    var tint: KeywordColor?
    /// 字用灰色（归档了的项目、「新建项目…」这类）
    var dimmed = false
    var badge = 0
    /// 私密组：nil 不是；true 锁着；false 解开了
    var locked: Bool?
    var goal: Goal?
    var children: [SidebarRow]?

    var folder: FolderNode? { if case .folder(let f) = kind { f } else { nil } }

    static func id(for item: SidebarItem) -> String? {
        switch item {
        case .all: "item.all"
        case .recent: "item.recent"
        case .favorites: "item.favorites"
        case .trash: "item.trash"
        case .openFiles: "item.openFiles"
        case .folder(let url), .external(let url): folderID(url)
        case .filter(_, let id, _): "filter." + id
        case .keyword: nil
        }
    }

    static func folderID(_ url: URL) -> String { "folder:" + url.standardizedFileURL.path }
}

/// 把 AppKit 的大纲视图放进 SwiftUI 的侧栏那一栏。
struct SidebarOutline: NSViewRepresentable {
    var rows: [SidebarRow]
    var selection: SidebarItem?
    var expanded: Set<URL>
    let library: LibraryModel
    let styles: ExportStyles
    let openWindow: OpenWindowAction

    func makeCoordinator() -> SidebarOutlineController { SidebarOutlineController() }

    func makeNSView(context: Context) -> NSScrollView {
        let c = context.coordinator
        c.library = library
        c.styles = styles
        c.openWindow = openWindow
        return c.makeView()
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        let c = context.coordinator
        c.library = library
        c.styles = styles
        c.openWindow = openWindow
        c.update(rows: rows, selection: selection, expanded: expanded)
    }
}

@MainActor
final class SidebarOutlineController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    /// 大纲视图里的一项：同一个 id 一直是同一个对象（展开、选中、动画都认对象）
    final class Node: NSObject {
        let id: String
        var row: SidebarRow
        var children: [Node] = []
        weak var parent: Node?
        init(_ row: SidebarRow) {
            id = row.id
            self.row = row
        }
    }

    /// 侧栏里拖的组带这个标记（和 FolderDropDelegate.groupType 同一个）：悬着时就认得出拖的是组
    static let groupType = NSPasteboard.PasteboardType("com.ethanys.folio.group")

    var library: LibraryModel!
    var styles: ExportStyles!
    var openWindow: OpenWindowAction?

    let outline = NSOutlineView()
    private let scroll = NSScrollView()
    private var roots: [Node] = []
    private var cache: [String: Node] = [:]

    /// 最近一次从 SwiftUI 收到的（拖着、刚放下的动画里先不换，等完了再换）
    private var rows: [SidebarRow] = []
    private var shownRows: [SidebarRow]?
    private var selection: SidebarItem?
    private var expanded: Set<String> = []
    /// 收起来的栏目（栏目标题悬停时的「隐藏」）
    private var collapsedSections: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "sidebarCollapsedSections") ?? [])
    /// 自己在改展开 / 选中（大纲视图的回调不当成用户点的）
    private var applying = false
    private var dragging = false
    /// 放下后的动画期间不重读（动画放完再换上新的树）
    private var holdUntil = Date.distantPast
    private var applyScheduled = false

    // MARK: - 视图

    func makeView() -> NSScrollView {
        let column = NSTableColumn(identifier: .init("main"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.rowSizeStyle = .default
        outline.floatsGroupRows = false
        outline.allowsMultipleSelection = false
        outline.allowsEmptySelection = true
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.autoresizesOutlineColumn = false
        outline.backgroundColor = .clear
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked(_:))
        outline.registerForDraggedTypes([Self.groupType, .fileURL, .URL])
        outline.setDraggingSourceOperationMask(.move, forLocal: true)
        // 组不往 App 外面拖（拖到桌面会复制出一份文件夹）
        outline.setDraggingSourceOperationMask([], forLocal: false)
        // 落点：两行之间一条线、落在组上整行高亮（不用「让开位置」那种：缝一开下面的行往下挪，想放进某个组时它会躲开，实测）
        outline.draggingDestinationFeedbackStyle = .sourceList
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        outline.menu = menu
        scroll.documentView = outline
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    // MARK: - 换数据

    /// 收到过几次不一样的树（放下后看模型那边搬完了没有）
    private var rowsVersion = 0

    func update(rows: [SidebarRow], selection: SidebarItem?, expanded: Set<URL>) {
        if rows != self.rows { rowsVersion += 1 }
        self.rows = rows
        self.selection = selection
        self.expanded = Set(expanded.map { $0.standardizedFileURL.path })
        applySoon()
    }

    private func applySoon() {
        let wait = holdUntil.timeIntervalSinceNow
        if !dragging && wait <= 0 {
            apply()
            return
        }
        guard !applyScheduled else { return }
        applyScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + max(wait, 0.05)) { [weak self] in
            guard let self else { return }
            self.applyScheduled = false
            self.applySoon()
        }
    }

    /// 放下动画之后等模型那边的新树（记下放下时的 rowsVersion）：等到了整个重读一次。
    /// 动画里挪过行的大纲视图偶尔会把旁边收起来的组的展开箭头弄丢（实测：戊后面插进一行，戊的箭头没了），重读一次就好
    private var reloadAfterVersion: Int?

    /// 换上最新的树：结构（哪些项、谁在谁下面、顺序）没变就只重画看得见的行，变了才整个重读再把展开、选中恢复好
    private func apply(force: Bool = false) {
        var reload = force
        if let v = reloadAfterVersion, rowsVersion > v || force {
            reloadAfterVersion = nil
            reload = true
        }
        if reload || shownRows != rows {
            let before = signature(roots)
            let fresh = build(rows, parent: nil)
            let live = Set(flatten(fresh).map(\.id))
            cache = cache.filter { live.contains($0.key) }
            if !reload, signature(fresh) == before {
                roots = fresh
                refreshVisibleRows()
            } else {
                roots = fresh
                applying = true
                outline.reloadData()
                applying = false
            }
            shownRows = rows
        }
        applying = true
        syncExpansion(roots)
        applying = false
        syncSelection()
    }

    private func build(_ rows: [SidebarRow], parent: Node?) -> [Node] {
        rows.map { row in
            let node = cache[row.id] ?? Node(row)
            cache[row.id] = node
            node.row = row
            node.parent = parent
            node.children = build(row.children ?? [], parent: node)
            return node
        }
    }

    private func flatten(_ nodes: [Node]) -> [Node] {
        nodes.flatMap { [$0] + flatten($0.children) }
    }

    /// 结构指纹：每一项的 id 和它的上级，按顺序
    private func signature(_ nodes: [Node]) -> [String] {
        flatten(nodes).map { ($0.parent?.id ?? "") + "/" + $0.id }
    }

    private func refreshVisibleRows() {
        let visible = outline.rows(in: outline.visibleRect)
        guard visible.length > 0 else { return }
        for r in visible.location..<(visible.location + visible.length) {
            guard let node = outline.item(atRow: r) as? Node else { continue }
            if let cell = outline.view(atColumn: 0, row: r, makeIfNecessary: false) as? SidebarCell {
                cell.configure(node.row)
            } else if let cell = outline.view(atColumn: 0, row: r, makeIfNecessary: false) as? SidebarHeaderCell {
                cell.configure(node.row)
            }
        }
    }

    /// 展开状态跟着模型走：栏目默认展开（用户收起来的除外），组看 LibraryModel.expandedFolders
    private func syncExpansion(_ nodes: [Node]) {
        for node in nodes where !node.children.isEmpty {
            let want: Bool
            switch node.row.kind {
            case .header: want = !collapsedSections.contains(node.id)
            case .folder(let f): want = expanded.contains(f.url.standardizedFileURL.path)
            default: want = false
            }
            if want != outline.isItemExpanded(node) {
                if want { outline.expandItem(node) } else { outline.collapseItem(node) }
            }
            if want { syncExpansion(node.children) }
        }
    }

    /// 上次对齐过的选中（选中没变时不去展开上级：用户把选中的组的上级收起来了就让它收着）
    private var syncedSelection: SidebarItem??

    /// 选中跟着 library.sidebar 走；换了选中、选的组藏在收起来的上级里就把上级展开（以前跳到嵌套的组不会展开）
    private func syncSelection() {
        let id = selection.flatMap(SidebarRow.id(for:))
        guard let id, let node = cache[id] else {
            if outline.selectedRow != -1 {
                applying = true
                outline.deselectAll(nil)
                applying = false
            }
            // 选的组侧栏里还没有（刚打开、树还没读出来）：先不算对齐过，等它出来再展开上级
            if id == nil { syncedSelection = .some(selection) }
            return
        }
        let changed = syncedSelection != .some(selection)
        syncedSelection = .some(selection)
        var row = outline.row(forItem: node)
        if row < 0 {
            guard changed else { return }
            applying = true
            var chain: [Node] = []
            var p = node.parent
            while let q = p { chain.insert(q, at: 0); p = q.parent }
            var opened: [URL] = []
            for q in chain {
                if case .folder(let f) = q.row.kind, !expanded.contains(f.url.standardizedFileURL.path) {
                    expanded.insert(f.url.standardizedFileURL.path)
                    opened.append(f.url)
                }
                if case .header = q.row.kind { setSectionCollapsed(q.id, false) }
                outline.expandItem(q)
            }
            applying = false
            // 记进模型放到下一轮（这会儿还在 SwiftUI 更新视图的过程里）
            if !opened.isEmpty {
                DispatchQueue.main.async { [library] in library?.expandedFolders.formUnion(opened) }
            }
            row = outline.row(forItem: node)
        }
        guard row >= 0, outline.selectedRow != row else { return }
        applying = true
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        applying = false
        outline.scrollRowToVisible(row)
    }

    private func setSectionCollapsed(_ id: String, _ collapsed: Bool) {
        let changed = collapsed ? collapsedSections.insert(id).inserted : collapsedSections.remove(id) != nil
        if changed { UserDefaults.standard.set(Array(collapsedSections), forKey: "sidebarCollapsedSections") }
    }

    // MARK: - 数据源

    private func children(of item: Any?) -> [Node] {
        (item as? Node)?.children ?? roots
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        children(of: item).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        children(of: item)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        !((item as? Node)?.children.isEmpty ?? true)
    }

    // MARK: - 画

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        if case .header = (item as? Node)?.row.kind { return true }
        return false
    }

    /// 没标题的栏目（废纸篓、打开文件前面）只留一道小缝，没有「隐藏」按钮
    private func isSpacer(_ item: Any) -> Bool {
        guard let node = item as? Node, case .header = node.row.kind else { return false }
        return node.row.title.isEmpty
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        isSpacer(item) ? 4 : outlineView.rowHeight
    }

    func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool {
        !isSpacer(item)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? Node else { return nil }
        if case .header = node.row.kind {
            let cell = outlineView.makeView(withIdentifier: SidebarHeaderCell.identifier, owner: nil) as? SidebarHeaderCell ?? SidebarHeaderCell()
            cell.configure(node.row)
            return cell
        }
        let cell = outlineView.makeView(withIdentifier: SidebarCell.identifier, owner: nil) as? SidebarCell ?? SidebarCell()
        cell.configure(node.row)
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        switch (item as? Node)?.row.kind {
        case .item, .filter, .folder: true
        default: false
        }
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !applying, let node = outline.item(atRow: outline.selectedRow) as? Node else { return }
        let item: SidebarItem? = switch node.row.kind {
        case .item(let i): i
        case .filter(let ref): ref.sidebarItem
        case .folder(let f): f.sidebarItem
        default: nil
        }
        if let item, library.sidebar != item {
            selection = item
            syncedSelection = .some(item)
            library.sidebar = item
        }
    }

    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
        guard let node = item as? Node, self.outlineView(outlineView, shouldSelectItem: node) else { return nil }
        return node.row.title
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !applying, let node = notification.userInfo?["NSObject"] as? Node else { return }
        switch node.row.kind {
        case .header: setSectionCollapsed(node.id, false)
        case .folder(let f):
            expanded.insert(f.url.standardizedFileURL.path)
            if !library.expandedFolders.contains(where: { $0.standardizedFileURL.path == f.url.standardizedFileURL.path }) {
                library.expandedFolders.insert(f.url)
            }
        default: break
        }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !applying, let node = notification.userInfo?["NSObject"] as? Node else { return }
        switch node.row.kind {
        case .header: setSectionCollapsed(node.id, true)
        case .folder(let f):
            let path = f.url.standardizedFileURL.path
            expanded.remove(path)
            library.expandedFolders = library.expandedFolders.filter { $0.standardizedFileURL.path != path }
        default: break
        }
    }

    /// 点「新建项目…」「添加外部文件夹…」这种行：直接做事（这种行不能选中）
    @objc private func clicked(_ sender: Any?) {
        guard let node = outline.item(atRow: outline.clickedRow) as? Node, case .action(let a) = node.row.kind else { return }
        run(a)
    }

    private func run(_ action: SidebarAction) {
        switch action {
        case .newProject: library.newProject()
        case .addExternalFolder: library.importing = .externalFolder
        }
    }

    // MARK: - 右键菜单（和手机上组的长按菜单一样）

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let node = outline.item(atRow: outline.clickedRow) as? Node else { return }
        switch node.row.kind {
        case .folder(let f): folderMenu(f, into: menu)
        case .filter(let ref):
            menu.addItem(MenuAction("改过滤器…", "slider.horizontal.3") { [library] in
                library?.editingFilter = FilterDraft(folder: ref.folder, filter: ref.filter)
            })
            menu.addItem(MenuAction("删除过滤器", "trash") { [library] in library?.deleteFilter(ref) })
        default: break
        }
    }

    private func folderMenu(_ node: FolderNode, into menu: NSMenu) {
        guard let library else { return }
        let url = node.url
        let external = node.isExternal
        let isMount = external && library.isMount(url)
        let isInbox = isInbox(node)
        let readOnly = library.isReadOnly(url)
        menu.addItem(exportMenu(urls: LibraryIndex.sheetsInOrder(under: url), title: node.name))
        if let project = node.project {
            menu.addItem(MenuAction("项目设置…", "slider.horizontal.3") { library.editProject(url) })
            if !external { menu.addItem(MenuAction("复制项目", "plus.square.on.square") { library.duplicateProject(url) }) }
            menu.addItem(MenuAction("打包分享…", "shippingbox") { library.shareProject(url) })
            if project.archived {
                menu.addItem(MenuAction("恢复", "arrow.uturn.backward") { library.setArchived(url, false) })
            } else {
                menu.addItem(MenuAction("归档", "archivebox") { library.setArchived(url, true) })
            }
            menu.addItem(MenuAction(external ? "移回外部文件夹" : "移回文稿库", "folder") { library.removeProject(url) })
            menu.addItem(.separator())
        } else if library.canBeProject(url) {
            menu.addItem(MenuAction("设为项目", "book.closed") { library.setAsProject(url) })
        }
        menu.addItem(MenuAction("目标与统计…", "chart.bar.xaxis") { library.showingGoals = .init(url: url) })
        if !isInbox {
            // 私密组：进去要验证；锁着没锁着都不进「全部」、搜索、系统索引、小组件
            let core = library.core
            if node.isPrivate {
                if core.privateLock.isUnlocked {
                    menu.addItem(MenuAction("锁上私密组", "lock") { core.privateLock.lock() })
                    menu.addItem(MenuAction("取消私密", "lock.open") { core.setPrivate(url, false) })
                }
            } else if !core.isPrivate(url) {
                menu.addItem(MenuAction("设为私密组", "lock") {
                    Task { if await core.privateLock.unlock() { core.setPrivate(url, true) } }
                })
            }
        }
        if !readOnly {
            menu.addItem(MenuAction("新建子分组", "folder.badge.plus") { library.newFolder(in: url) })
            menu.addItem(MenuAction("在这里新建过滤器…", "line.3.horizontal.decrease.circle") {
                library.editingFilter = FilterDraft(folder: url, filter: nil)
            })
            if !isMount { menu.addItem(MenuAction("改名…", "pencil") { library.renamingFolder = url }) }
        }
        if external { menu.addItem(MenuAction("在 Finder 中显示", "folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }) }
        if isMount {
            menu.addItem(.separator())
            menu.addItem(MenuAction("从侧栏移除（不删文件）", "minus.circle") { library.removeExternalFolder(url) })
        } else if !readOnly || node.project != nil {
            menu.addItem(.separator())
            menu.addItem(MenuAction(external ? "移到系统废纸篓" : "移到废纸篓", "trash") { library.trashFolder(url) })
        }
    }

    /// 「导出整组」子菜单（和 ExportMenu 一样：导出预览… / 复制为… / 存成…）
    private func exportMenu(urls: [URL], title: String) -> NSMenuItem {
        let item = NSMenuItem(title: "导出整组", action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
        item.isEnabled = !urls.isEmpty
        guard let library, let styles else { return item }
        let sub = NSMenu()
        sub.autoenablesItems = false
        let openWindow = openWindow
        sub.addItem(MenuAction("导出预览…", "doc.text.magnifyingglass") {
            guard let openWindow else { return }
            ExportPreviewLauncher.open(ExportTarget(urls: urls, title: title), library: library, openWindow: openWindow)
        })
        sub.addItem(.sectionHeader(title: "复制为"))
        for f in CopyFormat.allCases {
            sub.addItem(MenuAction(f.title, nil) { library.copy(urls, as: f) })
        }
        // 项目里的用这个项目上次用的样式
        let style = library.core.exportStyle(for: urls, styles: styles)
        sub.addItem(.sectionHeader(title: "存成（「\(style.name)」样式）"))
        for f in ExportFormat.allCases {
            sub.addItem(MenuAction("\(f.title)…", nil) {
                styles.lastFormat = f
                library.export(urls, as: f, title: title, style: style, author: styles.author)
            })
        }
        item.submenu = sub
        return item
    }

    private func isInbox(_ node: FolderNode) -> Bool {
        node.name == LibraryStore.inboxName && node.url.deletingLastPathComponent().standardizedFileURL == library.root?.standardizedFileURL
    }

    // MARK: - 拖：侧栏里的组

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let node = item as? Node, let folder = node.row.folder else { return nil }
        let pb = NSPasteboardItem()
        pb.setString(folder.url.absoluteString, forType: .fileURL)
        pb.setData(Data(), forType: Self.groupType)
        return pb
    }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItems draggedItems: [Any]) {
        dragging = true
    }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragging = false
        applySoon()
    }

    // MARK: - 放

    /// 放下一个组时做什么
    private enum GroupOp {
        case into(Node), before(Node), after(Node)
        /// 放到「项目」栏目上 / 「新建项目…」上：设成项目
        case makeProject
        /// 项目放到「文稿库」/「外部文件夹」栏目上：不再是项目
        case unproject
        case trash
        /// 放回原处
        case stay

        /// 调试日志里写的
        var debugName: String {
            switch self {
            case .into(let n): "into \(n.row.title)"
            case .before(let n): "before \(n.row.title)"
            case .after(let n): "after \(n.row.title)"
            case .makeProject: "make project"
            case .unproject: "unproject"
            case .trash: "trash"
            case .stay: "stay"
            }
        }
    }

    private struct GroupDrop {
        var item: Node?
        var index: Int
        var op: GroupOp
    }

    private var urlCache: (seq: Int, urls: [URL])?

    /// 拖进来的文件地址（同一次拖动只读一次剪贴板）
    private func urls(_ info: NSDraggingInfo) -> [URL] {
        if let c = urlCache, c.seq == info.draggingSequenceNumber { return c.urls }
        let urls = (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        urlCache = (info.draggingSequenceNumber, urls)
        return urls
    }

    /// 拖的是侧栏里的组（带标记的；或者访达里拖来的、就是文稿库里的一个组）
    private func draggedGroup(_ info: NSDraggingInfo) -> URL? {
        let urls = urls(info)
        guard urls.count == 1, let url = urls.first, library.sidebarNode(url) != nil else { return nil }
        if info.draggingPasteboard.types?.contains(Self.groupType) == true { return url }
        var isDir: ObjCBool = false
        return library.isManaged(url) && FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue ? url : nil
    }

    /// 拖着东西停在一个收起来的组上：停一会儿就展开（和访达、Ulysses 一样）
    private var springTarget: (node: Node, since: Date)?

    private func springLoad(_ node: Node?) {
        guard let node, !node.children.isEmpty, !outline.isItemExpanded(node) else {
            springTarget = nil
            return
        }
        guard let t = springTarget, t.node === node else {
            springTarget = (node, Date())
            return
        }
        if Date().timeIntervalSince(t.since) > 0.7 {
            springTarget = nil
            outline.animator().expandItem(node)
        }
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        springLoad(index == NSOutlineViewDropOnItemIndex ? item as? Node : nil)
        if let dragged = draggedGroup(info) {
            guard let drop = resolveGroupDrop(dragged, item: item as? Node, index: index) else { return [] }
            if (drop.item !== (item as? Node)) || drop.index != index {
                outlineView.setDropItem(drop.item, dropChildIndex: drop.index)
            }
            return operation(info, prefer: .move)
        }
        guard let target = fileDropTarget(info, item: item as? Node, index: index) else { return [] }
        if (item as? Node) !== target || index != NSOutlineViewDropOnItemIndex {
            outlineView.setDropItem(target, dropChildIndex: NSOutlineViewDropOnItemIndex)
        }
        let managed = urls(info).contains { library.isManaged($0) }
        return operation(info, prefer: managed ? .move : .copy)
    }

    /// 拖的来源允许哪种就给哪种（侧栏只看放在哪，搬 / 导入是自己做的）
    private func operation(_ info: NSDraggingInfo, prefer: NSDragOperation) -> NSDragOperation {
        let mask = info.draggingSourceOperationMask
        for op in [prefer, .move, .generic, .copy, .link] where mask.contains(op) { return op }
        return []
    }

    /// 组放在哪、做什么。系统给的落点（某一项上 / 某一项的第几个孩子前面）换成我们的「放进去 / 插到前面 / 插到后面」，
    /// 放不了的地方返回 nil（系统就不画线）；落在栏目里固定的行（全部、近 7 天……）之间的挪到第一个组前面
    private func resolveGroupDrop(_ dragged: URL, item: Node?, index: Int) -> GroupDrop? {
        let draggedNode = cache[SidebarRow.folderID(dragged)]
        let readOnly = library.isReadOnly(dragged)
        if index == NSOutlineViewDropOnItemIndex {
            guard let item else { return nil }
            switch item.row.kind {
            case .folder(let f):
                guard !readOnly, !library.isReadOnly(f.url), library.canDropFolder(dragged, on: f, zone: .into) else { return nil }
                return GroupDrop(item: item, index: index, op: .into(item))
            case .header(.projects), .action(.newProject):
                guard library.canBeProject(dragged), library.store(for: dragged)?.project(of: dragged) == nil else { return nil }
                return GroupDrop(item: item, index: index, op: .makeProject)
            case .header(.library), .header(.external), .action(.addExternalFolder):
                let external: Bool = if case .header(.library) = item.row.kind { false } else { true }
                guard isProject(dragged), (library.core.mount(containing: dragged) != nil) == external else { return nil }
                return GroupDrop(item: item, index: index, op: .unproject)
            case .item(.trash):
                guard let node = library.sidebarNode(dragged), library.isMount(dragged) || !readOnly || node.project != nil else { return nil }
                return GroupDrop(item: item, index: index, op: .trash)
            default:
                return nil
            }
        }
        // 两项之间：只在「文稿库」「项目」「外部文件夹」三栏和组里面；废纸篓那一行的上下沿算扔进废纸篓
        guard let item else { return nil }
        switch item.row.kind {
        case .header(.trash): return resolveGroupDrop(dragged, item: item.children.first, index: NSOutlineViewDropOnItemIndex)
        case .header(.library), .header(.projects), .header(.external), .folder: guard !readOnly else { return nil }
        default: return nil
        }
        if let f = item.row.folder, library.isReadOnly(f.url) { return nil }
        // 收起来的组：系统有时会给「它的第几个孩子前面」（鼠标偏右时），可里面看不见——当成插在它后面（实测）
        if item.row.folder != nil, !outline.isItemExpanded(item) {
            let siblings = item.parent?.children ?? roots
            guard let at = siblings.firstIndex(of: item) else { return nil }
            return resolveGroupDrop(dragged, item: item.parent, index: at + 1)
        }
        let kids = item.children
        let folders = kids.indices.filter { kids[$0].row.folder != nil }
        guard let lo = folders.first, let last = folders.last else {
            // 这一栏还没有组：当成放在栏目上
            return resolveGroupDrop(dragged, item: item, index: NSOutlineViewDropOnItemIndex)
        }
        let hi = last + 1
        let j = min(max(index, lo), hi)
        if let d = draggedNode, d.parent === item, let at = kids.firstIndex(of: d), j == at || j == at + 1 {
            return GroupDrop(item: item, index: j, op: .stay)
        }
        let op: GroupOp = j < hi ? .before(kids[j]) : .after(kids[j - 1])
        let (target, zone): (Node, LibraryModel.DropZone) = switch op {
        case .before(let n): (n, .before)
        case .after(let n): (n, .after)
        default: (kids[j - 1], .after)
        }
        guard let t = target.row.folder, library.canDropFolder(dragged, on: t, zone: zone) else { return nil }
        return GroupDrop(item: item, index: j, op: op)
    }

    private func isProject(_ url: URL) -> Bool { library.store(for: url)?.project(of: url) != nil }

    /// 文稿（列表里拖来的）、访达里的文件：只能放进某个组（或扔进废纸篓），落在两行之间的算放进鼠标下面那一行
    private func fileDropTarget(_ info: NSDraggingInfo, item: Node?, index: Int) -> Node? {
        let urls = urls(info)
        let sheets = urls.filter { library.isManaged($0) && $0.pathExtension.lowercased() == "md" }
        let imports = urls.filter { !library.isManaged($0) && Importer.kind(of: $0) != nil }
        guard !sheets.isEmpty || !imports.isEmpty else { return nil }
        var target = index == NSOutlineViewDropOnItemIndex ? item : nil
        if target == nil {
            let row = outline.row(at: outline.convert(info.draggingLocation, from: nil))
            target = row >= 0 ? outline.item(atRow: row) as? Node : nil
        }
        guard let target else { return nil }
        switch target.row.kind {
        case .folder(let f): return library.isReadOnly(f.url) ? nil : target
        case .item(.trash): return sheets.isEmpty ? nil : target
        default: return nil
        }
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        let node = item as? Node
        if let dragged = draggedGroup(info) {
            guard let drop = resolveGroupDrop(dragged, item: node, index: index) else { return false }
            if case .stay = drop.op { return true }
            animate(dragged, drop)
            let library = library!
            // 动画先走，搬文件夹放到下一轮（不然要等文件搬完动画才开始）
            DispatchQueue.main.async {
                switch drop.op {
                case .into(let n): if let f = n.row.folder { library.dropFolder(dragged, on: f, zone: .into) }
                case .before(let n): if let f = n.row.folder { library.dropFolder(dragged, on: f, zone: .before) }
                case .after(let n): if let f = n.row.folder { library.dropFolder(dragged, on: f, zone: .after) }
                case .makeProject: library.setAsProject(dragged)
                case .unproject: library.removeProject(dragged)
                case .trash: library.trashFolder(dragged)
                case .stay: break
                }
                DebugLog.write("sidebar drop \(dragged.lastPathComponent): \(drop.op.debugName)")
            }
            // 万一没搬成（出错、被拦），模型那边一直没新的树过来，就照模型重排一次，别让侧栏停在动画后的样子
            let version = rowsVersion
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, !self.dragging, self.rowsVersion == version else { return }
                self.apply(force: true)
            }
            return true
        }
        guard let target = fileDropTarget(info, item: node, index: index) else { return false }
        let urls = urls(info)
        let sheets = urls.filter { library.isManaged($0) && $0.pathExtension.lowercased() == "md" }
        let imports = urls.filter { !library.isManaged($0) && Importer.kind(of: $0) != nil }
        switch target.row.kind {
        case .folder(let f):
            if !sheets.isEmpty { library.move(sheets, to: f.url) }
            if !imports.isEmpty { library.importFiles(imports, into: f.url) }
        case .item(.trash):
            library.trash(Set(sheets))
        default:
            return false
        }
        DebugLog.write("sidebar drop \(urls.map(\.lastPathComponent)) on \(target.row.title)")
        return true
    }

    // MARK: - 放下的动画

    /// 先在侧栏里把这一行挪到放下的位置（系统的动画），模型那边搬完后读回来的树和这里一样就不再动
    private func animate(_ dragged: URL, _ drop: GroupDrop) {
        guard let d = cache[SidebarRow.folderID(dragged)] else { return }
        holdUntil = Date().addingTimeInterval(0.45)
        reloadAfterVersion = rowsVersion
        switch drop.op {
        case .into(let target):
            if target.children.isEmpty {
                // 原来没有子组的：先拿掉，再让它变成能展开的、展开
                remove(d)
                target.children = [d]
                d.parent = target
                outline.reloadItem(target, reloadChildren: true)
            } else {
                move(d, to: target, at: target.children.count)
            }
            if !outline.isItemExpanded(target) {
                applying = true
                outline.animator().expandItem(target)
                applying = false
            }
        case .before, .after:
            move(d, to: drop.item, at: drop.index)
        case .makeProject:
            guard let header = roots.first(where: { $0.id == Self.headerID(.projects) }) else { return }
            // 排在哪和 LibraryCore.projectNodes 一样：根 projectOrder 里记着名字的按它排（以前是项目、名字还在里面的回到老位置），没记的接在后面
            let current = header.children.filter { $0.row.folder != nil && $0 !== d }
            let all = current + [d]
            let order = library.core.projectOrder
            let listed = order.compactMap { name in all.first { $0.row.title == name } }
            let sorted = listed + all.filter { n in !listed.contains(n) }
            let rank = sorted.firstIndex(of: d) ?? current.count
            let at = rank < current.count ? header.children.firstIndex(of: current[rank]) ?? 0
                : header.children.lastIndex { $0.row.folder != nil && $0 !== d }.map { $0 + 1 } ?? 0
            move(d, to: header, at: at)
        case .unproject:
            remove(d)
        case .trash:
            remove(d)
        case .stay:
            break
        }
    }

    static func headerID(_ section: SidebarSectionID) -> String { "header." + section.rawValue }

    /// 在 parent 下第 index 个位置（按挪之前的位置算，和系统给的落点一样）
    private func move(_ node: Node, to parent: Node?, at index: Int) {
        let oldParent = node.parent
        var oldKids = oldParent?.children ?? roots
        guard let from = oldKids.firstIndex(of: node) else { return }
        oldKids.remove(at: from)
        setChildren(oldParent, oldKids)
        var to = index
        if oldParent === parent, from < index { to -= 1 }
        var newKids = parent?.children ?? roots
        to = min(max(to, 0), newKids.count)
        newKids.insert(node, at: to)
        setChildren(parent, newKids)
        node.parent = parent
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.allowsImplicitAnimation = true
            outline.moveItem(at: from, inParent: oldParent, to: to, inParent: parent)
        }
    }

    private func remove(_ node: Node) {
        let parent = node.parent
        var kids = parent?.children ?? roots
        guard let i = kids.firstIndex(of: node) else { return }
        kids.remove(at: i)
        setChildren(parent, kids)
        outline.removeItems(at: IndexSet(integer: i), inParent: parent, withAnimation: .effectFade)
    }

    private func setChildren(_ parent: Node?, _ kids: [Node]) {
        if let parent { parent.children = kids } else { roots = kids }
    }
}

/// 右键菜单里的一项：点了跑一段代码
private final class MenuAction: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, _ symbol: String?, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { run() }
}

// MARK: - 行

/// 栏目标题（文稿库 · iCloud / 项目 / 过滤器 / 归档 / 外部文件夹）
final class SidebarHeaderCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("SidebarHeader")
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ row: SidebarRow) {
        label.stringValue = row.title
    }
}

/// 一行：图标、名字、私密锁、目标进度环、篇数
final class SidebarCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("SidebarCell")
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let lock = NSImageView()
    private let ring = GoalRingView()
    private let badge = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        icon.symbolConfiguration = .init(pointSize: 14, weight: .regular, scale: .medium)
        icon.imageScaling = .scaleProportionallyDown
        label.font = .systemFont(ofSize: NSFont.systemFontSize)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        lock.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        lock.contentTintColor = .secondaryLabelColor
        badge.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        badge.textColor = .secondaryLabelColor
        badge.alignment = .right
        imageView = icon
        textField = label
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let stack = NSStackView(views: [icon, label, lock, spacer, ring, badge])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.setCustomSpacing(4, after: label)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 20),
            ring.widthAnchor.constraint(equalToConstant: 13),
            ring.heightAnchor.constraint(equalToConstant: 13),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    private var row: SidebarRow?

    /// 选中的行底色是强调色时，图标、锁、篇数改成白的（不然蓝图标压在蓝底上看不见）
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { if let row { tint(row) } }
    }

    private func tint(_ row: SidebarRow) {
        let onAccent = backgroundStyle == .emphasized
        icon.contentTintColor = onAccent ? .alternateSelectedControlTextColor
            : row.dimmed ? .secondaryLabelColor : row.tint.map { NSColor($0.color) } ?? .controlAccentColor
        lock.contentTintColor = onAccent ? .alternateSelectedControlTextColor : .secondaryLabelColor
        badge.textColor = onAccent ? .alternateSelectedControlTextColor : .secondaryLabelColor
    }

    func configure(_ row: SidebarRow) {
        self.row = row
        icon.image = NSImage(systemSymbolName: row.icon, accessibilityDescription: nil)
        tint(row)
        label.stringValue = row.title
        label.textColor = row.dimmed ? .secondaryLabelColor : .labelColor
        if let locked = row.locked {
            lock.image = NSImage(systemSymbolName: locked ? "lock.fill" : "lock.open", accessibilityDescription: locked ? "私密组（锁着）" : "私密组")
            lock.isHidden = false
        } else {
            lock.isHidden = true
        }
        if let g = row.goal {
            ring.fraction = g.fraction
            ring.color = NSColor(GroupInfoView.color(g.state))
            ring.toolTip = g.help
            ring.isHidden = false
        } else {
            ring.isHidden = true
        }
        badge.stringValue = row.badge > 0 ? "\(row.badge)" : ""
        badge.isHidden = row.badge == 0
    }
}

/// 组名后面的小进度环（和 SwiftUI 的 GoalRing 一样）
final class GoalRingView: NSView {
    var fraction = 0.0 { didSet { needsDisplay = true } }
    var color = NSColor.systemBlue { didSet { needsDisplay = true } }

    override var intrinsicContentSize: NSSize { NSSize(width: 13, height: 13) }

    override func draw(_ dirtyRect: NSRect) {
        let lineWidth: CGFloat = 2.5
        let rect = bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
        let track = NSBezierPath(ovalIn: rect)
        track.lineWidth = lineWidth
        NSColor.quaternaryLabelColor.setStroke()
        track.stroke()
        let f = min(max(fraction, 0), 1)
        guard f > 0 else { return }
        let center = NSPoint(x: rect.midX, y: rect.midY)
        let arc = NSBezierPath()
        // 从正上方顺时针（视图坐标 y 朝上：90° 往小走）
        arc.appendArc(withCenter: center, radius: rect.width / 2, startAngle: 90, endAngle: 90 - 360 * f, clockwise: true)
        arc.lineWidth = lineWidth
        arc.lineCapStyle = .round
        color.setStroke()
        arc.stroke()
    }
}
#endif
