import Foundation

/// 「项目」（Ulysses §1.2）：文稿库最外层的组可以设成项目，文件夹一个都不动，
/// 只在这个组自己的 .folio.json 里记一笔（图标、颜色、记住的导出样式、归档没有）。侧栏据此分「项目」「笔记」「归档」。
/// 记在组自己那里，改名、复制、打包分享时跟着走。
public struct ProjectInfo: Hashable, Sendable {
    public var icon: String
    public var color: KeywordColor?
    /// 这个项目上次导出用的样式（导出预览里换了就记下，下次导出这个项目还用它）
    public var exportStyleID: String?
    /// 归档了：只读、还能导出，侧栏挪到底下「归档」，不出现在「全部」「近 7 天」「收藏」里
    public var archived: Bool

    public static let defaultIcon = "book.closed"
    /// 新建 / 改项目时可选的图标（SF Symbols，Mac 和手机都有）
    public static let icons = ["book.closed", "books.vertical", "text.book.closed", "doc.text", "newspaper", "graduationcap",
                               "theatermasks", "moon.stars", "leaf", "heart", "lightbulb", "briefcase", "globe.asia.australia", "music.note"]

    public init(icon: String = ProjectInfo.defaultIcon, color: KeywordColor? = nil, exportStyleID: String? = nil, archived: Bool = false) {
        self.icon = icon
        self.color = color
        self.exportStyleID = exportStyleID
        self.archived = archived
    }

    init?(_ d: [String: Any]?) {
        guard let d else { return nil }
        icon = (d["icon"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? Self.defaultIcon
        color = (d["color"] as? String).flatMap(KeywordColor.init(rawValue:))
        exportStyleID = d["exportStyle"] as? String
        archived = d["archived"] as? Bool ?? false
    }

    var dictionary: [String: Any] {
        var d: [String: Any] = ["icon": icon]
        if let color { d["color"] = color.rawValue }
        if let exportStyleID { d["exportStyle"] = exportStyleID }
        if archived { d["archived"] = true }
        return d
    }
}

/// 新建项目时的模板：几个示例分组和文稿（Ulysses 41 的项目模板）。
public struct ProjectTemplate: Identifiable, Sendable {
    public var id: String
    public var name: String
    public var summary: String
    public var icon: String
    /// 相对项目文件夹的路径 → 正文；以 / 结尾的是分组。同一层按这里的先后排。
    var items: [(path: String, text: String)]
    /// 长篇四层：建好就标成 AI 的背景设定 / 剧情线 / 角色设定与状态（种类 → 相对项目的路径；标在各篇自己身上），同时是素材
    var aiRoles: [String: String] = [:]

    public static let blank = ProjectTemplate(id: "blank", name: "空白", summary: "什么都不放", icon: ProjectInfo.defaultIcon, items: [])

    static let characterCard = "# 人物名\n\n- 年龄：\n- 身份：\n- 外貌：\n- 想要什么：\n- 怕什么：\n\n## 小传\n\n"

    public static let novel = ProjectTemplate(id: "novel", name: "小说", summary: "正文（分卷）、人物、设定、大纲，带人物卡和章节模板", icon: "book.closed", items: [
        ("正文/", ""),
        ("正文/第一卷/", ""),
        ("正文/第一卷/第一章.md", "# 第一章\n\n"),
        ("人物/", ""),
        ("人物/主角.md", characterCard.replacingOccurrences(of: "# 人物名", with: "# 主角")),
        ("设定/", ""),
        ("设定/背景设定.md", "# 背景设定\n\n## 世界\n\n## 规则\n\n- 人称、语气：\n\n## 地点\n\n"),
        ("设定/剧情线.md", "# 剧情线\n\n## 已写到\n\n## 接下来\n\n"),
        ("设定/角色设定与状态.md", "# 角色设定与状态\n\n## 主角\n\n- 设定：\n- 处境：\n- 心情：\n- 知道的事：\n\n"),
        ("模板/", ""),
        ("模板/章节.md", "# 第 章\n\n"),
        ("模板/人物卡.md", characterCard),
        ("简介.md", "# 简介\n\n一句话讲这个故事：\n\n"),
        ("大纲.md", "# 大纲\n\n## 开端\n\n## 发展\n\n## 高潮\n\n## 结局\n\n"),
    ], aiRoles: ["background": "设定/背景设定.md", "storyline": "设定/剧情线.md", "characters": "设定/角色设定与状态.md"])

    /// 短篇（Ulysses 41 起的「短篇小说」模板）：一篇正文 + 大纲、人物、设定，平铺，不分卷不分章、没有模板组。
    /// 短篇写作常见的结构是「正文 + 大纲」，偶尔加设定；叫大纲，不叫梗概。
    /// 三篇照样标成设定篇（同时是素材，导出、字数只算正文）：AI 续写短篇也得知道写到哪、人物此刻怎样、原作和语气。
    /// 大纲当「剧情线」——末尾留「已写到」一节，续写后自动更新时改那里，前面的起承转合是作者的盘算，不动。
    public static let short = ProjectTemplate(id: "short", name: "短篇", summary: "一篇正文，加大纲、人物、设定（几千到几万字的单篇），不分卷不分章", icon: "text.book.closed", items: [
        ("正文.md", "# 标题\n\n"),
        ("大纲.md", "# 大纲\n\n一句话：\n\n## 起\n\n## 承\n\n## 转\n\n## 合\n\n## 已写到\n\n"),
        ("人物.md", "# 人物\n\n## 主角\n\n- 设定：\n- 此刻的处境：\n- 心情：\n- 知道的事：\n\n## 另一个\n\n- 设定：\n- 此刻的处境：\n- 心情：\n- 知道的事：\n\n"),
        ("设定.md", "# 设定\n\n- 原作 / 时间点（原创就写世界）：\n- 改了原作哪里（平行设定）：\n- 人称、语气：\n- 这篇不写的：\n\n"),
    ], aiRoles: ["background": "设定.md", "storyline": "大纲.md", "characters": "人物.md"])

    public static let article = ProjectTemplate(id: "article", name: "文章", summary: "草稿、素材、已发布，带文章模板", icon: "newspaper", items: [
        ("草稿/", ""),
        ("草稿/新文章.md", "# 标题\n\n"),
        ("素材/", ""),
        ("已发布/", ""),
        ("模板/", ""),
        ("模板/文章.md", "# 标题\n\n> 一句话摘要\n\n## 小标题\n\n"),
    ])

    public static let thesis = ProjectTemplate(id: "thesis", name: "论文", summary: "摘要到结论的章节、参考文献、读书笔记，带文献笔记模板", icon: "graduationcap", items: [
        ("正文/", ""),
        ("正文/摘要.md", "# 摘要\n\n**关键词**：\n"),
        ("正文/引言.md", "# 引言\n\n"),
        ("正文/方法.md", "# 方法\n\n"),
        ("正文/结果.md", "# 结果\n\n"),
        ("正文/讨论.md", "# 讨论\n\n"),
        ("正文/结论.md", "# 结论\n\n"),
        ("笔记/", ""),
        ("模板/", ""),
        ("模板/文献笔记.md", "# 文献笔记：题目\n\n- 作者：\n- 年份：\n- 出处：\n\n## 要点\n\n## 我的想法\n\n"),
        ("参考文献.md", "# 参考文献\n\n"),
    ])

    public static let all: [ProjectTemplate] = [.blank, .novel, .short, .article, .thesis]
}

extension LibraryStore {
    /// 项目里放模板文稿的组：从这里拖出去是复制，「从模板新建」列的就是它里面的。
    public static let templateGroupName = "模板"

    // MARK: - 记在组自己的 .folio.json

    public func project(of folder: URL) -> ProjectInfo? {
        ProjectInfo(readManifest(folder)["project"] as? [String: Any])
    }

    /// nil：不再是项目（移回笔记）。
    public func setProject(_ info: ProjectInfo?, for folder: URL) throws {
        try editManifest(folder) { $0["project"] = info?.dictionary }
    }

    /// 这一篇 / 这个组所在的项目（最外层那个组是项目的话），不在项目里返回 nil。
    /// 外部文件夹挂进来的那一层自己设成了项目（和 Ulysses 一样把常用的文件夹放进「项目」）：这时根就是项目。
    public func projectFolder(containing url: URL) -> URL? {
        let base = root.standardizedFileURL.pathComponents
        let parts = url.standardizedFileURL.pathComponents
        guard parts.starts(with: base) else { return nil }
        if project(of: root) != nil { return root }
        guard parts.count > base.count else { return nil }
        let top = root.appendingPathComponent(parts[base.count], isDirectory: true)
        guard top.standardizedFileURL != url.standardizedFileURL || isDirectory(url) else { return nil }
        return project(of: top) == nil ? nil : top
    }

    /// 这一篇 / 这个组在归档了的项目里（只读）。
    public func isArchived(_ url: URL) -> Bool {
        projectFolder(containing: url).flatMap(project(of:))?.archived ?? false
    }

    /// 最外层的组里，.folio.json 还在 iCloud 上、没下到这台设备的（新设备第一次下载时）：是不是归档了的项目还不知道。
    /// 下好之前当只读、不放进系统搜索，免得改了归档项目里的东西。没有 .folio.json 的组不算。
    public func foldersAwaitingSettings() -> [URL] {
        let folders = (try? LibraryScanner.contents(of: root).folders) ?? []
        return folders.filter { CloudDownloads.isPlaceholder($0.appendingPathComponent(Self.manifestName)) }
    }

    /// 归档了的项目。
    public func archivedProjects() -> [URL] {
        let folders = (try? LibraryScanner.contents(of: root).folders) ?? []
        return folders.filter { project(of: $0)?.archived == true }
    }

    /// 「全部」「近 7 天」「收藏」「关键词」里不算的：归档了的项目、各项目的「模板」组（模板是拿来拷的，不是正文）。
    public func foldersOutsideGlobalLists() -> [URL] {
        let folders = (try? LibraryScanner.contents(of: root).folders) ?? []
        let projectOnes = folders.flatMap { folder -> [URL] in
            guard let info = project(of: folder) else { return [] }
            if info.archived { return [folder] }
            return templateGroup(of: folder).map { [$0] } ?? []
        }
        // 私密组（锁着没锁着都）不混进「全部 / 近 7 天 / 收藏 / 关键词」、搜索、系统索引
        return projectOnes + privateFolders()
    }

    // MARK: - 私密组：旁边有人时不露出来

    /// 标在组自己的 .folio.json（`private: true`）；文稿本身不动、不加密，只是 App 里看不见、要验证才能进
    public func isPrivate(_ folder: URL) -> Bool {
        readManifest(folder)["private"] as? Bool ?? false
    }

    public func setPrivate(_ on: Bool, for folder: URL) throws {
        try editManifest(folder) { $0["private"] = on ? true : nil }
    }

    /// 全库里标了私密的组（任何一层）
    public func privateFolders() -> [URL] {
        let tops = (try? LibraryScanner.contents(of: root).folders) ?? []
        return (tops + tops.flatMap(Self.subfolders(of:))).filter(isPrivate)
    }

    /// 这篇 / 这个组在某个私密组里（含它自己就是私密组）
    public func isInPrivate(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return privateFolders().contains { let p = $0.standardizedFileURL.path; return path == p || path.hasPrefix(p + "/") }
    }

    // MARK: - 新建 / 复制

    /// 新建项目：最外层建一个组（排在最后），记上项目，按模板放好示例分组和文稿。
    public func createProject(name: String, info: ProjectInfo, template: ProjectTemplate = .blank) throws -> URL {
        let folder = try createFolder(in: root, name: name)
        var orders: [String: [String]] = [:]   // 相对路径 → 这一层的顺序
        for item in template.items {
            let isGroup = item.path.hasSuffix("/")
            let parts = item.path.split(separator: "/").map(String.init)
            guard let name = parts.last else { continue }
            let parent = parts.dropLast().joined(separator: "/")
            let url = parts.reduce(folder) { $0.appendingPathComponent($1, isDirectory: false) }
            if isGroup {
                try FileOps.createDirectory(url)
            } else {
                try FileOps.write(Data(item.text.utf8), to: url)
            }
            orders[parent, default: []].append(isGroup ? name + "/" : name)
        }
        for (parent, order) in orders where !parent.isEmpty {
            try editManifest(folder.appendingPathComponent(parent, isDirectory: true)) { $0["order"] = order }
        }
        try editManifest(folder) { m in
            if let order = orders[""] { m["order"] = order }
            m["project"] = info.dictionary
        }
        // 设定篇标在各篇自己身上，同时成素材（导出整个组、字数统计都跳过）
        for (role, path) in template.aiRoles {
            try setAIRole(role, for: folder.appendingPathComponent(path))
        }
        return folder
    }

    /// 复制项目（当模板用）：整个文件夹拷一份（附注、图片、黏合、目标都在里面），排在原来那个后面。
    /// 副本不带写作历史、不是归档的。项目里的相对链接在副本里指向副本自己的文稿。
    public func duplicateProject(_ folder: URL) throws -> URL {
        let dest = root.appendingPathComponent(Naming.unique(folder.lastPathComponent + " 副本", ext: nil, in: root), isDirectory: true)
        try FileOps.copy(folder, to: dest)
        // 只改本来就记了历史 / 归档的那几个 .folio.json（别的文件夹不多出一个来）
        for group in [dest] + Self.subfolders(of: dest) {
            let m = readManifest(group)
            let archived = (m["project"] as? [String: Any])?["archived"] != nil
            guard m["history"] != nil || archived else { continue }
            try editManifest(group) { m in
                m["history"] = nil
                if var p = m["project"] as? [String: Any] {
                    p["archived"] = nil
                    m["project"] = p
                }
            }
        }
        try place(dest.lastPathComponent, after: folder.lastPathComponent)
        return dest
    }

    /// 从模板新建 / 从「模板」组拖出去：拷一份到 folder 最前面，附注一起拷；相对链接和图片按新位置改写（图片还用模板旁边那份）。
    @discardableResult
    public func copySheet(_ url: URL, to folder: URL) throws -> URL {
        let text = try CoordinatedText.read(url)
        let dest = folder.appendingPathComponent(Naming.unique(url.deletingPathExtension().lastPathComponent, ext: "md", in: folder))
        let rewritten = SheetLinks.rewrite(text, from: url, to: dest, moved: { _ in nil }) ?? text
        try FileOps.write(Data(rewritten.utf8), to: dest)
        let meta = (readManifest(url.deletingLastPathComponent())["sheets"] as? [String: Any])?[url.lastPathComponent]
        try editManifest(folder) { m in
            var order = try visibleOrder(folder, manifest: m)
            order.removeAll { $0 == dest.lastPathComponent }
            let firstSheet = order.firstIndex { !$0.hasSuffix("/") } ?? order.count
            order.insert(dest.lastPathComponent, at: firstSheet)
            m["order"] = order
            if let meta {
                var sheets = m["sheets"] as? [String: Any] ?? [:]
                sheets[dest.lastPathComponent] = meta
                m["sheets"] = sheets
            }
        }
        return dest
    }

    /// 这个项目的「模板」组（没有就是 nil）。
    public func templateGroup(of project: URL) -> URL? {
        let url = project.appendingPathComponent(Self.templateGroupName, isDirectory: true)
        return isDirectory(url) ? url : nil
    }

    /// 这一篇是项目「模板」组里的。
    public func isTemplate(_ url: URL) -> Bool {
        guard let project = projectFolder(containing: url), let group = templateGroup(of: project) else { return false }
        return url.deletingLastPathComponent().standardizedFileURL == group.standardizedFileURL
    }

    // MARK: - 打包分享 / 从 zip 导入

    /// 打包成 zip：包里是「项目名/…」，.folio.json（顺序、附注、项目设置）和图片都在，访达双击就能解开。
    public func zipFolder(_ folder: URL) throws -> Data {
        var zip = ZipWriter()
        let name = folder.lastPathComponent
        let base = folder.standardizedFileURL.pathComponents.count
        zip.add(name + "/", Data(), compress: false)
        let keys: [URLResourceKey] = [.isDirectoryKey]
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return zip.archive() }
        var files: [(path: String, url: URL, isDir: Bool)] = []
        for case let url as URL in walker {
            let file = url.lastPathComponent
            let isDir = (try? url.resourceValues(forKeys: Set(keys)))?.isDirectory == true
            if file.hasPrefix("."), file != Self.manifestName {
                if isDir { walker.skipDescendants() }
                continue
            }
            let rel = url.standardizedFileURL.pathComponents.dropFirst(base).joined(separator: "/")
            files.append((name + "/" + rel + (isDir ? "/" : ""), url, isDir))
        }
        for f in files.sorted(by: { $0.path < $1.path }) {
            if f.isDir {
                zip.add(f.path, Data(), compress: false)
            } else {
                let ext = f.url.pathExtension.lowercased()
                zip.add(f.path, try FileOps.read(f.url), compress: !["png", "jpg", "jpeg", "gif", "heic", "webp", "pdf"].contains(ext))
            }
        }
        return zip.archive()
    }

    /// 从 zip 导入成新项目：放在最外层最后，重名自动编号；包里最外层只有一个文件夹就用它的名字。
    /// 没记过项目设置的也设成项目。不认的东西（访达的 __MACOSX、._ 文件）跳过；包里有 ../ 这种路径整个不收。
    public func importProject(zip data: Data, name fallback: String = "导入的项目") throws -> URL {
        let entries = try ZipReader.entries(data).filter { e in
            let parts = e.path.split(separator: "/")
            return !parts.contains { $0 == "__MACOSX" || $0 == ".DS_Store" || $0.hasPrefix("._") }
        }
        for e in entries {
            let parts = e.path.split(separator: "/", omittingEmptySubsequences: false).dropLast(e.isDirectory ? 1 : 0)
            guard !e.path.hasPrefix("/"), !parts.contains(where: { $0 == ".." || $0 == "." || $0.isEmpty }) else {
                throw ZipReader.Failure.corrupt("包里有不安全的路径：\(e.path)")
            }
        }
        let tops = Set(entries.map { String($0.path.split(separator: "/").first ?? "") })
        let wrapped = tops.count == 1 && entries.contains { $0.path.contains("/") }
        let name = wrapped ? tops.first! : fallback
        let folder = root.appendingPathComponent(Naming.unique(Naming.safe(name, fallback: fallback), ext: nil, in: root), isDirectory: true)
        try FileOps.createDirectory(folder)
        do {
            for e in entries {
                var parts = e.path.split(separator: "/").map(String.init)
                if wrapped { parts.removeFirst() }
                guard !parts.isEmpty else { continue }
                let url = parts.reduce(folder) { $0.appendingPathComponent($1) }
                if e.isDirectory {
                    try FileOps.createDirectory(url)
                } else {
                    try FileOps.createDirectory(url.deletingLastPathComponent())
                    try FileOps.write(e.data, to: url)
                }
            }
            if project(of: folder) == nil { try setProject(ProjectInfo(), for: folder) }
            try place(folder.lastPathComponent, after: nil)
        } catch {
            try? FileOps.remove(folder)
            throw error
        }
        return folder
    }

    // MARK: -

    /// 最外层的这个组排在 after 后面（nil：排在组的最后）。
    private func place(_ name: String, after: String?) throws {
        try editManifest(root) { m in
            var order = try visibleOrder(root, manifest: m)
            let key = name + "/"
            order.removeAll { $0 == key }
            let lastFolder = order.lastIndex { $0.hasSuffix("/") } ?? -1
            let i = after.flatMap { order.firstIndex(of: $0 + "/") }.map { $0 + 1 } ?? lastFolder + 1
            order.insert(key, at: i)
            m["order"] = order
        }
    }

    private func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    static func subfolders(of folder: URL) -> [URL] {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return [] }
        return walker.compactMap { $0 as? URL }.filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true && !LibraryScanner.hiddenFolders.contains($0.lastPathComponent)
        }
    }
}

extension FileOps {
    /// 整个文件夹拷一份（APFS 上是克隆，几乎不占地方）。
    static func copy(_ from: URL, to: URL) throws {
        var result: Result<Void, Error> = .success(())
        var coordError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: from, options: [], writingItemAt: to, options: .forReplacing, error: &coordError) { a, b in
            result = Result { try FileManager.default.copyItem(at: a, to: b) }
        }
        if let coordError { throw coordError }
        try result.get()
    }
}
