import Foundation

/// 废纸篓里的一项。
public struct TrashItem: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var isFolder: Bool
    /// 原来所在的文件夹，相对文稿库根。
    public var originalFolder: String
    public var trashedAt: Date
    /// 哪份废纸篓（文稿库的、或某个外部文件夹自己的）
    public var root: URL = URL(fileURLWithPath: "/")
}

/// 文稿库的增删改移。只动 Folio 自己的文稿库：顺序和附注写在各文件夹的 .folio.json，删除进 .folio-trash（能恢复）。
/// 文件操作都过 NSFileCoordinator，和 iCloud 同步、别的进程不打架。
public final class LibraryStore {
    public let root: URL
    static let trashFolderName = ".folio-trash"
    static let untitled = "无标题"

    public init(root: URL) {
        self.root = root
    }

    // MARK: - 新建

    /// 新文稿排在这个文件夹的最前面（和 Ulysses 一样）。
    public func createSheet(in folder: URL, text: String = "") throws -> URL {
        let url = folder.appendingPathComponent(Naming.unique(Self.untitled, ext: "md", in: folder))
        try FileOps.write(Data(text.utf8), to: url)
        try editManifest(folder) { m in
            var order = try visibleOrder(folder, manifest: m)
            order.removeAll { $0 == url.lastPathComponent }
            order.insert(url.lastPathComponent, at: 0)
            m["order"] = order
        }
        return url
    }

    /// 新分组排在分组的最后。
    public func createFolder(in folder: URL, name: String) throws -> URL {
        let url = folder.appendingPathComponent(Naming.unique(Naming.safe(name, fallback: "新分组"), ext: nil, in: folder), isDirectory: true)
        try FileOps.createDirectory(url)
        try editManifest(folder) { m in
            var order = try visibleOrder(folder, manifest: m)
            let key = url.lastPathComponent + "/"
            order.removeAll { $0 == key }
            let lastFolder = order.lastIndex { $0.hasSuffix("/") } ?? -1
            order.insert(key, at: lastFolder + 1)
            m["order"] = order
        }
        return url
    }

    // MARK: - 改名 / 附注

    /// 文件名跟着第一行标题走。标题没变（含「无标题 (2)」这类编号）就不动。
    @discardableResult
    public func renameSheetToTitle(_ url: URL, title: String) throws -> URL {
        let folder = url.deletingLastPathComponent()
        let base = Naming.safe(title, fallback: Self.untitled)
        let stem = url.deletingPathExtension().lastPathComponent
        if stem == base || Naming.isNumbered(stem, of: base) { return url }
        let newName = Naming.unique(base, ext: "md", in: folder)
        let dest = folder.appendingPathComponent(newName)
        try FileOps.move(url, to: dest)
        try editManifest(folder) { m in
            var order = try visibleOrder(folder, manifest: m, renaming: (url.lastPathComponent, newName))
            if !order.contains(newName) { order.insert(newName, at: 0) }
            m["order"] = order
            var sheets = m["sheets"] as? [String: Any] ?? [:]
            if let meta = sheets.removeValue(forKey: url.lastPathComponent) { sheets[newName] = meta }
            m["sheets"] = sheets
            if m["glued"] != nil { m["glued"] = Self.renaming(Self.clusters(m), url.lastPathComponent, to: newName) }
        }
        updateReferences(after: [(url, dest)])
        return dest
    }

    /// 分组改名，位置不变。
    @discardableResult
    public func renameFolder(_ url: URL, to name: String) throws -> URL {
        let parent = url.deletingLastPathComponent()
        let base = Naming.safe(name, fallback: url.lastPathComponent)
        if base == url.lastPathComponent { return url }
        let newName = Naming.unique(base, ext: nil, in: parent)
        let dest = parent.appendingPathComponent(newName, isDirectory: true)
        try FileOps.move(url, to: dest)
        try editManifest(parent) { m in
            m["order"] = try visibleOrder(parent, manifest: m, renaming: (url.lastPathComponent + "/", newName + "/"))
            // 「项目」栏的顺序按名字记：最外层的组改了名跟着改
            if parent.standardizedFileURL == root.standardizedFileURL, var po = m["projectOrder"] as? [String], let i = po.firstIndex(of: url.lastPathComponent) {
                po[i] = newName
                m["projectOrder"] = po
            }
        }
        updateReferences(after: [(url, dest)])
        return dest
    }

    /// 改一篇的附注 / 关键字 / 目标（存在所在文件夹的 .folio.json，不进正文）。
    public func updateSheetMeta(_ url: URL, _ mutate: (inout [String: Any]) -> Void) throws {
        let folder = url.deletingLastPathComponent()
        try editManifest(folder) { m in
            var sheets = m["sheets"] as? [String: Any] ?? [:]
            var meta = sheets[url.lastPathComponent] as? [String: Any] ?? [:]
            mutate(&meta)
            sheets[url.lastPathComponent] = meta.isEmpty ? nil : meta
            m["sheets"] = sheets
        }
    }

    public func sheetMeta(_ url: URL) -> [String: Any] {
        let m = readManifest(url.deletingLastPathComponent())
        return (m["sheets"] as? [String: Any])?[url.lastPathComponent] as? [String: Any] ?? [:]
    }

    // MARK: - AI「你的话」

    /// 作者长期告诉 AI 的话（「这本书第一人称」），按组存在组的 .folio.json 里（项目就是项目那层的组）。
    public func aiNotes(of folder: URL) -> String {
        readManifest(folder)["aiNotes"] as? String ?? ""
    }

    public func setAINotes(_ notes: String, of folder: URL) throws {
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        try editManifest(folder) { m in m["aiNotes"] = trimmed.isEmpty ? nil : trimmed }
    }

    /// 旧版的长篇四层：记在组（项目）上，每种一篇（种类 → 相对这个组的路径）。只读、改设定时搬到各篇自己身上（migrateAIRoles）
    public func aiRoles(of folder: URL) -> [String: String] {
        readManifest(folder)["aiRoles"] as? [String: String] ?? [:]
    }

    /// 长篇四层：一篇当哪种设定（background 背景设定 / storyline 剧情线 / characters 角色设定与状态）记在这篇自己的附注里，
    /// 跟着改名搬家走；每种可以有好几篇。标了的同时是素材（导出整个组、字数统计都跳过），不当了素材也去掉。
    public func setAIRole(_ role: String?, for sheet: URL) throws {
        try updateSheetMeta(sheet) { m in
            m["aiRole"] = role
            m["material"] = role == nil ? nil : true
        }
    }

    /// 某篇问 AI 时带哪些设定篇（种类 → 几篇，按组里的顺序）：从它所在的组往上找，哪一层底下有标了设定的篇就用那一层底下的全部，
    /// 最高到项目那层（不在项目里就是最外层的组）。设定放得离正文越近越优先：一个项目里放了几个故事、各有各的设定也不串。
    public func aiRoleSheets(for sheet: URL) -> [String: [URL]] {
        let boundary = aiBoundary(for: sheet).standardizedFileURL.path
        let all = aiRoleSheets(under: URL(fileURLWithPath: boundary, isDirectory: true))
        guard !all.isEmpty else { return [:] }
        var folder = sheet.deletingLastPathComponent().standardizedFileURL.path
        while true {
            let hits = all.filter { $0.url.standardizedFileURL.path.hasPrefix(folder + "/") }
            if !hits.isEmpty {
                var result: [String: [URL]] = [:]
                for h in hits { result[h.role, default: []].append(h.url) }
                return result
            }
            guard folder.count > boundary.count, folder.hasPrefix(boundary) else { return [:] }
            folder = (folder as NSString).deletingLastPathComponent
        }
    }

    /// 找设定篇最高找到哪一层：项目那层；不在项目里就是最外层的组；文稿库根上的篇就是它自己所在的文件夹
    public func aiBoundary(for sheet: URL) -> URL {
        if let p = projectFolder(containing: sheet) { return p }
        let base = root.standardizedFileURL.pathComponents
        let parts = sheet.standardizedFileURL.pathComponents
        guard parts.starts(with: base), parts.count > base.count + 1 else { return sheet.deletingLastPathComponent() }
        return root.appendingPathComponent(parts[base.count], isDirectory: true)
    }

    /// 一个组底下标了设定的篇（按顺序；每个文件夹的 .folio.json 只读一次）。旧版记在组上的也算（还没搬的）
    func aiRoleSheets(under folder: URL) -> [(url: URL, role: String)] {
        var result: [(url: URL, role: String)] = []
        func walk(_ f: URL) {
            guard let c = try? LibraryScanner.contents(of: f) else { return }
            let m = readManifest(f)
            let metas = m["sheets"] as? [String: Any] ?? [:]
            for s in c.sheets {
                if let role = (metas[s.lastPathComponent] as? [String: Any])?["aiRole"] as? String { result.append((s, role)) }
            }
            for (role, path) in (m["aiRoles"] as? [String: String] ?? [:]).sorted(by: { $0.key < $1.key }) {
                let url = f.appendingPathComponent(path)
                guard FileManager.default.fileExists(atPath: url.path),
                      !result.contains(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) else { continue }
                result.append((url, role))
            }
            for sub in c.folders { walk(sub) }
        }
        walk(folder)
        return result
    }

    /// 旧版记在组上的 aiRoles 搬到各篇自己的附注里（改设定时顺手做一次；那篇已经标了别的就不动它）
    public func migrateAIRoles(under folder: URL) throws {
        func walk(_ f: URL) throws {
            guard let c = try? LibraryScanner.contents(of: f) else { return }
            let legacy = aiRoles(of: f)
            if !legacy.isEmpty {
                for (role, path) in legacy {
                    let url = f.appendingPathComponent(path)
                    guard FileManager.default.fileExists(atPath: url.path), sheetMeta(url)["aiRole"] == nil else { continue }
                    try updateSheetMeta(url) { $0["aiRole"] = role }
                }
                try editManifest(f) { $0["aiRoles"] = nil }
            }
            for sub in c.folders { try walk(sub) }
        }
        try walk(folder)
    }

    // MARK: - 排序方式 / 收件箱

    public func sortMode(of folder: URL) -> SortMode {
        SortMode(readManifest(folder)["sort"] as? [String: Any])
    }

    public func setSortMode(_ mode: SortMode, of folder: URL) throws {
        try editManifest(folder) { m in
            if m["order"] == nil { m["order"] = try visibleOrder(folder, manifest: m) }
            m["sort"] = mode == .manual ? nil : mode.dictionary
        }
    }

    public static let inboxName = "收件箱"

    /// 文库根下的「收件箱」：从「全部 / 近 7 天 / 收藏」里新建的文稿进这里。没有就建，排在分组最前。
    public func inbox() throws -> URL {
        let url = root.appendingPathComponent(Self.inboxName, isDirectory: true)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        try FileOps.createDirectory(url)
        try editManifest(root) { m in
            var order = try visibleOrder(root, manifest: m)
            order.removeAll { $0 == Self.inboxName + "/" }
            order.insert(Self.inboxName + "/", at: 0)
            m["order"] = order
        }
        return url
    }

    // MARK: - 排序 / 移动

    /// 把一篇放到 folder 的第 index 篇（同文件夹就是拖动排序）。附注跟着走，重名自动编号。
    @discardableResult
    public func moveSheet(_ url: URL, to folder: URL, at index: Int) throws -> URL {
        let source = url.deletingLastPathComponent()
        let sameFolder = source.standardizedFileURL == folder.standardizedFileURL
        var dest = url
        var meta: Any?

        var images: (forSheet: [(URL, URL)], moved: [(URL, URL)]) = ([], [])
        var text: String?
        if !sameFolder {
            meta = (readManifest(source)["sheets"] as? [String: Any])?[url.lastPathComponent]
            dest = folder.appendingPathComponent(Naming.unique(url.deletingPathExtension().lastPathComponent, ext: "md", in: folder))
            // 图片跟着走（存在文稿旁边的 assets/ 里，搬过去才不会断）
            text = try? CoordinatedText.read(url)
            if let text { images = try carryImages(of: url, text: text, to: folder) }
            try FileOps.move(url, to: dest)
            try editManifest(source) { m in
                m["order"] = try visibleOrder(source, manifest: m)
                var sheets = m["sheets"] as? [String: Any] ?? [:]
                sheets[url.lastPathComponent] = nil
                m["sheets"] = sheets
                if m["glued"] != nil { Self.setClusters(&m, Self.runs(Self.clusters(m), removing: [url.lastPathComponent])) }
            }
        }
        try editManifest(folder) { m in
            m["order"] = Self.keepTogether(try insert(dest.lastPathComponent, at: index, into: visibleOrder(folder, manifest: m)),
                                           clusters: Self.clusters(m))
            if let meta {
                var sheets = m["sheets"] as? [String: Any] ?? [:]
                sheets[dest.lastPathComponent] = meta
                m["sheets"] = sheets
            }
        }
        if !sameFolder {
            // 这篇自己的相对链接和图片按新位置重算，再改别的篇里指向它（和搬走的图片）的
            let own = images.forSheet + [(url.standardizedFileURL, dest.standardizedFileURL)]
            var rewritten: [URL] = []
            if let text, let new = SheetLinks.rewrite(text, from: url, to: dest, moved: { Self.map($0, own) }) {
                try FileOps.write(Data(new.utf8), to: dest, keepingModificationDate: true)
                rewritten.append(dest)
                LinkIndex.shared.invalidate([dest])
            }
            let others = updateReferences(after: [(url, dest)] + images.moved, skipping: [dest])
            if !rewritten.isEmpty && others.isEmpty {
                NotificationCenter.default.post(name: Self.referencesRewritten, object: root, userInfo: ["urls": rewritten])
            }
        }
        return dest
    }

    /// 复制一篇，副本紧跟在原文后面，附注一起复制。
    @discardableResult
    public func duplicateSheet(_ url: URL) throws -> URL {
        let folder = url.deletingLastPathComponent()
        let copy = folder.appendingPathComponent(Naming.unique(url.deletingPathExtension().lastPathComponent, ext: "md", in: folder))
        try FileOps.write(FileOps.read(url), to: copy)
        let meta = (readManifest(folder)["sheets"] as? [String: Any])?[url.lastPathComponent]
        try editManifest(folder) { m in
            var order = try visibleOrder(folder, manifest: m)
            order.removeAll { $0 == copy.lastPathComponent }
            let i = order.firstIndex(of: url.lastPathComponent).map { $0 + 1 } ?? order.count
            order.insert(copy.lastPathComponent, at: i)
            m["order"] = order
            if let meta {
                var sheets = m["sheets"] as? [String: Any] ?? [:]
                sheets[copy.lastPathComponent] = meta
                m["sheets"] = sheets
            }
        }
        return copy
    }

    /// 侧栏里把一个分组拖到同一层的另一个分组上：排到它前面。不同层的不管。
    public func moveFolder(_ folder: URL, before target: URL) throws {
        let parent = folder.deletingLastPathComponent()
        guard parent.standardizedFileURL == target.deletingLastPathComponent().standardizedFileURL,
              folder.standardizedFileURL != target.standardizedFileURL else { return }
        let (a, b) = (folder.lastPathComponent + "/", target.lastPathComponent + "/")
        try editManifest(parent) { m in
            var order = try visibleOrder(parent, manifest: m)
            guard order.contains(b) else { return }
            order.removeAll { $0 == a }
            order.insert(a, at: order.firstIndex(of: b) ?? 0)
            m["order"] = order
        }
    }

    /// 侧栏里把一个分组放进另一个组（或同一个父组里换位置）：index 是在父组的分组里排第几（nil 排最后）。
    /// 跨组是真的搬文件夹（链接跟着改、各处 .folio.json 跟着记）；同一个父组只换顺序。返回搬完后的位置。
    @discardableResult
    public func moveFolder(_ folder: URL, into parent: URL, at index: Int?) throws -> URL {
        let oldParent = folder.deletingLastPathComponent()
        let sameParent = oldParent.standardizedFileURL == parent.standardizedFileURL
        // 搬的是这份体系的根自己（外部文件夹挂进来那一层搬进别的组）：它外面那个文件夹不归 Folio 管，不往那里写 .folio.json
        let movingRoot = folder.standardizedFileURL.path == root.standardizedFileURL.path
        var dest = folder
        if !sameParent {
            // 不能放进自己或自己的子组里
            let p = parent.standardizedFileURL.path, f = folder.standardizedFileURL.path
            guard p != f, !p.hasPrefix(f + "/") else { return folder }
            dest = parent.appendingPathComponent(Naming.unique(folder.lastPathComponent, ext: nil, in: parent), isDirectory: true)
            try FileOps.move(folder, to: dest)
            if !movingRoot {
                try editManifest(oldParent) { m in
                    m["order"] = try visibleOrder(oldParent, manifest: m)
                    if var po = m["projectOrder"] as? [String] { po.removeAll { $0 == folder.lastPathComponent }; m["projectOrder"] = po.isEmpty ? nil : po }
                }
            }
        }
        let key = dest.lastPathComponent + "/"
        try editManifest(parent) { m in
            var order = try visibleOrder(parent, manifest: m)
            order.removeAll { $0 == key }
            var folders = order.filter { $0.hasSuffix("/") }
            let sheets = order.filter { !$0.hasSuffix("/") }
            folders.insert(key, at: max(0, min(index ?? folders.count, folders.count)))
            m["order"] = folders + sheets
        }
        // 整个根搬走：里面的链接都是相对的，照样好用；别处没有指向它的
        if !sameParent && !movingRoot { updateReferences(after: [(folder, dest)]) }
        return dest
    }

    /// 侧栏「项目」栏的顺序（存文稿库根的 .folio.json）：文稿库最外层的组按名字，外部文件夹挂进来那一层也按名字，两种能混着排。
    /// 没列进去的接在后面。
    public func projectOrder() -> [String] {
        readManifest(root)["projectOrder"] as? [String] ?? []
    }

    public func setProjectOrder(_ names: [String]) throws {
        try editManifest(root) { $0["projectOrder"] = names.isEmpty ? nil : names }
    }

    /// 拖动排序后把这个组里文稿的完整顺序写回（分组顺序不动）。
    public func setSheetOrder(_ names: [String], in folder: URL) throws {
        try editManifest(folder) { m in
            let current = try visibleOrder(folder, manifest: m)
            let folders = current.filter { $0.hasSuffix("/") }
            let rest = current.filter { !$0.hasSuffix("/") && !names.contains($0) }
            m["order"] = Self.keepTogether(folders + names.filter(current.contains) + rest, clusters: Self.clusters(m))
        }
    }

    // MARK: - 废纸篓

    struct TrashRecord: Codable {
        var id: String
        var name: String
        var isFolder: Bool
        var originalFolder: String
        var index: Int
        var trashedAt: Date
        var meta: Data?
    }

    var trashFolder: URL { root.appendingPathComponent(Self.trashFolderName) }
    var trashIndex: URL { trashFolder.appendingPathComponent("index.json") }

    public func trash(_ url: URL) throws {
        let folder = url.deletingLastPathComponent()
        let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        let key = url.lastPathComponent + (isFolder ? "/" : "")
        let m = readManifest(folder)
        let visible = try visibleOrder(folder, manifest: m).filter { $0.hasSuffix("/") == isFolder }
        let meta = ((m["sheets"] as? [String: Any])?[url.lastPathComponent]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        let record = TrashRecord(
            id: UUID().uuidString,
            name: url.lastPathComponent,
            isFolder: isFolder,
            originalFolder: relativePath(of: folder),
            index: visible.firstIndex(of: key) ?? 0,
            trashedAt: Date(),
            meta: meta
        )
        let slot = trashFolder.appendingPathComponent(record.id)
        try FileOps.createDirectory(slot)
        try FileOps.move(url, to: slot.appendingPathComponent(record.name))
        try editManifest(folder) { m in
            m["order"] = try visibleOrder(folder, manifest: m)
            var sheets = m["sheets"] as? [String: Any] ?? [:]
            sheets[url.lastPathComponent] = nil
            m["sheets"] = sheets
            if m["glued"] != nil { Self.setClusters(&m, Self.runs(Self.clusters(m), removing: [url.lastPathComponent])) }
        }
        try saveTrash(loadTrash() + [record])
    }

    /// 外部文件夹里的删除：进系统废纸篓（Mac 的废纸篓、iCloud 云盘的「最近删除」，能找回），不建 .folio-trash（那可能是别人的 git 仓库）；
    /// 所在文件夹清单里这一条（顺序、附注、黏合）一起去掉。文件夹也能删。
    /// 系统不给进废纸篓的地方（手机上 App 自己的容器里就是这样）退回 Folio 自己的废纸篓（这个外部文件夹根下的 .folio-trash）。
    public func trashToSystem(_ url: URL) throws {
        let folder = url.deletingLastPathComponent()
        do {
            try PlainFiles.trash(url)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFeatureUnsupportedError {
            try trash(url)
            return
        }
        try forget(url, in: folder)
    }

    /// 文件已经不在了（删了、别处挪走了）：清单里这一条去掉。文件夹没有清单就什么都不做。
    public func forget(_ url: URL, in folder: URL) throws {
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(Self.manifestName).path) else { return }
        try editManifest(folder) { m in
            m["order"] = try visibleOrder(folder, manifest: m)
            var sheets = m["sheets"] as? [String: Any] ?? [:]
            sheets[url.lastPathComponent] = nil
            m["sheets"] = sheets
            if m["glued"] != nil { Self.setClusters(&m, Self.runs(Self.clusters(m), removing: [url.lastPathComponent])) }
        }
    }

    /// 文件里只有空白（空格、换行）或者是空的。
    public static func isBlank(_ url: URL) -> Bool {
        guard let data = try? FileOps.read(url), let text = String(data: data, encoding: .utf8) else { return false }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 新建了、一个字没写就离开的文稿：直接删掉，不进废纸篓（里面本来什么都没有），顺序、附注里那一条也去掉。
    /// 文件里有一个字就不删，返回 false。
    @discardableResult
    public func discardBlankSheet(_ url: URL) throws -> Bool {
        guard try Self.removeBlankFile(url) else { return false }
        try forget(url, in: url.deletingLastPathComponent())
        return true
    }

    /// 只删文件（外部文件夹里这次新建的空白文稿：那里不写 .folio.json）。有一个字就不删，返回 false。
    @discardableResult
    public static func removeBlankFile(_ url: URL) throws -> Bool {
        guard isBlank(url) else { return false }
        try FileOps.remove(url)
        return true
    }

    public func trashedItems() -> [TrashItem] {
        loadTrash().map {
            TrashItem(id: $0.id, name: $0.name, isFolder: $0.isFolder, originalFolder: $0.originalFolder, trashedAt: $0.trashedAt, root: root)
        }
    }

    /// 放回原处、原位置；原来的分组没了就放回文稿库根。
    @discardableResult
    public func restore(_ item: TrashItem) throws -> URL {
        var records = loadTrash()
        guard let i = records.firstIndex(where: { $0.id == item.id }) else { throw CocoaError(.fileNoSuchFile) }
        let r = records[i]
        var folder = root
        for part in r.originalFolder.split(separator: "/") { folder.appendPathComponent(String(part), isDirectory: true) }
        if !FileManager.default.fileExists(atPath: folder.path) { folder = root }

        let stem = r.isFolder ? r.name : (r.name as NSString).deletingPathExtension
        let dest = folder.appendingPathComponent(Naming.unique(stem, ext: r.isFolder ? nil : "md", in: folder), isDirectory: r.isFolder)
        let slot = trashFolder.appendingPathComponent(r.id)
        try FileOps.move(slot.appendingPathComponent(r.name), to: dest)
        try? FileOps.remove(slot)
        try editManifest(folder) { m in
            var order = try visibleOrder(folder, manifest: m)
            let key = dest.lastPathComponent + (r.isFolder ? "/" : "")
            order.removeAll { $0 == key }
            var group = order.filter { $0.hasSuffix("/") == r.isFolder }
            group.insert(key, at: min(r.index, group.count))
            let others = order.filter { $0.hasSuffix("/") != r.isFolder }
            m["order"] = r.isFolder ? group + others : others + group
            if let data = r.meta, let meta = try? JSONSerialization.jsonObject(with: data) {
                var sheets = m["sheets"] as? [String: Any] ?? [:]
                sheets[dest.lastPathComponent] = meta
                m["sheets"] = sheets
            }
        }
        records.remove(at: i)
        try saveTrash(records)
        let original = (r.originalFolder.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1), isDirectory: true) })
            .appendingPathComponent(r.name, isDirectory: r.isFolder)
        updateReferences(after: [(original, dest)])
        return dest
    }

    /// 废纸篓里的一项彻底删掉（Ulysses「彻底删除」）：真正删除，只在用户在 App 里确认后调用。
    public func deleteFromTrash(_ item: TrashItem) throws {
        var records = loadTrash()
        // id 是 Folio 自己生成的 UUID；别的（空的、带 ..）一律不删，免得删到废纸篓外面
        guard UUID(uuidString: item.id) != nil, let i = records.firstIndex(where: { $0.id == item.id }) else { throw CocoaError(.fileNoSuchFile) }
        let slot = trashFolder.appendingPathComponent(records[i].id)
        if FileManager.default.fileExists(atPath: slot.path) { try FileOps.remove(slot) }
        records.remove(at: i)
        try saveTrash(records)
    }

    /// 清空废纸篓：真正删除，只在用户在 App 里确认后调用。
    public func emptyTrash() throws {
        if FileManager.default.fileExists(atPath: trashFolder.path) { try FileOps.remove(trashFolder) }
    }

    private func loadTrash() -> [TrashRecord] {
        guard let data = try? FileOps.read(trashIndex) else { return [] }
        return (try? Self.decoder.decode([TrashRecord].self, from: data)) ?? []
    }

    private func saveTrash(_ records: [TrashRecord]) throws {
        try FileOps.createDirectory(trashFolder)
        try FileOps.write(Self.encoder.encode(records), to: trashIndex)
    }

    // MARK: - .folio.json

    static let manifestName = LibraryScanner.manifestName
    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    func readManifest(_ folder: URL) -> [String: Any] {
        let file = folder.appendingPathComponent(Self.manifestName)
        // 列表、侧栏显示用的读取不等 iCloud 下载（CloudDownloads.localOnly）：还没下下来就先当空的，下好了再重读；
        // 也不走文件协调（手机上开着文件监视时，协调读一次要绕一圈，几百个组读下来很慢）。写的时候都是整个换掉，读到的要么是旧的要么是新的
        if CloudDownloads.localOnly && CloudDownloads.isPlaceholder(file) { return [:] }
        guard let data = CloudDownloads.localOnly ? try? Data(contentsOf: file) : try? FileOps.read(file),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    /// 读改写一个文件夹的 manifest；不认识的字段原样留着。总是协调着读、等它从 iCloud 下好；
    /// 读不出来（下载失败、内容坏了）就报错、不写——拿空的盖上去，顺序、附注、黏合、项目设置就全没了。没有这个文件才从空的开始。
    /// 整个过程（含 edit 里再读的）都不走 localOnly。
    func editManifest(_ folder: URL, _ edit: (inout [String: Any]) throws -> Void) throws {
        try CloudDownloads.$localOnly.withValue(false) {
            var m = try readManifestForEdit(folder)
            try edit(&m)
            let data = try JSONSerialization.data(withJSONObject: m, options: [.prettyPrinted, .sortedKeys])
            try FileOps.write(data, to: folder.appendingPathComponent(Self.manifestName))
        }
    }

    func readManifestForEdit(_ folder: URL) throws -> [String: Any] {
        let file = folder.appendingPathComponent(Self.manifestName)
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        let data = try FileOps.read(file)
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
        return obj
    }

    /// 现在列表里看到的顺序（文件夹带 /）。renaming：刚改过名的那篇在顺序里换成新名字。
    func visibleOrder(_ folder: URL, manifest m: [String: Any], renaming: (String, String)? = nil) throws -> [String] {
        var c = try LibraryScanner.contents(of: folder)
        if let (old, new) = renaming {
            // 改名后的文件在磁盘上已是新名，按旧名在原顺序里的位置放
            let order = (m["order"] as? [String]) ?? []
            if let i = order.firstIndex(of: old) {
                var o = order
                o[i] = new
                c = try LibraryScanner.contents(of: folder, order: o)
            }
        }
        return c.folders.map { $0.lastPathComponent + "/" } + c.sheets.map(\.lastPathComponent)
    }

    private func insert(_ name: String, at index: Int, into order: [String]) -> [String] {
        let folders = order.filter { $0.hasSuffix("/") }
        var sheets = order.filter { !$0.hasSuffix("/") && $0 != name }
        sheets.insert(name, at: max(0, min(index, sheets.count)))
        return folders + sheets
    }

    private func relativePath(of folder: URL) -> String {
        let base = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let parts = folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        guard parts.starts(with: base) else { return "" }
        return parts.dropFirst(base.count).joined(separator: "/")
    }
}

// MARK: - 命名

enum Naming {
    /// 标题 → 能当文件名的字符串（和导入脚本的规则一致）。
    static func safe(_ s: String, fallback: String, limit: Int = 60) -> String {
        var t = s.precomposedStringWithCanonicalMapping
        t = String(t.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map(Character.init))
        t = t.replacingOccurrences(of: "/", with: "／")
            .replacingOccurrences(of: ":", with: "：")
            .replacingOccurrences(of: "\\", with: "＼")
        t = t.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
        while t.hasPrefix(".") { t.removeFirst() }
        t = t.trimmingCharacters(in: .whitespaces)
        if t.count > limit { t = String(t.prefix(limit)).trimmingCharacters(in: .whitespaces) }
        return t.isEmpty ? fallback : t
    }

    /// 文件夹里不重名的名字：「无标题.md」「无标题 (2).md」……（不分大小写）
    static func unique(_ base: String, ext: String?, in folder: URL) -> String {
        let existing = Set(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).map { $0.lowercased() })
        func full(_ stem: String) -> String { ext.map { "\(stem).\($0)" } ?? stem }
        var candidate = base
        var n = 2
        while existing.contains(full(candidate).lowercased()) {
            candidate = "\(base) (\(n))"
            n += 1
        }
        return full(candidate)
    }

    static func isNumbered(_ stem: String, of base: String) -> Bool {
        guard stem.hasPrefix(base + " ("), stem.hasSuffix(")") else { return false }
        return Int(stem.dropFirst(base.count + 2).dropLast()) != nil
    }
}

// MARK: - 协调过的文件操作

public enum FileOps {
    static func read(_ url: URL) throws -> Data {
        var result: Result<Data, Error> = .failure(CocoaError(.fileReadUnknown))
        var coordError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { u in
            result = Result { try Data(contentsOf: u) }
        }
        if let coordError { throw coordError }
        return try result.get()
    }

    static func write(_ data: Data, to url: URL) throws {
        var result: Result<Void, Error> = .success(())
        var coordError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { u in
            result = Result {
                // 整个换掉的写法会把创建日期变成现在（实测）：先记下，写完放回去，
                // 不然改一个字，导入的旧稿、用户手动调过的创建日期就都没了
                let created = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.creationDate] as? Date
                try data.write(to: u, options: .atomic)
                if let created { try? FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: u.path) }
            }
        }
        if let coordError { throw coordError }
        try result.get()
    }

    /// 文稿库里的东西搬了（改名、换组、进 / 出废纸篓、组改名）：App 挂上来让挂在路径上的东西（AI 对话）跟着走
    nonisolated(unsafe) public static var onMoved: ((_ from: URL, _ to: URL) -> Void)?

    static func move(_ from: URL, to: URL) throws {
        var result: Result<Void, Error> = .success(())
        var coordError: NSError?
        let c = NSFileCoordinator()
        c.coordinate(writingItemAt: from, options: .forMoving, writingItemAt: to, options: .forReplacing, error: &coordError) { a, b in
            result = Result {
                c.item(at: a, willMoveTo: b)
                try FileManager.default.moveItem(at: a, to: b)
                c.item(at: a, didMoveTo: b)
            }
        }
        if let coordError { throw coordError }
        try result.get()
        onMoved?(from, to)
    }

    static func remove(_ url: URL) throws {
        var result: Result<Void, Error> = .success(())
        var coordError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &coordError) { u in
            result = Result { try FileManager.default.removeItem(at: u) }
        }
        if let coordError { throw coordError }
        try result.get()
    }

    static func createDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
}
