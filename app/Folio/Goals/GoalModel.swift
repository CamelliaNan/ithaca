import FolioKit
import SwiftUI

/// 一个组的合计、目标和写作历史。
struct GroupSummary: Sendable {
    var sheets: Int
    var stats: TextStatistics
    var goal: GroupGoal?
    var history: WritingHistory

    func progress(now: Date = Date()) -> GroupGoalProgress? {
        goal.map { GroupGoalProgress(goal: $0, current: stats, history: history, now: now) }
    }
}

/// 每篇的统计（线程安全），文件大小和修改时间没变就不重算。
final class StatisticsCache: @unchecked Sendable {
    private var store: [String: (Date, Int, TextStatistics)] = [:]
    private let lock = NSLock()

    func stats(of url: URL) -> TextStatistics? {
        let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let mtime = v?.contentModificationDate ?? .distantPast
        let size = v?.fileSize ?? -1
        let key = url.standardizedFileURL.path
        lock.lock()
        if let (t, n, s) = store[key], t == mtime, n == size { lock.unlock(); return s }
        lock.unlock()
        guard let text = try? CoordinatedText.read(url) else { return nil }
        let s = TextStatistics(markdown: text)
        lock.lock()
        store[key] = (mtime, size, s)
        lock.unlock()
        return s
    }
}

/// 组目标（Ulysses §4.7）：算整组合计，给设了目标的组每天记一份快照，侧栏画进度环。
/// 记快照：存盘后最多每 5 分钟一次；关掉文稿、App 退到后台、设目标、打开组信息时马上记。
@MainActor
@Observable
final class GoalModel {
    private(set) var summaries: [String: GroupSummary] = [:]
    private(set) var goalFolders: Set<String> = []
    /// 正在看哪个组的「目标与统计」（每个窗口自己弹，记在 LibraryModel.showingGoals）。
    struct ShownFolder: Identifiable {
        let url: URL
        var id: String { url.path }
    }

    /// 文稿库根 + 每个外部文件夹（各自一套 .folio.json；组目标记在组自己那层）
    private var roots: [URL] = []
    private var lastRecorded: [String: Date] = [:]
    private var dirty: Set<String> = []
    private var pending: Task<Void, Never>?
    private nonisolated static let cache = StatisticsCache()
    static let recordInterval: TimeInterval = 5 * 60

    nonisolated static func key(_ url: URL) -> String {
        var p = url.standardizedFileURL.resolvingSymlinksInPath().path
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    func summary(for folder: URL) -> GroupSummary? { summaries[Self.key(folder)] }

    /// 文稿库 / 外部文件夹换了：找出设了目标的组，算一遍。
    func attach(roots: [URL]) {
        guard roots.map(Self.key) != self.roots.map(Self.key) else { return }
        self.roots = roots
        summaries = [:]
        goalFolders = []
        guard !roots.isEmpty else { return }
        Task {
            let found = await Task.detached(priority: .utility) { roots.flatMap(Self.foldersWithGoals(under:)) }.value
            goalFolders = Set(found.map(Self.key))
            for f in found { await refresh(f, record: true) }
        }
    }

    /// 这个组归哪个根（文稿库 / 某个外部文件夹）
    private func root(of folder: URL) -> URL? {
        let k = Self.key(folder)
        return roots.first { let r = Self.key($0); return k == r || k.hasPrefix(r + "/") }
    }

    /// 重算一个组；有目标且 record 为真时记一份今天的快照。
    func refresh(_ folder: URL, record: Bool, force: Bool = false) async {
        guard let root = root(of: folder) else { return }
        let key = Self.key(folder)
        let shouldRecord = record && (force || (lastRecorded[key].map { Date().timeIntervalSince($0) >= Self.recordInterval } ?? true))
        let summary = await Task.detached(priority: .utility) { () -> GroupSummary in
            let store = LibraryStore(root: root)
            let total = GroupStatistics.total(under: folder) { Self.cache.stats(of: $0) }
            let goal = store.groupGoal(of: folder)
            if goal != nil, shouldRecord {
                _ = try? store.recordHistory(total.stats, for: folder)
            }
            return GroupSummary(sheets: total.sheets, stats: total.stats, goal: goal, history: store.writingHistory(of: folder))
        }.value
        if summary.goal != nil, shouldRecord {
            lastRecorded[key] = Date()
            dirty.remove(key)
        }
        summaries[key] = summary
        if summary.goal != nil { goalFolders.insert(key) } else { goalFolders.remove(key) }
        onChange()
    }

    /// 进度变了（小组件跟着换）
    @ObservationIgnored var onChange: () -> Void = {}

    func setGoal(_ goal: GroupGoal?, for folder: URL) {
        guard let root = root(of: folder) else { return }
        try? LibraryStore(root: root).setGroupGoal(goal, for: folder)
        Task { await refresh(folder, record: true, force: true) }
    }

    // MARK: 文稿存盘 / 关闭

    /// 存盘后：这篇所在的、设了目标的上级组过一会儿重算（打字时不每次都算）。
    func sheetSaved(_ url: URL) {
        let folders = goalAncestors(of: url)
        guard !folders.isEmpty else { return }
        dirty.formUnion(folders.map(Self.key))
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            for f in folders { await refresh(f, record: true) }
        }
    }

    func sheetClosed(_ url: URL) {
        let folders = goalAncestors(of: url)
        guard !folders.isEmpty else { return }
        Task { for f in folders { await refresh(f, record: true, force: true) } }
    }

    /// 退到后台：改过的组马上记一份，免得今天写的算到明天。
    func flush() {
        guard !dirty.isEmpty else { return }
        let folders = dirty.map { URL(fileURLWithPath: $0, isDirectory: true) }
        Task { for f in folders { await refresh(f, record: true, force: true) } }
    }

    private func goalAncestors(of url: URL) -> [URL] {
        guard let root = root(of: url) else { return [] }
        let rootKey = Self.key(root)
        var result: [URL] = []
        var folder = url.deletingLastPathComponent()
        while Self.key(folder).hasPrefix(rootKey) {
            if goalFolders.contains(Self.key(folder)) { result.append(folder) }
            if Self.key(folder) == rootKey { break }
            folder = folder.deletingLastPathComponent()
        }
        return result
    }

    nonisolated static func foldersWithGoals(under root: URL) -> [URL] {
        let store = LibraryStore(root: root)
        var result: [URL] = []
        var stack = [root]
        while let folder = stack.popLast() {
            if store.groupGoal(of: folder) != nil { result.append(folder) }
            let subs = (try? LibraryScanner.contents(of: folder).folders) ?? []
            stack.append(contentsOf: subs)
        }
        return result
    }
}
