import FolioKit
import Foundation

/// 导入文稿（Ulysses §8.4）：Word、网页、RTF、TextBundle / TextPack、.md / .txt，一次可以几个。
/// 放进眼前的组（不在哪个组里时放进收件箱；外部文件夹里也行），原文件不动。拖进侧栏的组也走这里。
extension LibraryModel {
    func importFiles(_ urls: [URL], into folder: URL? = nil, then done: (@MainActor () -> Void)? = nil) {
        guard let libraryStore = store else { return }
        let target: URL
        do {
            target = try folder ?? currentFolder ?? libraryStore.inbox()
        } catch {
            errorMessage = "导入不了：\(error.localizedDescription)"
            return
        }
        guard writable([target]), let store = store(for: target) else { return }
        core.flushEditors()
        Task {
            var imported: [URL] = []
            var failed: [String] = []
            for url in urls {
                let accessing = url.startAccessingSecurityScopedResource()
                do {
                    let sheet = try await Importer.read(url)
                    let name = url.deletingPathExtension().lastPathComponent
                    let root = store.root
                    imported.append(try await Task.detached { [sheet] in
                        try LibraryStore(root: root).importSheet(sheet, into: target, name: name)
                    }.value)
                } catch {
                    DebugLog.write("import failed: \(url.lastPathComponent) \(error.localizedDescription)")
                    failed.append(url.lastPathComponent)
                }
                if accessing { url.stopAccessingSecurityScopedResource() }
            }
            DebugLog.write("imported \(imported.count) into \(core.identifier(of: target)), \(failed.count) failed")
            if !imported.isEmpty {
                core.wroteFiles(imported)
                let item = sidebarItem(forFolder: target)
                if sidebar != item { sidebar = item }
                selection = [imported[0]]
            }
            done?()
            if !failed.isEmpty {
                errorMessage = "有 \(failed.count) 个没导进来：\(failed.joined(separator: "、"))。Ithaca 认得 Word（.docx）、网页、RTF、TextBundle、Markdown 和纯文本。"
            }
        }
    }

    /// 访达里双击 / 「打开方式 → Folio」/ 拖到程序坞图标上交来的文件（.md 可以默认用 Folio 打开）。
    /// Mac 上的 .md / .txt 就地打开，不再拷一份进收件箱（默认打开方式一天点几十次，每次拷一份会把收件箱淹掉）：
    /// 文稿库、外部文件夹里的直接跳到那一篇；别处的放进侧栏「打开文件」，改动写回原文件（和 Ulysses 的「打开文件」一样）。
    /// Word、网页、RTF、TextBundle 和手机上交来的（系统先拷进 Inbox 的那份）照旧导入。
    func openFromOutside(_ url: URL) {
        #if os(macOS)
        // 网页也一样：就地只看，不再转成文稿拷进收件箱；要转在网页顶上点「导入成文稿」
        if Importer.kind(of: url) == .text || ViewOnlyFiles.isViewOnly(url) {
            DebugLog.write("open in place: \(url.lastPathComponent)")
            if isManaged(url) { reveal(url, jumpTo: nil) } else { openFile(url) }
            return
        }
        #endif
        importOpened(url)
    }

    /// 别的 App「用其他应用打开」交给 Folio 的文件：导入一份。手机上系统先拷进 App 自己的 Documents/Inbox，导完删掉那份拷贝。
    func importOpened(_ url: URL) {
        DebugLog.write("open file: \(url.lastPathComponent)")
        guard Importer.kind(of: url) != nil else {
            errorMessage = "Ithaca 导入不了「\(url.lastPathComponent)」。认得的是 Word（.docx）、网页、RTF、TextBundle、Markdown 和纯文本。"
            return
        }
        guard root != nil else {
            errorMessage = "先选好文稿库，再导入。"
            return
        }
        let inbox = URL.documentsDirectory.appendingPathComponent("Inbox", isDirectory: true).standardizedFileURL.path + "/"
        let isCopy = url.standardizedFileURL.path.hasPrefix(inbox)
        importFiles([url], into: try? store?.inbox()) {
            if isCopy { try? FileManager.default.removeItem(at: url) }
        }
    }
}
