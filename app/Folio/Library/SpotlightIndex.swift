import CoreSpotlight
import FolioKit
import Foundation
import UniformTypeIdentifiers

/// Spotlight（Ulysses §8.3）：文稿库里的文稿放进系统搜索（手机下拉搜索、Mac 的 Spotlight），点了在 Folio 里打开那篇。
/// 只在这台设备上（系统的索引不出设备）。归档了的项目、模板组不放；开着密码锁时什么都不放（锁着也能在系统搜索里看到正文就没意思了）。
/// 记下每篇放进去时的修改时间，只重放改过的、删掉不在了的。
/// ⚠️ 手机上系统搜索只拿标题（displayName）匹配，正文（textContent）放进去了也不搜：iOS 17 起的系统 bug（Apple 论坛 FB16995719 等，iOS 26 仍在），
/// 模拟器实测中英文都搜不到、App 里用 CSSearchQuery 查 textContent 又查得到。所以 Info.plist 开了 CoreSpotlightContinuation：
/// 系统搜索里多一行「在 Folio 中搜索」，点了交给快速打开搜正文（LibraryWindow）。Mac 上 Spotlight 搜正文据说是好的。
extension LibraryCore {
    nonisolated static let spotlightDomain = "com.ethanys.folio.sheet"

    func updateSpotlight() {
        spotlightTask?.cancel()
        spotlightTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled else { return }
            let root = self.root
            let locked = AppLock.shared?.enabled ?? false
            await Task.detached(priority: .background) {
                await SpotlightIndexer.shared.sync(root: locked ? nil : root)
            }.value
        }
    }
}

/// 一次只跑一份（actor），记录存在 App 数据目录的 Spotlight.json。
actor SpotlightIndexer {
    static let shared = SpotlightIndexer()

    private struct Record: Codable {
        /// 哪个文稿库（换了文稿库就全部重放）
        var root: String
        /// 相对路径 → 放进去时的修改时间
        var sheets: [String: Double]
    }

    private let index = CSSearchableIndex(name: "Folio")
    private var recordURL: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Spotlight.json")
    }
    /// 正在跑的那次。新来的一次先叫停它、等它停下再跑——不然开锁时的「全部拿掉」可能被还在放的那次又放回去（审查时发现）
    private var running: Task<Void, Never>?

    /// root 为 nil：清空（没选文稿库、开了密码锁）
    func sync(root: URL?) async {
        let previous = running
        previous?.cancel()
        let task = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await self.run(root: root)
        }
        running = task
        await task.value
    }

    private func run(root: URL?) async {
        var record = (try? Data(contentsOf: recordURL)).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
        guard let root else {
            if record != nil {
                try? await index.deleteSearchableItems(withDomainIdentifiers: [LibraryCore.spotlightDomain])
                try? FileManager.default.removeItem(at: recordURL)
                DebugLog.write("spotlight: cleared")
            }
            return
        }
        if record?.root != root.standardizedFileURL.path {
            try? await index.deleteSearchableItems(withDomainIdentifiers: [LibraryCore.spotlightDomain])
            record = Record(root: root.standardizedFileURL.path, sheets: [:])
        }
        guard var record else { return }

        // 设置还没从 iCloud 下下来的最外层组先不放：可能是归档了的项目（下好了会再来一遍）
        let awaiting = LibraryStore(root: root).foldersAwaitingSettings().map { $0.standardizedFileURL.path + "/" }
        let entries = CloudDownloads.$localOnly.withValue(true) { LibraryModel.activeEntries(root) }
            .filter { e in !awaiting.contains { e.url.standardizedFileURL.path.hasPrefix($0) } }
        var current: [String: SheetEntry] = [:]
        for e in entries { current[FolioURL.identifier(of: e.url, in: root)] = e }
        let removed = record.sheets.keys.filter { current[$0] == nil }
        // 还没从 iCloud 下下来的先不放（下好了再放，有正文）
        let changed = current.filter { id, e in !e.inCloudOnly && record.sheets[id] != e.modified.timeIntervalSince1970 }
        guard !removed.isEmpty || !changed.isEmpty else { return }

        if !removed.isEmpty {
            try? await index.deleteSearchableItems(withIdentifiers: Array(removed))
            for id in removed { record.sheets[id] = nil }
        }
        let batch = Array(changed)
        for start in stride(from: 0, to: batch.count, by: 100) {
            if Task.isCancelled { break }
            let chunk = batch[start..<min(start + 100, batch.count)]
            let items = chunk.map { id, e in Self.item(id: id, entry: e, root: root) }
            do {
                try await index.indexSearchableItems(items)
                for (id, e) in chunk { record.sheets[id] = e.modified.timeIntervalSince1970 }
            } catch {
                DebugLog.write("spotlight: index failed \(error.localizedDescription)")
                break
            }
        }
        try? FileManager.default.createDirectory(at: recordURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(record).write(to: recordURL, options: .atomic)
        DebugLog.write("spotlight: \(changed.count) indexed, \(removed.count) removed, \(record.sheets.count) total")
    }

    private static func item(id: String, entry: SheetEntry, root: URL) -> CSSearchableItem {
        let text = (try? String(contentsOf: entry.url, encoding: .utf8)) ?? ""
        let preview = SheetPreview(text: text)
        let attributes = CSSearchableItemAttributeSet(contentType: UTType(filenameExtension: "md") ?? .plainText)
        attributes.title = preview.title.isEmpty ? entry.url.deletingPathExtension().lastPathComponent : preview.title
        attributes.displayName = attributes.title
        attributes.contentDescription = preview.excerpt.isEmpty ? FolioURL.identifier(of: entry.url.deletingLastPathComponent(), in: root) : preview.excerpt
        attributes.textContent = String(text.prefix(100_000))
        attributes.keywords = entry.meta.keywords
        attributes.contentModificationDate = entry.modified
        attributes.contentCreationDate = entry.created
        let item = CSSearchableItem(uniqueIdentifier: id, domainIdentifier: LibraryCore.spotlightDomain, attributeSet: attributes)
        item.expirationDate = .distantFuture
        return item
    }
}

#if DEBUG
extension SpotlightIndexer {
    nonisolated(unsafe) private static var debugQueries: [CSSearchQuery] = []

    /// 调试：按标题、正文各查一次索引，结果写进调试日志。
    nonisolated static func debugQuery(_ text: String) {
        let escaped = text.replacingOccurrences(of: "\"", with: "\\\"")
        for field in ["title", "textContent"] {
            let context = CSSearchQueryContext()
            context.fetchAttributes = ["title"]
            let query = CSSearchQuery(queryString: "\(field) == \"*\(escaped)*\"cd", queryContext: context)
            var found: [String] = []
            query.foundItemsHandler = { items in
                found += items.map { "\($0.attributeSet.title ?? "?") <\($0.uniqueIdentifier)>" }
            }
            query.completionHandler = { error in
                DebugLog.write("spotlight query \(field) \"\(text)\": \(found.count) found \(found.prefix(5)) \(error.map { "error \($0)" } ?? "")")
            }
            debugQueries.append(query)
            query.start()
        }
    }
}
#endif
