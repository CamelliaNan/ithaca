import FolioKit
import Foundation

/// 从外面来的动作（folio:// 链接、快捷指令）出错：folio:// 回给 x-error 的 errorCode / errorMessage，快捷指令里显示成错误。
enum FolioActionError: LocalizedError {
    case badRequest(String)
    case noLibrary
    case notFound(String)
    /// 在归档了的项目里（只读）
    case readOnly(String)
    /// 开着密码锁、现在锁着：不往外读正文
    case locked
    /// 在私密组里、锁着
    case privateLocked(String)

    var code: String {
        switch self {
        case .badRequest: "bad-request"
        case .noLibrary: "no-library"
        case .notFound: "not-found"
        case .readOnly: "read-only"
        case .locked: "locked"
        case .privateLocked: "private-locked"
        }
    }

    var errorDescription: String? {
        switch self {
        case .badRequest(let why): why
        case .noLibrary: "还没选文稿库"
        case .notFound(let id): "文稿库里找不到「\(id)」"
        case .readOnly(let project): "「\(project)」已经归档了，里面只读。要改的话先在 Ithaca 里恢复它。"
        case .locked: "Ithaca 开着密码锁，现在锁着。先打开 Ithaca 解锁，再读。"
        case .privateLocked(let name): "「\(name)」在私密组里，锁着。先在 Ithaca 里解锁那个组。"
        }
    }

    init(_ e: FolioURL.ParseError) {
        switch e {
        case .unknownAction(let a): self = .badRequest("Ithaca 不认识这个动作：\(a)")
        case .missing(let k): self = .badRequest("链接里缺了 \(k)")
        }
    }
}

/// 打开 Folio 后要在窗口里做的（打开一篇、一个组、搜索）：有窗口马上做，还没有窗口（冷启动）就等第一个窗口出来时做。
enum LaunchAction {
    case sheet(URL)
    case folder(URL)
    case search(String)
    /// 侧栏的「全部」「近 7 天」「收藏」
    case list(SidebarItem)
}

/// folio:// 和快捷指令共用的：按相对路径找文稿 / 分组，新建、追加、新建分组（写完让开着的编辑器换上新内容），在窗口里打开。
/// 文稿、分组都用相对文稿库的路径认（`小说/卷一/第一章.md`，.md 可省），返回的 id 也是它。
extension LibraryCore {
    func libraryRoot() throws -> URL {
        guard let root else { throw FolioActionError.noLibrary }
        return root
    }

    /// 相对路径 → 文稿（得是存在的文件）。挪到了别的组的（文稿库里只有一篇同名的）也认得出来，和内部链接一样；改了标题（文件名）的认不出。
    func sheet(_ id: String) throws -> URL {
        let root = try libraryRoot()
        guard let url = FolioURL.resolve(id, in: root, sheet: true) else { throw FolioActionError.notFound(id) }
        if Self.isFile(url) { return url }
        if let moved = findMoved(url) { return moved }
        throw FolioActionError.notFound(id)
    }

    /// 相对路径 → 分组（nil、空着是文稿库最外层）。
    func folder(_ id: String?) throws -> URL {
        let root = try libraryRoot()
        guard let id, !id.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")).isEmpty else { return root }
        guard let url = FolioURL.resolve(id, in: root, sheet: false), Self.isFolder(url) else { throw FolioActionError.notFound(id) }
        return url
    }

    func identifier(of url: URL) -> String {
        root.map { FolioURL.identifier(of: url, in: $0) } ?? url.lastPathComponent
    }

    /// 新建一篇：folder nil 就进收件箱；文件名跟着第一行走（编辑器里新建的是关掉时改名，这里写完就是定稿）。
    func createSheet(text: String, in folder: URL?, keywords: [String] = [], material: Bool = false) throws -> URL {
        let store = LibraryStore(root: try libraryRoot())
        let folder = try folder ?? store.inbox()
        try checkWritable(folder)
        try checkNotHidden(folder)
        var url = try store.createSheet(in: folder, text: text)
        url = try store.renameSheetToTitle(url, title: SheetPreview(text: text).title)
        let keywords = keywords.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !keywords.isEmpty { try store.addKeywords(keywords, to: [url]) }
        if material { try store.updateSheetMeta(url) { $0["material"] = true } }
        wroteFiles([url])
        return url
    }

    /// 往一篇里加字（开头或末尾，另起一行）。开着这篇的编辑器先存盘，追加在最新的字后面；写完它看到的是磁盘上的新内容。
    func insert(_ text: String, into url: URL, at position: FolioURL.Position) throws {
        try checkWritable(url)
        try checkNotHidden(url)
        flushEditors()
        let old = try CoordinatedText.read(url)
        try CoordinatedText.write(FolioURL.inserting(text, into: old, at: position), to: url)
        wroteFiles([url])
    }

    func createGroup(name: String, in parent: URL?) throws -> URL {
        let root = try libraryRoot()
        let parent = parent ?? root
        try checkWritable(parent)
        let url = try LibraryStore(root: root).createFolder(in: parent, name: name)
        reloadTree()
        return url
    }

    /// 读一篇的全文。开着密码锁、现在锁着就不读（锁只是界面上的，但从快捷指令把正文读走不该绕过它）。
    func readSheet(_ url: URL, lock: AppLock?) throws -> String {
        if let lock, lock.enabled && lock.isLocked { throw FolioActionError.locked }
        try checkNotHidden(url)
        return try CoordinatedText.read(url)
    }

    /// 在窗口里打开 / 搜索：有窗口就在最近用的那个里做，没有就等第一个窗口出来。
    func show(_ action: LaunchAction) {
        if let w = activeWindow ?? allWindows.first {
            w.show(action)
        } else {
            pendingLaunch = action
        }
    }

    /// 导进来的一篇存进 folder（nil 就是收件箱）：快捷指令「导入文件」用。
    func importSheet(_ sheet: ImportedSheet, into folder: URL?, name: String) throws -> URL {
        let store = LibraryStore(root: try libraryRoot())
        let folder = try folder ?? store.inbox()
        try checkWritable(folder)
        let url = try store.importSheet(sheet, into: folder, name: name)
        wroteFiles([url])
        return url
    }

    func checkWritableForMCP(_ url: URL) throws { try checkWritable(url) }

    /// 私密组锁着：不读不写
    func checkNotHidden(_ url: URL) throws {
        if isHidden(url) { throw FolioActionError.privateLocked(url.deletingPathExtension().lastPathComponent) }
    }

    /// 直接看磁盘上的项目设置（快捷指令在后台把 Folio 叫起来时，侧栏的树可能还没读完）。
    private func checkWritable(_ url: URL) throws {
        let store = LibraryStore(root: try libraryRoot())
        guard store.isArchived(url) else { return }
        throw FolioActionError.readOnly(store.projectFolder(containing: url)?.lastPathComponent ?? "")
    }

    static func isFile(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
    }

    static func isFolder(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}

extension LibraryModel {
    func show(_ action: LaunchAction) {
        switch action {
        case .sheet(let url):
            reveal(url, jumpTo: nil)
        case .folder(let url):
            if url.standardizedFileURL == root?.standardizedFileURL {
                sidebar = .all
            } else {
                expandedFolders.insert(url.deletingLastPathComponent())
                sidebar = .folder(url)
            }
        case .search(let query):
            quickOpenQuery = query
            isQuickOpenPresented = true
        case .list(let item):
            sidebar = item
        }
    }
}
