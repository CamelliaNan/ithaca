import FolioKit
import Foundation
#if os(iOS)
import WidgetKit
#endif

/// 小组件那份（WidgetSnapshot）：收件箱、项目（篇数、组目标进度）、最近打开的几篇。
/// 文稿库一变常是一串改动，攒两秒再在后台算；变了才写进钥匙串、叫小组件刷新。只在 iPhone / iPad 上有小组件。
extension LibraryCore {
    func publishWidgetSnapshot() {
        #if os(iOS)
        widgetTask?.cancel()
        widgetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            // 侧栏还没读出来（刚启动）就先不写，不然小组件会先闪成空的
            guard let self, !Task.isCancelled, let root = self.root, !self.tree.isEmpty else { return }
            let recent = self.recentSheetIDs
            let projects: [(node: FolderNode, goal: GroupGoalProgress?, metric: SheetGoal.Metric?, daily: Bool)] =
                self.tree.filter { $0.project != nil && $0.project?.archived != true && !$0.isPrivate }.map { node in
                    let goal = self.groupGoal(node.url)
                    return (node, goal?.progress, goal?.metric, goal?.daily ?? false)
                }
            let inboxCount = self.tree.first { $0.name == LibraryStore.inboxName }?.sheetCount ?? 0
            let locked = AppLock.shared?.enabled ?? false
            var snapshot = await Task.detached(priority: .utility) {
                CloudDownloads.$localOnly.withValue(true) {
                    Self.widgetSnapshot(root: root, inboxCount: inboxCount, recent: locked ? [] : recent, projects: projects)
                }
            }.value
            // 开着密码锁：主屏、锁屏上不露文稿标题
            if locked {
                snapshot.inbox = []
                snapshot.recent = []
                snapshot.locked = true
            }
            guard !Task.isCancelled, self.root == root else { return }
            if snapshot.save() {
                DebugLog.write("widget snapshot: inbox \(snapshot.inboxCount) (\(snapshot.inbox.count) titles), \(snapshot.projects.count) projects, \(snapshot.recent.count) recent, locked \(snapshot.locked)")
                WidgetCenter.shared.reloadAllTimelines()
            }
        }
        #endif
    }

    private nonisolated static func widgetSnapshot(root: URL, inboxCount: Int, recent: [String],
                                                   projects: [(node: FolderNode, goal: GroupGoalProgress?, metric: SheetGoal.Metric?, daily: Bool)]) -> WidgetSnapshot {
        func sheet(_ url: URL, modified: Date? = nil) -> WidgetSnapshot.Sheet {
            let stem = url.deletingPathExtension().lastPathComponent
            let title = CloudDownloads.isPlaceholder(url) ? stem : SheetPreview(text: LibraryModel.readPrefix(url)).title
            let date = modified ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            return .init(id: FolioURL.identifier(of: url, in: root), title: title.isEmpty ? stem : title, modified: date)
        }
        let inboxURL = root.appendingPathComponent(LibraryStore.inboxName, isDirectory: true)
        let inbox = LibraryIndex.entries(inFolder: inboxURL).sorted { $0.modified > $1.modified }.prefix(4).map { sheet($0.url, modified: $0.modified) }
        let recentSheets = recent.lazy.compactMap { id -> URL? in
            guard let url = FolioURL.resolve(id, in: root, sheet: true), FileManager.default.fileExists(atPath: url.path) else { return nil }
            return url
        }.prefix(4).map { sheet($0) }
        func count(_ node: FolderNode) -> Int { node.sheetCount + (node.children ?? []).map(count).reduce(0, +) }
        let projectItems = projects.map { p in
            let goal = p.goal.map { g in
                WidgetSnapshot.Goal(fraction: g.fraction, value: g.value, target: g.target, daily: p.daily,
                                    unit: p.metric?.unit ?? "字", reached: g.state != .inProgress)
            }
            return WidgetSnapshot.Project(id: FolioURL.identifier(of: p.node.url, in: root), name: p.node.name,
                                          icon: p.node.project?.icon ?? ProjectInfo.defaultIcon, color: p.node.project?.color?.rawValue,
                                          sheets: count(p.node), goal: goal, writtenToday: p.goal?.writtenToday)
        }
        return WidgetSnapshot(inboxCount: inboxCount, inbox: Array(inbox), recent: Array(recentSheets), projects: projectItems)
    }
}
