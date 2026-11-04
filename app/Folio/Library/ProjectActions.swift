import FolioKit
import Foundation

/// 正在新建 / 改的项目（项目面板）。
struct ProjectDraft: Identifiable {
    /// nil：新建
    var folder: URL?
    var name: String
    var info: ProjectInfo
    var templateID = ProjectTemplate.blank.id
    var id: String { folder?.path ?? "new" }
}

/// 「项目」：最外层的组设成项目，文件夹不动，只在组自己的 .folio.json 里记一笔。
/// 侧栏分「项目」「笔记」「归档」；项目能复制、归档（只读、还能导出）、打包成 zip 分享 / 从 zip 导入、从「模板」组新建文稿；
/// 每个项目记住自己上次导出用的样式。
extension LibraryCore {
    /// 在归档了的项目里（只读）。
    func isArchived(_ url: URL) -> Bool {
        Self.isInside(url, archivedPaths)
    }

    /// 在设置还没从 iCloud 下下来的最外层组里（下好之前只读）。
    func isAwaitingSettings(_ url: URL) -> Bool {
        Self.isInside(url, awaitingPaths)
    }

    private static func isInside(_ url: URL, _ folders: [String]) -> Bool {
        let p = url.standardizedFileURL.path
        return folders.contains { p == $0 || p.hasPrefix($0 + "/") }
    }

    /// 这几篇都在同一个项目里：那个项目。
    func project(containing urls: [URL]) -> URL? {
        guard let first = urls.first, let p = store(for: first)?.projectFolder(containing: first) else { return nil }
        return urls.allSatisfy { self.store(for: $0)?.projectFolder(containing: $0) == p } ? p : nil
    }

    /// 导出这几篇用哪套样式：同一个项目里的，用这个项目上次用的；不然用上次选的。
    func exportStyle(for urls: [URL], styles: ExportStyles) -> ExportStyle {
        guard let p = project(containing: urls), let id = store(for: p)?.project(of: p)?.exportStyleID, let s = styles.style(id: id) else { return styles.selected }
        return s
    }

    /// 导出预览里换了样式：这几篇是同一个项目的就记到项目上（返回 true），不动全局「上次用的」；不在项目里返回 false。
    @discardableResult
    func rememberExportStyle(_ id: String, for urls: [URL]) -> Bool {
        guard let p = project(containing: urls), let store = store(for: p), var info = store.project(of: p) else { return false }
        if info.exportStyleID != id {
            info.exportStyleID = id
            try? store.setProject(info, for: p)
        }
        return true
    }
}

extension LibraryModel {
    // MARK: - 只读

    func isReadOnly(_ url: URL) -> Bool { core.isArchived(url) || core.isAwaitingSettings(url) }

    /// 归档了的项目只读：要动里面的东西时报一声，不做。设置还没从 iCloud 下下来的组也先不让动。
    func writable(_ urls: some Sequence<URL>) -> Bool {
        guard let hit = urls.first(where: isReadOnly) else { return true }
        let path = hit.standardizedFileURL.path
        if let folder = core.awaitingPaths.first(where: { path == $0 || path.hasPrefix($0 + "/") }), !core.isArchived(hit) {
            errorMessage = "「\(URL(fileURLWithPath: folder).lastPathComponent)」还在从 iCloud 下载，等下好了再改。"
            return false
        }
        let name = core.archivedPaths.first { path.hasPrefix($0) }.map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
        errorMessage = "「\(name)」已经归档了，里面只读。要改的话先在侧栏右键它，选「恢复」。"
        return false
    }

    // MARK: - 新建 / 改

    func newProject() {
        editingProject = ProjectDraft(folder: nil, name: "", info: ProjectInfo())
    }

    func editProject(_ folder: URL) {
        guard let info = store(for: folder)?.project(of: folder) else { return }
        editingProject = ProjectDraft(folder: folder, name: folder.lastPathComponent, info: info)
    }

    func saveProject(_ draft: ProjectDraft) {
        guard let store else { return }
        let name = draft.name.trimmingCharacters(in: .whitespaces)
        if let folder = draft.folder {
            perform {
                try (self.store(for: folder) ?? store).setProject(draft.info, for: folder)
                core.reloadTree()
            }
            if !name.isEmpty, name != folder.lastPathComponent { renameFolder(folder, to: name) }
            return
        }
        let template = ProjectTemplate.all.first { $0.id == draft.templateID } ?? .blank
        perform {
            let folder = try store.createProject(name: name.isEmpty ? template.name : name, info: draft.info, template: template)
            core.refresh()
            expandedFolders.insert(folder)
            sidebar = .folder(folder)
        }
    }

    /// 笔记区的组设成项目（只有最外层的组能设）；外部文件夹挂进来那一层也能（常用的文件夹放进「项目」）。
    func setAsProject(_ folder: URL) {
        guard canBeProject(folder), let store = store(for: folder) else { return }
        perform {
            try store.setProject(ProjectInfo(icon: isInLibrary(folder) ? ProjectInfo.defaultIcon : "folder"), for: folder)
            core.reloadTree()
        }
    }

    /// 能拖进「项目」的：文稿库最外层的组（收件箱除外）、外部文件夹挂进来那一层
    func canBeProject(_ folder: URL) -> Bool {
        if places.folders.contains(where: { $0.standardizedFileURL == folder.standardizedFileURL }) { return true }
        guard let root, isInLibrary(folder), folder.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL else { return false }
        return folder.lastPathComponent != LibraryStore.inboxName
    }

    /// 移回笔记 / 外部文件夹：不再是项目，文件夹和里面的东西都不动。
    func removeProject(_ folder: URL) {
        guard let store = store(for: folder), store.project(of: folder) != nil else { return }
        perform {
            try store.setProject(nil, for: folder)
            core.refresh()
        }
    }

    func setArchived(_ folder: URL, _ archived: Bool) {
        guard let store = store(for: folder), var info = store.project(of: folder) else { return }
        core.flushEditors()
        perform {
            info.archived = archived
            try store.setProject(info, for: folder)
            core.refresh()
        }
    }

    func duplicateProject(_ folder: URL) {
        guard let store else { return }
        core.flushEditors()
        perform {
            let copy = try store.duplicateProject(folder)
            core.refresh()
            sidebar = .folder(copy)
        }
    }

    /// 打包成 zip 存出来 / 分享（访达双击能解开，Folio「从 zip 导入项目」能导回来）。
    func shareProject(_ folder: URL) {
        guard let store = store(for: folder) else { return }
        core.flushEditors()
        perform {
            exportFile = ExportFile(data: try store.zipFolder(folder), contentType: .zip, name: folder.lastPathComponent)
            isExporting = true
        }
    }

    func importProject(from url: URL) {
        guard let store else { return }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        perform {
            let data = try CoordinatedText.data(url)
            let folder = try store.importProject(zip: data, name: url.deletingPathExtension().lastPathComponent)
            core.refresh()
            sidebar = .folder(folder)
        }
    }

    // MARK: - 模板

    /// 这个组所在项目的「模板」组里的文稿（从模板新建用）；不在项目里、在「模板」组里、项目归档了时是空的。
    nonisolated static func templates(for sidebar: SidebarItem?, root: URL?, externals: [URL]) -> [URL] {
        let folder: URL
        let base: URL
        switch sidebar {
        case .folder(let f):
            guard let root else { return [] }
            (folder, base) = (f, root)
        case .external(let f):
            let p = f.standardizedFileURL.path
            guard let mount = externals.first(where: { let m = $0.standardizedFileURL.path; return p == m || p.hasPrefix(m + "/") }) else { return [] }
            (folder, base) = (f, mount)
        default:
            return []
        }
        let store = LibraryStore(root: base)
        guard let project = store.projectFolder(containing: folder), store.project(of: project)?.archived != true,
              let group = store.templateGroup(of: project), group.standardizedFileURL != folder.standardizedFileURL else { return [] }
        return LibraryIndex.entries(inFolder: group).map(\.url)
    }

    /// 从模板新建：拷一份到眼前这个组最前面，打开它。
    func newSheet(fromTemplate template: URL) {
        guard let folder = currentFolder, let store = store(for: folder), writable([folder]) else { return }
        perform {
            let url = try store.copySheet(template, to: folder)
            core.refresh()
            selection = [url]
        }
    }
}
