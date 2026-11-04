import Foundation
import Observation

/// 挂进侧栏的外面的东西：外部文件夹（任意文件夹，比如笔记仓库、工作文件夹）和「打开文件」（单独打开的 .md）。
/// 都用书签记住，下次打开还在。外部文件夹和文稿库里的组一样写 .folio.json（要 Ulysses 那种灵活：排序、项目、关键词……），
/// 只是已有的文件不按标题改名（可能是别人的 git 仓库里的 README），删除进系统废纸篓。
@MainActor
@Observable
final class ExternalPlaces {
    private(set) var folders: [URL] = []
    private(set) var files: [URL] = []

    private static let foldersKey = "externalFolderBookmarks"
    private static let filesKey = "openFileBookmarks"
    private static let maxFiles = 30

    init() {
        folders = Self.resolve(Self.foldersKey)
        files = Self.resolve(Self.filesKey)
    }

    func addFolder(_ url: URL) {
        guard url.startAccessingSecurityScopedResource() || FileManager.default.isReadableFile(atPath: url.path) else { return }
        if !folders.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }) { folders.append(url) }
        Self.save(folders, Self.foldersKey)
    }

    /// 侧栏里把一个外部文件夹拖到另一个上：排到它前面
    func moveFolder(_ url: URL, before target: URL) {
        guard let i = folders.firstIndex(where: { $0.standardizedFileURL == url.standardizedFileURL }) else { return }
        let moved = folders.remove(at: i)
        let j = folders.firstIndex { $0.standardizedFileURL == target.standardizedFileURL } ?? folders.count
        folders.insert(moved, at: j)
        Self.save(folders, Self.foldersKey)
    }

    func removeFolder(_ url: URL) {
        folders.removeAll { $0.standardizedFileURL == url.standardizedFileURL }
        url.stopAccessingSecurityScopedResource()
        Self.save(folders, Self.foldersKey)
    }

    func addFile(_ url: URL) {
        _ = url.startAccessingSecurityScopedResource()
        files.removeAll { $0.standardizedFileURL == url.standardizedFileURL }
        files.insert(url, at: 0)
        if files.count > Self.maxFiles { files = Array(files.prefix(Self.maxFiles)) }
        Self.save(files, Self.filesKey)
    }

    func removeFile(_ url: URL) {
        files.removeAll { $0.standardizedFileURL == url.standardizedFileURL }
        Self.save(files, Self.filesKey)
    }

    /// 这个地址在不在某个外部文件夹里（或者就是一个打开的文件）。
    func contains(_ url: URL) -> Bool {
        let p = url.standardizedFileURL.path
        return folders.contains { p.hasPrefix($0.standardizedFileURL.path + "/") } || files.contains { $0.standardizedFileURL.path == p }
    }

    // MARK: - 书签

    private static func save(_ urls: [URL], _ key: String) {
        #if os(macOS)
        let options: URL.BookmarkCreationOptions = [.withSecurityScope]
        #else
        let options: URL.BookmarkCreationOptions = [.minimalBookmark]
        #endif
        let data = urls.compactMap { try? $0.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil) }
        UserDefaults.standard.set(data, forKey: key)
    }

    private static func resolve(_ key: String) -> [URL] {
        #if os(macOS)
        let options: URL.BookmarkResolutionOptions = [.withSecurityScope]
        #else
        let options: URL.BookmarkResolutionOptions = []
        #endif
        let list = UserDefaults.standard.array(forKey: key) as? [Data] ?? []
        return list.compactMap { data in
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: options, relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
            _ = url.startAccessingSecurityScopedResource()
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
    }
}
