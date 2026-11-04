import FolioKit
import SwiftUI
import UniformTypeIdentifiers

/// 三栏：文稿库 / 文稿列表 / 编辑器，和 Ulysses 一样。
struct LibraryView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(ExportStyles.self) private var exportStyles
    @Environment(BackupModel.self) private var backups
    @Environment(GoalModel.self) private var goals
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var library = library
        NavigationSplitView(columnVisibility: splitVisibility) {
            SidebarView()
        } content: {
            if library.sidebar == .trash {
                TrashView()
            } else {
                SheetListView()
            }
        } detail: {
            detail
        }
        .fileImporter(isPresented: Binding(get: { library.importing != nil }, set: { if !$0 { library.importing = nil } }),
                      allowedContentTypes: importTypes(library.importing ?? library.lastImporting),
                      allowsMultipleSelection: (library.importing ?? library.lastImporting) == .sheets) { result in
            guard case .success(let urls) = result, let url = urls.first, let mode = library.importing ?? library.lastImporting else { return }
            library.importing = nil
            switch mode {
            case .root: library.open(root: url)
            case .externalFolder: library.addExternalFolder(url)
            case .file: library.openFile(url)
            case .projectZip: library.importProject(from: url)
            case .sheets: library.importFiles(urls)
            }
        }
        .fileExporter(isPresented: $library.isExporting, document: library.exportFile,
                      contentType: library.exportFile?.contentType ?? .data,
                      defaultFilename: library.exportFile?.filename) { _ in library.exportFile = nil }
        .sheet(isPresented: $library.isQuickOpenPresented) {
            QuickOpenView()
        }
        #if os(iOS)
        .fullScreenCover(item: $library.previewTarget) { target in
            ExportPreviewView(target: target)
                .environment(library.core)
                .environment(exportStyles)
        }
        #endif
        .alert("出错了", isPresented: Binding(get: { library.errorMessage != nil }, set: { if !$0 { library.errorMessage = nil } })) {
            Button("好") {}
        } message: {
            Text(library.errorMessage ?? "")
        }
        #if os(macOS)
        .onChange(of: library.columnVisibility) { _, v in
            // 等系统先把侧栏收好，再收列表
            DispatchQueue.main.async { collapseListColumn(v == .detailOnly) }
        }
        #endif
        .onChange(of: library.root, initial: true) { _, root in
            backups.attach(root: root)
        }
        // 组目标：文稿库和每个外部文件夹各算各的（外部文件夹挂上 / 拿掉也要重找设了目标的组）
        .onChange(of: library.core.goalRoots, initial: true) { _, roots in
            goals.attach(roots: roots)
        }
        .onChange(of: scenePhase) { _, phase in
            #if os(iOS)
            // 手机上「开着」只算在前台的时间
            backups.setActive(phase == .active)
            #endif
            if phase != .active { goals.flush() }
        }
        .confirmationDialog("合并成一篇？", isPresented: Binding(get: { library.mergeCandidate != nil }, set: { if !$0 { library.mergeCandidate = nil } }),
                            presenting: library.mergeCandidate) { urls in
            Button("合并 \(urls.count) 篇") { library.merge(urls) }
        } message: { urls in
            Text("按列表里的顺序接成一篇，关键词和附注合在一起。另外 \(urls.count - 1) 篇会进废纸篓，可以恢复。")
        }
        .sheet(isPresented: $library.isKeywordManagerPresented) {
            NavigationStack { KeywordManagerView() }
                .environment(library)
                #if os(macOS)
                .frame(minWidth: 380, idealWidth: 420, minHeight: 440, idealHeight: 560)
                #endif
        }
        .sheet(item: $library.editingFilter) { draft in
            NavigationStack { FilterEditorView(draft: draft) }
                .environment(library)
                #if os(macOS)
                .frame(minWidth: 440, idealWidth: 480, minHeight: 480, idealHeight: 620)
                #endif
        }
        .sheet(item: $library.assigningKeywords) { target in
            NavigationStack { KeywordAssignView(target: target) }
                .environment(library)
                #if os(macOS)
                .frame(minWidth: 340, idealWidth: 380, minHeight: 400, idealHeight: 520)
                #endif
        }
        .sheet(item: $library.showingGoals) { shown in
            NavigationStack { GroupInfoView(folder: shown.url) }
                .environment(goals)
                #if os(macOS)
                .frame(minWidth: 420, idealWidth: 460, minHeight: 520, idealHeight: 640)
                #endif
        }
        .sheet(item: $library.editingProject) { draft in
            ProjectEditor(draft: draft)
        }
        .sheet(isPresented: $library.isBackupsPresented) {
            NavigationStack { BackupsView() }
                .environment(library)
                .environment(backups)
                #if os(macOS)
                .frame(minWidth: 560, idealWidth: 640, minHeight: 480, idealHeight: 600)
                #endif
        }
    }

    private var detail: some View {
        EditorArea()
    }

    /// 给三栏的显示哪几栏。Mac 上系统的三栏不认「只看编辑器」（.detailOnly 照样三栏都显示，实测），
    /// 所以那时交给系统的是「列表和编辑器」，列表那一栏自己收起来（`collapseListColumn`）
    private var splitVisibility: Binding<NavigationSplitViewVisibility> {
        #if os(macOS)
        Binding(get: { library.columnVisibility == .detailOnly ? .doubleColumn : library.columnVisibility },
                set: { v in
                    // 列表收起来后系统报回来的「两栏」不当真，不然又会被当成 ⌘2
                    if library.columnVisibility == .detailOnly, v == .doubleColumn { return }
                    library.columnVisibility = v
                })
        #else
        Binding(get: { library.columnVisibility }, set: { library.columnVisibility = $0 })
        #endif
    }

    #if os(macOS)
    private func collapseListColumn(_ collapse: Bool) {
        guard let items = library.window.flatMap(Self.splitController)?.splitViewItems, items.count == 3 else { return }
        let list = items[1]
        if collapse != list.isCollapsed { list.animator().isCollapsed = collapse }
    }

    /// 系统三栏背后的 NSSplitViewController（最外层那个分栏）
    private static func splitController(in window: NSWindow) -> NSSplitViewController? {
        func find(_ view: NSView) -> NSSplitViewController? {
            if let split = view as? NSSplitView, let controller = split.delegate as? NSSplitViewController { return controller }
            for sub in view.subviews { if let found = find(sub) { return found } }
            return nil
        }
        return window.contentView.flatMap(find)
    }
    #endif

    private func importTypes(_ mode: LibraryModel.ImportMode?) -> [UTType] {
        switch mode {
        case .file: [.plainText, UTType(filenameExtension: "md") ?? .plainText, .html, .pdf]
        case .projectZip: [.zip]
        case .sheets: Importer.contentTypes
        default: [.folder]
        }
    }
}

// MARK: - 侧栏

struct SidebarView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(AppLock.self) private var appLock
    @Environment(SettingsStore.self) private var settings
    @Environment(BackupModel.self) private var backups
    #if os(macOS)
    @Environment(GoalModel.self) private var goals
    @Environment(ExportStyles.self) private var exportStyles
    @Environment(\.openWindow) private var openWindow
    #endif
    @State private var renameText = ""
    @State private var showSettings = false

    var body: some View {
        sidebarContent
        .navigationTitle("文稿库")
        .navigationSplitViewColumnWidth(min: 200, ideal: 240)
        #if os(macOS)
        // 三栏都用同一个能自定义的工具栏 id，Mac 才给「自定义工具栏…」（EditorArea 那里说了）；手机上照旧，不然这个菜单会被收进「•••」
        .toolbar(id: "folio.main") {
            ToolbarItem(id: "library") { libraryMenu }
        }
        #else
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { showSettings = true } label: { Label("设置", systemImage: "gearshape") }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { library.isQuickOpenPresented = true } label: { Label("搜索", systemImage: "magnifyingglass") }
                    .disabled(library.root == nil)
            }
            ToolbarItem { libraryMenu }
        }
        #endif
        .alert("分组改名", isPresented: Binding(get: { library.renamingFolder != nil }, set: { if !$0 { library.renamingFolder = nil } })) {
            TextField("名字", text: $renameText)
            Button("改名") {
                if let url = library.renamingFolder { library.renameFolder(url, to: renameText) }
            }
            Button("取消", role: .cancel) {}
        }
        .onChange(of: library.renamingFolder) { _, url in renameText = url?.lastPathComponent ?? "" }
        .onChange(of: backups.closeRequests) { showSettings = false }
        .sheet(isPresented: $showSettings) {
            NavigationStack { SettingsView() }
                .environment(settings)
                .environment(library)
                .environment(backups)
                .environment(appLock)
        }
    }

    @ViewBuilder
    private var sidebarContent: some View {
        #if os(macOS)
        outlineBody
        #else
        listBody
        #endif
    }

    #if os(macOS)
    /// Mac：系统的大纲视图（拖放和 Ulysses、访达一样，见 SidebarOutline）
    private var outlineBody: some View {
        VStack(spacing: 0) {
            if library.root == nil {
                VStack(alignment: .leading, spacing: 6) {
                    Button("选择文稿库位置…") { library.importing = .root }
                    Text("建议选 iCloud 云盘里的一个文件夹（比如「Ithaca」），手机和电脑选同一个，就会自动同步。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            if library.core.cloudPending > 0 {
                CloudProgressView(progress: library.core.cloudProgress)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
            SidebarOutline(rows: outlineRows, selection: library.sidebar, expanded: library.expandedFolders,
                           library: library, styles: exportStyles, openWindow: openWindow)
        }
    }

    /// 侧栏要显示的行（和手机上 List 的栏目一样）
    private var outlineRows: [SidebarRow] {
        var rows: [SidebarRow] = []
        let unlocked = library.core.privateLock.isUnlocked
        func fixed(_ item: SidebarItem, _ icon: String, badge: Int = 0) -> SidebarRow {
            SidebarRow(id: SidebarRow.id(for: item) ?? "", kind: .item(item), title: item.title, icon: icon, badge: badge)
        }
        func header(_ section: SidebarSectionID, _ title: String, _ children: [SidebarRow]) -> SidebarRow {
            SidebarRow(id: SidebarOutlineController.headerID(section), kind: .header(section), title: title, children: children)
        }
        func folder(_ node: FolderNode) -> SidebarRow {
            let isInbox = node.name == LibraryStore.inboxName && node.url.deletingLastPathComponent().standardizedFileURL == library.root?.standardizedFileURL
            // 私密组锁着时不露子组（「项目」栏的树是全的，这里也藏）
            let hidden = node.isPrivate && !unlocked
            var bare = node
            bare.children = nil
            if hidden { bare.sheetCount = 0 }
            let goal = goals.summary(for: node.url)?.progress().map {
                SidebarRow.Goal(fraction: $0.fraction, state: $0.state, help: "\($0.value.formatted()) / \($0.target.formatted())")
            }
            return SidebarRow(id: SidebarRow.folderID(node.url), kind: .folder(bare), title: node.name,
                              icon: node.project?.icon ?? (isInbox ? "tray" : "folder"), tint: node.project?.color,
                              dimmed: node.project?.archived == true, badge: isInbox ? bare.sheetCount : 0,
                              locked: node.isPrivate ? !unlocked : nil, goal: goal,
                              children: hidden ? nil : node.children.map { $0.map(folder) })
        }
        func action(_ a: SidebarAction, _ title: String, _ id: String) -> SidebarRow {
            SidebarRow(id: id, kind: .action(a), title: title, icon: "plus", dimmed: true)
        }
        if library.root != nil {
            var lib = [fixed(.all, "tray.full"), fixed(.recent, "calendar")]
            if library.hasFavorites { lib.append(fixed(.favorites, "heart")) }
            lib += library.tree.filter { $0.project == nil }.map(folder)
            rows.append(header(.library, libraryTitle, lib))
            rows.append(header(.projects, "项目", library.core.projectNodes.map(folder) + [action(.newProject, "新建项目…", "action.newProject")]))
            if !library.filters.isEmpty {
                rows.append(header(.filters, "过滤器", library.filters.map {
                    SidebarRow(id: SidebarRow.id(for: $0.sidebarItem) ?? "", kind: .filter($0), title: $0.filter.name, icon: "line.3.horizontal.decrease.circle")
                }))
            }
            let archived = (library.tree + library.externalTrees).filter { $0.project?.archived == true }
            if !archived.isEmpty { rows.append(header(.archived, "归档", archived.map(folder))) }
            rows.append(header(.trash, "", [fixed(.trash, "trash")]))
        }
        rows.append(header(.external, "外部文件夹", library.externalTrees.filter { $0.project == nil }.map(folder)
                           + [action(.addExternalFolder, "添加外部文件夹…", "action.addExternalFolder")]))
        if !library.places.files.isEmpty { rows.append(header(.openFiles, "", [fixed(.openFiles, "doc.on.doc", badge: library.places.files.count)])) }
        return rows
    }
    #else
    private var listBody: some View {
        @Bindable var library = library
        return List(selection: $library.sidebar) {
            if library.root == nil {
                Button("选择文稿库位置…") { library.importing = .root }
                Text("建议选 iCloud 云盘里的一个文件夹（比如「Ithaca」），手机和电脑选同一个，就会自动同步。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                if library.core.cloudPending > 0 {
                    Section {
                        CloudProgressView(progress: library.core.cloudProgress)
                    }
                }
                // 文稿库一栏（照 Ulysses 的「笔记 (iCloud)」，全部 / 近 7 天 / 收藏 / 收件箱和没设成项目的组放一起，
                // 栏目名带上它在哪）；最外层的组设成项目的在下面「项目」里，归档了的在「归档」里。
                Section {
                    Label("全部", systemImage: "tray.full").tag(SidebarItem.all)
                    Label("近 7 天", systemImage: "calendar").tag(SidebarItem.recent)
                    if library.hasFavorites {
                        Label("收藏", systemImage: "heart").tag(SidebarItem.favorites)
                    }
                    folderRows(library.tree.filter { $0.project == nil })
                } header: {
                    sectionHeader(libraryTitle) { dropOutOfProjects($0, external: false) }
                }
                // 外部文件夹挂进来那一层也能设成项目（和 Ulysses 一样：常用的放「项目」，临时的留在「外部文件夹」），
                // 设了就只在「项目」里出现；文件夹本身不动。把组拖到栏目标题上也能设 / 取消。
                Section {
                    folderRows(library.core.projectNodes)
                    Button { library.newProject() } label: {
                        Label("新建项目…", systemImage: "plus").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .dropDestination(for: URL.self) { urls, _ in dropAsProject(urls) }
                } header: {
                    sectionHeader("项目") { dropAsProject($0) }
                }
                if !library.filters.isEmpty {
                    Section("过滤器") {
                        ForEach(library.filters) { ref in
                            Label(ref.filter.name, systemImage: "line.3.horizontal.decrease.circle")
                                .tag(ref.sidebarItem)
                                .contextMenu {
                                    Button("改过滤器…", systemImage: "slider.horizontal.3") {
                                        library.editingFilter = FilterDraft(folder: ref.folder, filter: ref.filter)
                                    }
                                    Button("删除过滤器", systemImage: "trash", role: .destructive) { library.deleteFilter(ref) }
                                }
                        }
                    }
                }
                let archived = (library.tree + library.externalTrees).filter { $0.project?.archived == true }
                if !archived.isEmpty {
                    Section("归档") {
                        folderRows(archived)
                    }
                }
                Section {
                    Label("废纸篓", systemImage: "trash").tag(SidebarItem.trash)
                }
            }
            Section {
                folderRows(library.externalTrees.filter { $0.project == nil })
                Button { library.importing = .externalFolder } label: {
                    Label("添加外部文件夹…", systemImage: "plus").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .dropDestination(for: URL.self) { urls, _ in dropOutOfProjects(urls, external: true) }
            } header: {
                sectionHeader("外部文件夹") { dropOutOfProjects($0, external: true) }
            }
            if !library.places.files.isEmpty {
                Section {
                    Label("打开文件", systemImage: "doc.on.doc").badge(library.places.files.count).tag(SidebarItem.openFiles)
                }
            }
        }
    }
    #endif

    /// 侧栏顶上的「文稿库」菜单：新建项目 / 分组 / 过滤器、关键词、外部文件夹、导入。
    private var libraryMenu: some View {
        Menu {
            Button("新建项目…", systemImage: "book.closed") { library.newProject() }
                .disabled(library.root == nil)
            Button("新建分组", systemImage: "folder.badge.plus") { library.newFolder() }
            Button("新建过滤器…", systemImage: "line.3.horizontal.decrease.circle") {
                if let root = library.root { library.editingFilter = FilterDraft(folder: root, filter: nil) }
            }
            .disabled(library.root == nil)
            Button("关键词…", systemImage: "tag") { library.isKeywordManagerPresented = true }
                .disabled(library.root == nil)
            Divider()
            Button("添加外部文件夹…", systemImage: "folder.badge.gearshape") { library.importing = .externalFolder }
            Button("打开文件…", systemImage: "doc") { library.importing = .file }
            Button("导入文稿…", systemImage: "square.and.arrow.down") { library.importing = .sheets }
                .disabled(library.root == nil)
            Button("从 zip 导入项目…", systemImage: "shippingbox") { library.importing = .projectZip }
                .disabled(library.root == nil)
            Button("换一个文稿库位置…", systemImage: "folder") { library.importing = .root }
        } label: {
            Label("文稿库", systemImage: "folder.badge.plus")
        }
        #if os(macOS)
        .menuIndicator(.hidden)
        .help("新建项目、分组、过滤器，导入、打开文件…")
        #endif
    }

    /// 文稿库那一栏的名字：在 iCloud 云盘里就叫「iCloud」，不然叫「本机」（Ulysses 是「笔记 (iCloud)」「笔记 (我的 Mac 上)」）
    private var libraryTitle: String {
        let p = library.root?.standardizedFileURL.path ?? ""
        return p.contains("Mobile Documents") || p.contains("com~apple~CloudDocs") ? "文稿库 · iCloud" : "文稿库 · 本机"
    }

    #if os(iOS)
    /// 能接住拖放的栏目标题：整行都算，不只是字（只有拖到字上才行太难对准）
    private func sectionHeader(_ title: String, drop: @escaping ([URL]) -> Bool) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in drop(urls) }
    }

    /// 组拖到「项目」上：设成项目（文稿库最外层的组、外部文件夹挂进来那一层）
    private func dropAsProject(_ urls: [URL]) -> Bool {
        let folders = urls.filter { library.canBeProject($0) && library.store(for: $0)?.project(of: $0) == nil }
        for f in folders { library.setAsProject(f) }
        return !folders.isEmpty
    }

    /// 项目拖回「笔记」/「外部文件夹」：取消项目，文件夹不动
    private func dropOutOfProjects(_ urls: [URL], external: Bool) -> Bool {
        let folders = urls.filter { library.store(for: $0)?.project(of: $0) != nil && (library.core.mount(containing: $0) != nil) == external }
        for f in folders { library.removeProject(f) }
        return !folders.isEmpty
    }

    /// 一组文件夹行：点这一行进到这个组，点右边的箭头才展开子分组（OutlineGroup 在 iOS 上点行只会展开）
    private func folderRows(_ nodes: [FolderNode]) -> some View {
        ForEach(visibleFolders(nodes, depth: 0), id: \.node.id) { item in
            FolderRow(node: item.node, depth: item.depth)
        }
    }

    private func visibleFolders(_ nodes: [FolderNode], depth: Int) -> [(node: FolderNode, depth: Int)] {
        nodes.flatMap { node -> [(node: FolderNode, depth: Int)] in
            var rows = [(node: node, depth: depth)]
            if library.expandedFolders.contains(node.url), let children = node.children {
                rows += visibleFolders(children, depth: depth + 1)
            }
            return rows
        }
    }
    #endif
}

#if os(iOS)
/// 侧栏里拖的组（手机 / iPad；Mac 的侧栏是 SidebarOutline）：既给出文件地址（接文稿的地方也认），又带一个专用类型标记（悬着时就认得出是组）。
/// 用 draggable 而不是 onDrag（Mac 上 onDrag 吞点击时换的，手机上沿用）。
struct GroupDrag: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: \.url)
        DataRepresentation(exportedContentType: FolderDropDelegate.groupType) { _ in Data() }
    }
}

/// 侧栏组上的拖放（文件管理器那种）：按落点分上沿 / 中间 / 下沿，拖的时候实时画出来，放下时按区域处理。
/// 拖的可能是侧栏里的组（搬家 / 换顺序）、列表里的文稿（挪进这个组）、访达里的文件（导入）。
struct FolderDropDelegate: DropDelegate {
    let node: FolderNode
    let library: LibraryModel
    let rowHeight: () -> CGFloat
    @Binding var zone: LibraryModel.DropZone?

    /// 侧栏里拖的组额外带这个标记：悬着的时候就认得出是组（拖文稿、拖访达文件没有它，只能「放进去」）
    static let groupType = UTType(exportedAs: "com.ethanys.folio.group")

    private func isGroupDrag(_ info: DropInfo) -> Bool { info.hasItemsConforming(to: [Self.groupType]) }

    private func zone(_ info: DropInfo) -> LibraryModel.DropZone {
        guard isGroupDrag(info) else { return .into }
        let h = max(rowHeight(), 1)
        if info.location.y < h * 0.3 { return .before }
        if info.location.y > h * 0.7 { return .after }
        return .into
    }

    private func valid(_ z: LibraryModel.DropZone, _ info: DropInfo) -> Bool {
        guard isGroupDrag(info) else { return true }
        // 拖的是哪个组要异步读（dropEntered 里）；还没读到就先放行，放下时 dropFolder 自己会再判一次
        guard let dragged = library.core.draggingFolder else { return true }
        return library.canDropFolder(dragged, on: node, zone: z)
    }

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL, .url]) }

    func dropEntered(info: DropInfo) {
        // 拖的是组：这时还不知道是哪一个（draggable 没有「开始拖」的回调），先把地址读出来再判断能不能放
        if isGroupDrag(info), let p = info.itemProviders(for: [.fileURL]).first {
            let library = library
            library.core.draggingFolder = nil
            Task { @MainActor in
                if let url = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? URL { library.core.draggingFolder = url }
                else if let data = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) { library.core.draggingFolder = url }
            }
        }
        _ = dropUpdated(info: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let z = zone(info)
        let ok = valid(z, info)
        // 放下以后系统还会回调一次悬停，这一下不画（不然提示线留在那）
        let justDropped = Date().timeIntervalSince(library.core.lastDropAt) < 0.3
        let shown: LibraryModel.DropZone? = ok && !justDropped ? z : nil
        if zone != shown { zone = shown }
        return DropProposal(operation: ok ? .move : .cancel)
    }

    func dropExited(info: DropInfo) { zone = nil }

    func performDrop(info: DropInfo) -> Bool {
        let z = zone(info)
        zone = nil
        library.core.dropEpoch += 1
        library.core.lastDropAt = Date()
        let providers = info.itemProviders(for: [.fileURL, .url])
        guard !providers.isEmpty else { return false }
        let node = node, library = library
        Task { @MainActor in
            var urls: [URL] = []
            for p in providers {
                if let url = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? URL { urls.append(url) }
                else if let data = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) { urls.append(url) }
                else if let url = try? await p.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL, url.isFileURL { urls.append(url) }
            }
            library.core.draggingFolder = nil
            var isDir: ObjCBool = false
            let groups = urls.filter { library.isManaged($0) && FileManager.default.fileExists(atPath: $0.path, isDirectory: &isDir) && isDir.boolValue }
            DebugLog.write("drop on \(node.name) zone=\(z): \(urls.map(\.lastPathComponent)) groups=\(groups.count) providers=\(providers.count)")
            for g in groups { library.dropFolder(g, on: node, zone: z) }
            let inside = urls.filter { library.isManaged($0) && $0.pathExtension.lowercased() == "md" }
            if !inside.isEmpty { library.move(inside, to: node.url) }
            let outside = urls.filter { !library.isManaged($0) && Importer.kind(of: $0) != nil }
            if !outside.isEmpty { library.importFiles(outside, into: node.url) }
        }
        return true
    }
}

struct FolderRow: View {
    @Environment(LibraryModel.self) private var library
    @Environment(GoalModel.self) private var goals
    let node: FolderNode
    var depth = 0
    /// 拖着东西悬在这一行的哪里（画落点：上沿 / 下沿一条线，中间整行高亮）
    @State private var dropZone: LibraryModel.DropZone?
    @State private var rowHeight: CGFloat = 28
    /// 外部文件夹里的（挂进来那一层不能改名、不能扔废纸篓，只能从侧栏移除；别的和文稿库里的组一样）
    private var external: Bool { node.isExternal }
    /// 外部文件夹挂进来的那一层
    private var isMount: Bool { external && library.places.folders.contains { $0.standardizedFileURL == node.url.standardizedFileURL } }

    /// 插到这一行前面 / 后面的那条线（左边带个小圆点，和访达一样）
    private var insertionLine: some View {
        HStack(spacing: 0) {
            Circle().fill(Color.accentColor).frame(width: 7, height: 7)
            Rectangle().fill(Color.accentColor).frame(height: 2)
        }
        .padding(.horizontal, 4)
    }

    var body: some View {
        let isInbox = node.name == "收件箱" && node.url.deletingLastPathComponent().standardizedFileURL == library.root?.standardizedFileURL
        HStack(spacing: 0) {
            Color.clear.frame(width: CGFloat(depth) * 18)
            Label {
                HStack(spacing: 4) {
                    Text(node.name).foregroundStyle(node.project?.archived == true ? .secondary : .primary)
                    if node.isPrivate {
                        Image(systemName: library.core.privateLock.isUnlocked ? "lock.open" : "lock.fill")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: node.project?.icon ?? (isInbox ? "tray" : "folder"))
                    .foregroundStyle(node.project?.color?.color ?? .accentColor)
            }
            .badge(isInbox ? node.sheetCount : 0)
            if let p = goals.summary(for: node.url)?.progress() {
                Spacer(minLength: 6)
                GoalRing(progress: p)
            }
            if node.children != nil {
                Spacer(minLength: 8)
                Button {
                    withAnimation { library.toggleExpanded(node.url) }
                } label: {
                    Image(systemName: library.expandedFolders.contains(node.url) ? "chevron.down" : "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .frame(width: 32, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .tint(.secondary)
            }
        }
            // 整行都接拖放（不然只有图标加文字那一块有反应）：横向铺满，上下各加一点盖住行与行之间的缝
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 3)
            .tag(node.sidebarItem)
            // 量行高用背景里的 GeometryReader（onGeometryChange 在 Mac 的 List 里吞过点击；手机上沿用）
            .background {
                GeometryReader { g in
                    Color.clear
                        .onAppear { rowHeight = g.size.height }
                        .onChange(of: g.size.height) { _, h in rowHeight = h }
                }
                .allowsHitTesting(false)
            }
            // 落点提示：中间 = 放进去（整行高亮），上沿 / 下沿 = 插到前面 / 后面（一条线）。
            // 白卡片是系统按分组画的，不动它的底色；提示画在行内容上
            .overlay(alignment: .top) { if dropZone == .before { insertionLine.offset(y: -3) } }
            .overlay(alignment: .bottom) { if dropZone == .after { insertionLine.offset(y: 3) } }
            .background { if dropZone == .into { RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.22)).padding(.horizontal, -8) } }
            .onChange(of: library.core.dropEpoch) { _, _ in dropZone = nil }
            // 组能拖（去别的组里、换顺序、去「项目」栏）
            .draggable(GroupDrag(url: node.url))
            .onDrop(of: [.fileURL, .url], delegate: FolderDropDelegate(node: node, library: library, rowHeight: { rowHeight }, zone: $dropZone))
            #if DEBUG
            // 自测用：-FolioDebugDropZone <组名>:<before|into|after> 把这一行的落点提示固定画出来（模拟不出拖动中的悬停）
            .onAppear {
                guard let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-FolioDebugDropZone"), i + 1 < ProcessInfo.processInfo.arguments.count else { return }
                let parts = ProcessInfo.processInfo.arguments[i + 1].split(separator: ":")
                guard parts.count == 2, parts[0] == node.name else { return }
                dropZone = parts[1] == "before" ? .before : parts[1] == "after" ? .after : .into
            }
            #endif
            .contextMenu {
                ExportMenu(title: "导出整组", urls: LibraryIndex.sheetsInOrder(under: node.url), exportTitle: node.name)
                do {
                    let readOnly = library.isReadOnly(node.url)
                    if let project = node.project {
                        Button("项目设置…", systemImage: "slider.horizontal.3") { library.editProject(node.url) }
                        if !external { Button("复制项目", systemImage: "plus.square.on.square") { library.duplicateProject(node.url) } }
                        Button("打包分享…", systemImage: "shippingbox") { library.shareProject(node.url) }
                        if project.archived {
                            Button("恢复", systemImage: "arrow.uturn.backward") { library.setArchived(node.url, false) }
                        } else {
                            Button("归档", systemImage: "archivebox") { library.setArchived(node.url, true) }
                        }
                        Button(external ? "移回外部文件夹" : "移回文稿库", systemImage: "folder") { library.removeProject(node.url) }
                        Divider()
                    } else if library.canBeProject(node.url) {
                        Button("设为项目", systemImage: "book.closed") { library.setAsProject(node.url) }
                    }
                    Button("目标与统计…", systemImage: "chart.bar.xaxis") { library.showingGoals = .init(url: node.url) }
                    if !isInbox {
                        // 私密组：进去要验证；锁着没锁着都不进「全部」、搜索、系统索引、小组件
                        if node.isPrivate {
                            if library.core.privateLock.isUnlocked {
                                Button("锁上私密组", systemImage: "lock") { library.core.privateLock.lock() }
                                Button("取消私密", systemImage: "lock.open") { library.core.setPrivate(node.url, false) }
                            }
                        } else if !library.core.isPrivate(node.url) {
                            Button("设为私密组", systemImage: "lock") {
                                Task { if await library.core.privateLock.unlock() { library.core.setPrivate(node.url, true) } }
                            }
                        }
                    }
                    if !readOnly {
                        Button("新建子分组", systemImage: "folder.badge.plus") { library.newFolder(in: node.url) }
                        Button("在这里新建过滤器…", systemImage: "line.3.horizontal.decrease.circle") {
                            library.editingFilter = FilterDraft(folder: node.url, filter: nil)
                        }
                        if !isMount { Button("改名…", systemImage: "pencil") { library.renamingFolder = node.url } }
                    }
                    if isMount {
                        Divider()
                        Button("从侧栏移除（不删文件）", systemImage: "minus.circle") { library.removeExternalFolder(node.url) }
                    } else if !readOnly || node.project != nil {
                        Divider()
                        Button(external ? "移到系统废纸篓" : "移到废纸篓", systemImage: "trash", role: .destructive) { library.trashFolder(node.url) }
                    }
                }
            }
    }
}
#endif

// MARK: - 文稿列表

struct SheetListView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows
    @State private var filter = SearchModel()
    @FocusState private var filterFocused: Bool
    #if os(iOS)
    /// iPhone / iPad 的多选：进「选择」以后点一篇只是勾上，不打开。
    @State private var editMode: EditMode = .inactive
    @State private var picked: Set<URL> = []
    private var isPicking: Bool { editMode.isEditing }
    #endif

    private var selectionBinding: Binding<Set<URL>> {
        #if os(iOS)
        if isPicking { return $picked }
        #endif
        return Binding(get: { library.selection }, set: { new in
            #if os(macOS)
            // ⌥ 点击：在第二编辑器里打开（和 Ulysses 一样）
            if NSEvent.modifierFlags.contains(.option), new.count == 1 {
                library.openInSecondEditor(new)
                return
            }
            #endif
            library.selection = new
        })
    }

    private var showsCreated: Bool { library.sortMode?.by == .created }

    #if os(macOS)
    /// 列表顶上的过滤框（⇧⌘F 进来，Esc 清空出去）
    private var listFilterField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
            TextField("过滤这个组", text: $filter.query)
                .textFieldStyle(.plain)
                .focused($filterFocused)
                .onExitCommand {
                    filter.query = ""
                    filterFocused = false
                }
            if !filter.query.isEmpty {
                Button { filter.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("清空过滤")
            }
        }
        .font(.callout)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
        .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 4)
        .background(.background)
    }
    #endif

    /// 有过滤词时只显示命中的（标题命中的在前）。
    private var visibleSheets: [SheetItem] {
        guard !LibrarySearch.terms(filter.query).isEmpty else { return library.sheets }
        let byURL = Dictionary(uniqueKeysWithValues: library.sheets.map { ($0.url, $0) })
        return filter.hits.compactMap { byURL[$0.url] }
    }

    var body: some View {
        @Bindable var library = library
        List(selection: selectionBinding) {
            #if os(iOS)
            if !library.subfolders.isEmpty && !isPicking {
                Section {
                    ForEach(library.subfolders) { sub in
                        Button {
                            library.sidebar = library.isExternalContext ? .external(sub.url) : .folder(sub.url)
                        } label: {
                            HStack {
                                Label(sub.name, systemImage: "folder")
                                Spacer()
                                if sub.sheetCount > 0 { Text("\(sub.sheetCount)").foregroundStyle(.secondary) }
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            #endif
            // 文稿还在从 iCloud 往这台设备上下：列表顶上也显示进度（手机上侧栏和列表不在一屏）
            if library.core.cloudPending > 0 && library.sheets.contains(where: \.inCloud) {
                Section {
                    CloudProgressView(progress: library.core.cloudProgress)
                }
            }
            ForEach(visibleSheets) { sheet in
                SheetRow(sheet: sheet, showsCreated: showsCreated)
                    .tag(sheet.url)
                    .draggable(sheet.url)
                    .swipeActions(edge: .leading) {
                        Button(sheet.meta.favorite ? "取消收藏" : "收藏", systemImage: "heart") { library.toggleFavorite([sheet.url]) }
                            .tint(.pink)
                    }
                    .swipeActions(edge: .trailing) {
                        Button("废纸篓", systemImage: "trash", role: .destructive) { library.trash([sheet.url]) }
                    }
            }
            .onMove(perform: library.canReorder && filter.query.isEmpty ? { library.reorder(from: $0, to: $1) } : nil)
        }
        #if os(macOS)
        // 过滤框放在列表顶上（它过滤的就是这一列；以前在窗口工具栏最右边、压在右栏头上）
        .safeAreaInset(edge: .top, spacing: 0) { listFilterField }
        #else
        .searchable(text: $filter.query, placement: .toolbar, prompt: "在这里过滤")
        .searchFocused($filterFocused)
        #endif
        .onAppear { filter.scope = { [urls = library.sheets.map(\.url)] in urls } }
        .onChange(of: library.sheets.map(\.url)) { _, urls in filter.scope = { urls }; filter.run() }
        .onChange(of: library.sidebar) { filter.query = "" }
        .background {
            // ⇧⌘F 组内过滤
            Button("") { filterFocused = true }.keyboardShortcut("f", modifiers: [.command, .shift]).hidden()
        }
        .contextMenu(forSelectionType: URL.self) { urls in
            sheetMenu(Set(urls))
        }
        #if os(iOS)
        .environment(\.editMode, $editMode)
        .onChange(of: library.sidebar) { editMode = .inactive; picked = [] }
        #endif
        #if os(macOS)
        .onDeleteCommand { library.trash(library.selection) }
        #endif
        .navigationTitle(library.sidebar?.title ?? "")
        .navigationSplitViewColumnWidth(min: 240, ideal: 300)
        .overlay {
            if case .folder(let f) = library.sidebar, library.core.isHidden(f) {
                PrivateLockedView(folder: f)
            } else if library.sheets.isEmpty && library.isLoading {
                ProgressView("正在读取文稿…")
            } else if library.sidebar != nil && library.sheets.isEmpty && library.subfolders.isEmpty {
                ContentUnavailableView("这里没有文稿", systemImage: "doc.text")
            }
        }
        #if os(macOS)
        // Mac：整个窗口的工具栏都得能自定义，系统才给「自定义工具栏…」（实测：有一栏不能自定义就整个不让），所以三栏都用同一个 id
        .toolbar(id: "folio.main") {
            // 顶上不要太乱：列表这一栏只留「新建」（小箭头里是素材、从模板新建）和「⋯」（排序、目标与统计）
            // 私密组锁着时都收起（不然能往锁着的组里建文稿）
            let locked = library.isViewingLockedPrivate
            if !locked {
                ToolbarItem(id: "newSheet") { newSheetMenu }
            }
            if !locked, library.sortMode != nil || library.currentFolder != nil {
                ToolbarItem(id: "listMore") { listMoreMenu }
            }
        }
        #else
        .toolbar {
            if let parent = library.parentItem {
                ToolbarItem(placement: .topBarLeading) {
                    Button { library.sidebar = parent } label: { Label("上一级", systemImage: "arrow.turn.left.up") }
                }
            }
            let locked = library.isViewingLockedPrivate
            if library.sortMode != nil, !locked {
                ToolbarItem { sortMenu }
            }
            if let url = library.currentFolder, !locked {
                ToolbarItem { goalsButton(url) }
            }
            if !locked {
                ToolbarItem { newSheetMenu }
            }
            if !library.templates.isEmpty, !locked {
                ToolbarItem { templateMenu }
            }
            if !locked { ToolbarItem(placement: .topBarTrailing) {
                Button(isPicking ? "完成" : "选择") {
                    withAnimation { editMode = isPicking ? .inactive : .active }
                    picked = []
                }
                .disabled(library.sheets.isEmpty)
            } }
            if isPicking {
                ToolbarItemGroup(placement: .bottomBar) {
                    if picked.allSatisfy(library.isManaged) {
                        Button("收藏", systemImage: "heart") { library.toggleFavorite(picked) }
                            .disabled(picked.isEmpty)
                        Button("关键词", systemImage: "tag") { library.assigningKeywords = KeywordTarget(urls: library.selectedInOrder(picked)) }
                            .disabled(picked.isEmpty)
                    }
                    Spacer()
                    ExportMenu(title: "导出", urls: library.selectedInOrder(picked), exportTitle: library.sidebar?.title ?? "导出")
                    Spacer()
                    Button("废纸篓", systemImage: "trash", role: .destructive) {
                        library.trash(picked)
                        picked = []
                    }
                    .disabled(picked.isEmpty)
                }
            }
        }
        #endif
    }

    @ViewBuilder
    private func sheetMenu(_ urls: Set<URL>) -> some View {
        if urls.contains(where: ViewOnlyFiles.isViewOnly) {
            pageMenu(urls)
        } else if !urls.isEmpty {
            if urls.allSatisfy(library.isManaged) {
                Button("收藏 / 取消收藏", systemImage: "heart") { library.toggleFavorite(urls) }
                Button("关键词…", systemImage: "tag") { library.assigningKeywords = KeywordTarget(urls: library.selectedInOrder(urls)) }
                if library.canGlue(urls) {
                    Button("黏合", systemImage: "link") { library.glue(urls) }
                }
                if urls.contains(where: library.isGlued) {
                    Button("取消黏合", systemImage: "link.badge.plus") { library.unglue(urls) }
                }
                if urls.count >= 2 {
                    Button("合并成一篇…", systemImage: "arrow.triangle.merge") { library.mergeCandidate = urls }
                }
                Button("素材 / 取消素材", systemImage: "paperclip") { library.toggleMaterial(urls) }
                aiRoleMenu(urls)
                Button("复制", systemImage: "plus.square.on.square") { library.duplicate(urls) }
            }
            if urls.count == 1, let one = urls.first, HTMLPages.twin(of: one) != nil {
                Button(sideBySideTitle, systemImage: "rectangle.split.2x1") { library.showSideBySide(one) }
            }
            ExportMenu(title: "导出所选", urls: library.selectedInOrder(urls), exportTitle: urls.count == 1 ? (urls.first?.deletingPathExtension().lastPathComponent ?? "") : (library.sidebar?.title ?? "导出"))
            Divider()
            #if os(macOS)
            Button("在第二编辑器中打开", systemImage: "rectangle.split.2x1") { library.openInSecondEditor(urls) }
            #endif
            if supportsMultipleWindows {
                Button("在新窗口中打开", systemImage: "macwindow.badge.plus") {
                    library.prepareNewWindow(selecting: urls)
                    openWindow(id: LibraryWindow.id)
                }
                #if os(macOS)
                Button("在新标签页中打开", systemImage: "plus.rectangle.on.rectangle") {
                    library.prepareNewWindow(selecting: urls, asTab: true)
                    openWindow(id: LibraryWindow.id)
                }
                #endif
            }
            #if os(macOS)
            Button("在 Finder 中显示", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting(Array(urls)) }
            #endif
            Divider()
            if library.sidebar == .openFiles {
                Button("从列表移除（不删文件）", systemImage: "minus.circle") { library.trash(urls) }
            } else {
                Button("移到废纸篓", systemImage: "trash", role: .destructive) { library.trash(urls) }
            }
        }
    }

    /// 同名两版（汇报.md ↔ 汇报.html）：Mac 上左右并排，手机上跳过去
    private var sideBySideTitle: String {
        #if os(macOS)
        "和另一版并排看"
        #else
        "看另一版"
        #endif
    }

    /// 网页、PDF（只看）的右键菜单：没有收藏、关键词、黏合这些文稿才有的；删除进系统废纸篓（文稿库的废纸篓只收文稿）
    @ViewBuilder
    private func pageMenu(_ urls: Set<URL>) -> some View {
        let pages = library.selectedInOrder(urls).filter(ViewOnlyFiles.isViewOnly)
        let htmls = pages.filter(HTMLPages.isPage)
        let pdfs = pages.filter(PDFFiles.isPDF)
        if htmls.count == 1, let one = htmls.first, HTMLPages.twin(of: one) != nil {
            Button(sideBySideTitle, systemImage: "rectangle.split.2x1") { library.showSideBySide(one) }
        }
        #if os(macOS)
        if !htmls.isEmpty {
            Button("在浏览器中打开", systemImage: "safari") { htmls.forEach { NSWorkspace.shared.open($0) } }
        }
        if !pdfs.isEmpty {
            Button("在「预览」中打开", systemImage: "eye") { pdfs.forEach(PDFFiles.openInPreview) }
        }
        #endif
        if !htmls.isEmpty {
            Button("导入成文稿", systemImage: "square.and.arrow.down") { library.importFiles(htmls) }
                .disabled(library.root == nil)
        }
        #if os(macOS)
        Button("在 Finder 中显示", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting(pages) }
        #endif
        Divider()
        if library.sidebar == .openFiles {
            Button("从列表移除（不删文件）", systemImage: "minus.circle") { library.trash(urls) }
        } else {
            Button("移到废纸篓", systemImage: "trash", role: .destructive) { library.trashPages(pages) }
        }
    }

    /// 「AI 设定」：把选中的几篇标成背景设定 / 剧情线 / 角色设定与状态（右键直接标，每种可以几篇）。
    /// 问 AI 时这几篇都带上，AI 写完正文会顺手更新；标了的同时是素材
    @ViewBuilder
    private func aiRoleMenu(_ urls: Set<URL>) -> some View {
        if urls.allSatisfy({ $0.pathExtension.lowercased() == "md" }) {
            let current = library.aiRole(of: urls)
            let ordered = library.selectedInOrder(urls)
            Menu {
                ForEach(AIRole.allCases) { role in
                    Button {
                        library.setAIRole(current == role ? nil : role, for: ordered)
                    } label: {
                        Label("当\(role.title)", systemImage: current == role ? "checkmark" : role.symbol)
                    }
                }
                if library.hasAIRole(urls) {
                    Divider()
                    Button("不当设定了", systemImage: "xmark") { library.setAIRole(nil, for: ordered) }
                }
            } label: {
                Label("AI 设定", systemImage: "sparkles")
            }
        }
    }

    private func goalsButton(_ url: URL) -> some View {
        Button { library.showingGoals = .init(url: url) } label: { Label("目标与统计", systemImage: "chart.bar.xaxis") }
            .help("这个组的统计、组目标和写作历史")
    }

    /// 点一下新建文稿；按住（Mac 点旁边的箭头）还有「新建素材文稿」
    private var newSheetMenu: some View {
        Menu {
            Button("新建文稿", systemImage: "square.and.pencil") { library.newSheet() }
            Button("新建素材文稿", systemImage: "paperclip") { library.newSheet(material: true) }
            #if os(macOS)
            // 从模板新建原来是单独一个按钮，Mac 上并进这里
            if !library.templates.isEmpty {
                Divider()
                Menu("从模板新建", systemImage: "doc.on.doc") {
                    ForEach(library.templates, id: \.self) { t in
                        Button(t.deletingPathExtension().lastPathComponent) { library.newSheet(fromTemplate: t) }
                    }
                }
            }
            #endif
        } label: {
            Label("新建文稿", systemImage: "square.and.pencil")
        } primaryAction: {
            library.newSheet()
        }
        .disabled((library.root == nil && !library.isExternalContext) || library.sidebar == .openFiles
                  || library.currentFolder.map(library.isReadOnly) == true)
    }

    /// 项目里有「模板」组：从模板新建（拷一份到这个组最前面）
    private var templateMenu: some View {
        Menu {
            ForEach(library.templates, id: \.self) { t in
                Button(t.deletingPathExtension().lastPathComponent) { library.newSheet(fromTemplate: t) }
            }
        } label: {
            Label("从模板新建", systemImage: "doc.on.doc")
        }
        .help("从这个项目的「模板」组拷一篇过来")
    }

    /// 「⋯」：排序、目标与统计（Mac 上原来是两个单独的按钮，后来收进来）
    private var listMoreMenu: some View {
        Menu {
            if library.sortMode != nil {
                Section("排序") { sortItems }
            }
            if let url = library.currentFolder {
                Divider()
                Button("目标与统计…", systemImage: "chart.bar.xaxis") { library.showingGoals = .init(url: url) }
            }
        } label: {
            Label("更多", systemImage: "ellipsis")
        }
        .menuIndicator(.hidden)
        .help("排序、目标与统计")
    }

    @ViewBuilder
    private var sortItems: some View {
        let mode = library.sortMode ?? SortMode(by: .manual, descending: false)
        Picker("排序", selection: Binding(get: { mode.by }, set: { library.setSortMode(SortMode(by: $0, descending: mode.descending)) })) {
            Text("手动").tag(SortMode.By.manual)
            Text("标题").tag(SortMode.By.title)
            Text("修改日期").tag(SortMode.By.modified)
            Text("创建日期").tag(SortMode.By.created)
        }
        .pickerStyle(.inline)
        .labelsHidden()
        if mode.by != .manual {
            Toggle("倒序", isOn: Binding(get: { mode.descending }, set: { library.setSortMode(SortMode(by: mode.by, descending: $0)) }))
        }
    }

    private var sortMenu: some View {
        let mode = library.sortMode ?? SortMode(by: .manual, descending: false)
        return Menu {
            Picker("排序", selection: Binding(get: { mode.by }, set: { library.setSortMode(SortMode(by: $0, descending: mode.descending)) })) {
                Text("手动").tag(SortMode.By.manual)
                Text("标题").tag(SortMode.By.title)
                Text("修改日期").tag(SortMode.By.modified)
                Text("创建日期").tag(SortMode.By.created)
            }
            .pickerStyle(.inline)
            if mode.by != .manual {
                Toggle("倒序", isOn: Binding(get: { mode.descending }, set: { library.setSortMode(SortMode(by: mode.by, descending: $0)) }))
            }
        } label: {
            Label("排序", systemImage: "arrow.up.arrow.down")
        }
    }
}

/// 从 iCloud 下载的进度：进度条和「已下好 812 / 1062 个文件」。
struct CloudProgressView: View {
    let progress: CloudDownloads.Progress

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("正在从 iCloud 下载", systemImage: "icloud.and.arrow.down")
                .font(.subheadline)
            ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
            Text("已下好 \(progress.done) / \(progress.total) 个文件，下好的先显示出来")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.vertical, 2)
    }
}

struct SheetRow: View {
    let sheet: SheetItem
    /// 按创建日期排的组里显示创建日期（Ulysses §2.4），不然显示修改日期
    var showsCreated = false
    @AppStorage("previewLines") private var previewLines = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(sheet.preview.title.isEmpty ? "无标题" : sheet.preview.title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if PDFFiles.isPDF(sheet.url) {
                    Image(systemName: "doc.richtext").foregroundStyle(.secondary).font(.caption).help("PDF（只看）")
                } else if HTMLPages.isPage(sheet.url) {
                    // 网页
                    Image(systemName: "globe").foregroundStyle(.secondary).font(.caption).help("网页")
                } else if sheet.twin != nil {
                    // 有同名网页版（汇报.md ↔ 汇报.html）
                    Image(systemName: "globe.badge.chevron.backward").foregroundStyle(.secondary).font(.caption).help("有同名的网页版：右键「和另一版并排看」")
                } else if let role = sheet.meta.aiRole.flatMap(AIRole.init(rawValue:)) {
                    // AI 设定篇（也是素材）：显示它当的那种
                    Image(systemName: role.symbol).foregroundStyle(.secondary).font(.caption).help("AI 的\(role.title)")
                } else if sheet.meta.material {
                    Image(systemName: "paperclip").foregroundStyle(.secondary).font(.caption)
                }
                if sheet.meta.favorite { Image(systemName: "heart.fill").foregroundStyle(.pink).font(.caption) }
                if let g = sheet.goal { GoalRing(fraction: g.fraction, state: g.state) }
            }
            if sheet.inCloud {
                Label("正在从 iCloud 下载…", systemImage: "icloud.and.arrow.down")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if !sheet.preview.excerpt.isEmpty && previewLines > 0 {
                Text(sheet.preview.excerpt)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(previewLines)
            }
            HStack(spacing: 6) {
                Text(showsCreated && sheet.created != .distantPast ? sheet.created : sheet.modified, format: .dateTime.year().month().day())
                    .fixedSize()
                // 关键词多了不挤压日期、不撑宽这一行：放在一个不占宽度的底上，排不下的在右边截掉
                Text(" ").hidden()
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .leading) {
                        HStack(spacing: 6) {
                            ForEach(sheet.meta.keywords, id: \.self) { k in
                                KeywordChip(name: k).fixedSize()
                            }
                        }
                        .fixedSize()
                    }
                    .clipped()
            }
            .lineLimit(1)
            .font(.caption)
            .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .opacity(sheet.inCloud ? 0.6 : sheet.meta.material ? 0.75 : 1)
        // 黏着的一串：左边一条竖线连起来（和 Ulysses 一样）
        .overlay(alignment: .leading) {
            if let g = sheet.glue {
                Capsule()
                    .fill(Color.accentColor.opacity(0.6))
                    .frame(width: 3)
                    .padding(.top, g == .first ? 6 : -16)
                    .padding(.bottom, g == .last ? 6 : -16)
                    .offset(x: -11)
                    .accessibilityHidden(true)
            }
        }
    }
}

// MARK: - 废纸篓

struct TrashView: View {
    @Environment(LibraryModel.self) private var library

    /// 原来在哪：文稿库里的按相对路径，外部文件夹退回来的带上那个文件夹的名字
    private func origin(of item: TrashItem) -> String {
        let inLibrary = item.root.standardizedFileURL == library.root?.standardizedFileURL
        let base = inLibrary ? "文稿库" : item.root.lastPathComponent
        return item.originalFolder.isEmpty ? base : (inLibrary ? item.originalFolder : base + "/" + item.originalFolder)
    }
    @State private var confirmEmpty = false
    /// 要彻底删除的那一项（确认后才删）
    @State private var deleting: TrashItem?

    private var emptyTrashButton: some View {
        Button("清空", role: .destructive) { confirmEmpty = true }
            .disabled(library.trashItems.isEmpty)
    }

    var body: some View {
        List {
            ForEach(library.trashItems) { item in
                HStack {
                    Image(systemName: item.isFolder ? "folder" : "doc.text").foregroundStyle(.secondary)
                    VStack(alignment: .leading) {
                        Text(item.isFolder ? item.name : (item.name as NSString).deletingPathExtension).lineLimit(1)
                        Text("原在「\(origin(of: item))」· \(item.trashedAt.formatted(.dateTime.month().day().hour().minute()))")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Button("放回") { library.restore(item) }
                }
                .swipeActions {
                    Button("彻底删除", role: .destructive) { deleting = item }
                    Button("放回") { library.restore(item) }.tint(.blue)
                }
                .contextMenu {
                    Button("放回", systemImage: "arrow.uturn.backward") { library.restore(item) }
                    Button("彻底删除…", systemImage: "trash.slash", role: .destructive) { deleting = item }
                }
            }
        }
        .confirmationDialog("彻底删除真实文件？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { item in
            Button("删掉真实文件（不能恢复）", role: .destructive) { library.deleteFromTrash(item) }
        } message: { item in
            // 说清删的是磁盘上的文件，不只是 Folio 里不显示
            Text("「\(item.isFolder ? item.name : (item.name as NSString).deletingPathExtension)」会从磁盘上真正删掉，Finder 和 iCloud 里也会没有，Ithaca 救不回来。")
        }
        .navigationTitle("废纸篓")
        .overlay {
            if library.trashItems.isEmpty { ContentUnavailableView("废纸篓是空的", systemImage: "trash") }
        }
        #if os(macOS)
        .toolbar(id: "folio.main") {
            ToolbarItem(id: "emptyTrash") { emptyTrashButton }
        }
        #else
        .toolbar {
            ToolbarItem { emptyTrashButton }
        }
        #endif
        .confirmationDialog("清空废纸篓，删掉真实文件？", isPresented: $confirmEmpty) {
            Button("删掉这 \(library.trashItems.count) 项真实文件（不能恢复）", role: .destructive) { library.emptyTrash() }
        } message: {
            Text("废纸篓里的 \(library.trashItems.count) 项会从磁盘上真正删掉，Finder 和 iCloud 里也会没有，Ithaca 救不回来。")
        }
    }
}
