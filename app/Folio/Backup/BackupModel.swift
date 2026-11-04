import FolioKit
import SwiftUI

/// 本地自动备份（和 Ulysses 一样）：开着满 5 分钟后做第一份，之后每小时一份，文稿库没改动就跳过；
/// 按小时 / 天 / 周 / 月保留，手动备份锁定不清。只备份 Folio 自己的文稿库，外部文件夹不备份。
/// 备份放在 App 自己的数据目录里，只在这台设备上。
@MainActor
@Observable
final class BackupModel {
    private(set) var backups: [Backup] = []
    private(set) var isWorking = false
    var errorMessage: String?
    /// 恢复完「去看看」：手机上连外面的设置面板一起收起（设置面板盯着这个数）。Mac 的备份窗由窗口自己关。
    private(set) var closeRequests = 0

    func close() {
        closeRequests += 1
    }

    private(set) var root: URL?
    /// 从什么时候开始算「开着」：Mac 是启动时，手机每次回到前台重新算。
    private var activeSince: Date? = Date()
    /// 上次检查的时间（没改动跳过也算），免得每分钟都去比一遍。
    private var lastCheck: Date?
    private var loop: Task<Void, Never>?

    private var warmUp = BackupSchedule.warmUp
    private var interval = BackupSchedule.interval
    private var tick: Duration = .seconds(60)

    init() {
        #if DEBUG
        // 调试：-FolioBackupWarmUp <秒> -FolioBackupInterval <秒> 把等待时间改短（自测用）
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-FolioBackupWarmUp"), i + 1 < args.count, let s = Double(args[i + 1]) { warmUp = s; tick = .seconds(1) }
        if let i = args.firstIndex(of: "-FolioBackupInterval"), i + 1 < args.count, let s = Double(args[i + 1]) { interval = s; tick = .seconds(1) }
        #endif
    }

    static func folder(for root: URL) -> URL {
        URL.applicationSupportDirectory
            .appending(path: "Backups.noindex", directoryHint: .isDirectory)
            .appending(path: root.lastPathComponent, directoryHint: .isDirectory)
    }

    private var store: BackupStore? { root.map { BackupStore(folder: Self.folder(for: $0)) } }

    var folder: URL? { root.map(Self.folder(for:)) }

    /// 文稿库换了（或第一次有了）。
    func attach(root: URL?) {
        guard root?.standardizedFileURL != self.root?.standardizedFileURL else { return }
        self.root = root
        lastCheck = nil
        refresh()
        DebugLog.write("backup attach: \(root?.lastPathComponent ?? "nil"), \(backups.count) backups")
        if loop == nil {
            loop = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.checkSchedule()
                    try? await Task.sleep(for: self?.tick ?? .seconds(60))
                }
            }
        }
    }

    func setActive(_ active: Bool) {
        if active {
            if activeSince == nil { activeSince = Date() }
        } else {
            activeSince = nil
        }
    }

    func refresh() {
        backups = store?.list() ?? []
    }

    private func checkSchedule() async {
        guard root != nil, !isWorking, let activeSince else { return }
        let latest = [backups.first?.date, lastCheck].compactMap { $0 }.max()
        guard BackupSchedule.isDue(last: latest, activeSince: activeSince, now: Date(), warmUp: warmUp, interval: interval) else { return }
        lastCheck = Date()
        await run(locked: false)
    }

    /// 手动备份：不管有没有改动都做一份，锁定，不会被自动清理。
    func backupNow() async {
        await run(locked: true)
    }

    private func run(locked: Bool) async {
        guard let root, let folder else { return }
        isWorking = true
        defer { isWorking = false }
        let result = await Task.detached(priority: .utility) { () -> Result<Backup?, Error> in
            Result {
                let store = BackupStore(folder: folder)
                let made = try store.create(from: root, locked: locked)
                try store.prune()
                return made
            }
        }.value
        refresh()
        switch result {
        case .success(let made):
            DebugLog.write("backup \(locked ? "manual" : "auto"): \(made?.url.lastPathComponent ?? "unchanged, skipped"); total \(backups.count)")
        case .failure(let error):
            DebugLog.write("backup failed: \(error)")
            if locked { errorMessage = "备份没成功：\(error.localizedDescription)" }
        }
    }

    func setLocked(_ backup: Backup, _ locked: Bool) {
        guard let store else { return }
        do { _ = try store.setLocked(backup, locked) } catch { errorMessage = error.localizedDescription }
        refresh()
    }

    /// 删掉一份备份（用户在列表里确认过）。
    func delete(_ backup: Backup) {
        guard let store else { return }
        do { try store.delete(backup) } catch { errorMessage = error.localizedDescription }
        refresh()
    }
}
