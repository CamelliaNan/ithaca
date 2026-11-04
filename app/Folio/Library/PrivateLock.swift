import LocalAuthentication
import Observation
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 私密组的锁：标了私密的组，每次启动都是锁着的，进去要触控 ID / 面容 ID / 设备密码；
/// 解开后这次会话里能用，切到后台超过 5 分钟、或手动「锁上」就重新锁。所有私密组共用一把锁。
/// 只是 App 里看不见：文稿还是明文 .md 躺在 iCloud 里（文稿永远是纯 .md），访达、系统 Spotlight 照样能看到。
@MainActor
@Observable
final class PrivateLock {
    private(set) var isUnlocked = false
    private(set) var isUnlocking = false
    /// 锁上时要收拾界面（关掉开着的私密文稿、侧栏退出私密组）
    @ObservationIgnored var onLock: (() -> Void)?
    /// 切到后台多久再锁（秒）
    static let relockAfter: TimeInterval = 300
    private var leftAt: Date?
    private var pending: Task<Void, Never>?

    init() {
        #if DEBUG
        // 自测：-FolioPrivateUnlocked 启动就是解开的（模拟器没有面容 ID）
        if ProcessInfo.processInfo.arguments.contains("-FolioPrivateUnlocked") { isUnlocked = true }
        #endif
        observe()
    }

    var methodName: String { AppLock.shared?.methodName ?? "设备密码" }

    /// 弹系统验证；过了返回 true
    @discardableResult
    func unlock() async -> Bool {
        if isUnlocked { return true }
        guard !isUnlocking else { return false }
        isUnlocking = true
        defer { isUnlocking = false }
        let ctx = LAContext()
        ctx.localizedCancelTitle = "取消"
        do {
            if try await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "查看私密组") {
                isUnlocked = true
                return true
            }
        } catch {}
        return false
    }

    func lock() {
        guard isUnlocked else { return }
        isUnlocked = false
        onLock?()
    }

    private func left() {
        guard isUnlocked else { return }
        leftAt = Date()
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.relockAfter))
            guard !Task.isCancelled, let self, self.leftAt != nil else { return }
            self.lock()
        }
    }

    private func came() {
        pending?.cancel()
        if let leftAt, Date().timeIntervalSince(leftAt) >= Self.relockAfter { lock() }
        leftAt = nil
    }

    private func observe() {
        let center = NotificationCenter.default
        #if os(macOS)
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.left() }
        }
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.came() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lock() }
        }
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lock() }
        }
        #else
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.left() }
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.came() }
        }
        #endif
    }
}

/// 列表位置上盖的：这个组是私密的，锁着
struct PrivateLockedView: View {
    @Environment(LibraryModel.self) private var library
    let folder: URL

    var body: some View {
        let lock = library.core.privateLock
        VStack(spacing: 14) {
            Image(systemName: "lock.fill").font(.system(size: 36)).foregroundStyle(.secondary)
            Text("「\(folder.lastPathComponent)」是私密组").font(.headline)
            Button {
                Task { if await lock.unlock() { library.reloadSheets() } }
            } label: {
                Text("解锁查看").frame(minWidth: 90)
            }
            .buttonStyle(.borderedProminent)
            .disabled(lock.isUnlocking)
            Text("用\(lock.methodName)解开。切到别处 5 分钟后自动再锁。").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}
