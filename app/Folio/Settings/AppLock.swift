import LocalAuthentication
import Observation
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 密码锁（Ulysses 的 Passcode Lock）：离开 Folio 一段时间后盖住所有窗口，用触控 ID / 面容 ID / 这台设备的密码解开。
/// 不另设 Folio 自己的密码（就不会有「忘了密码」）。只是界面上的锁，磁盘上的文稿不加密（和 Ulysses 一样）。
@MainActor
@Observable
final class AppLock {
    /// App 里那一份（快捷指令「读取文稿」看锁着没有）
    static var shared: AppLock?

    /// 开着锁
    var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Keys.enabled)
            if !enabled { isLocked = false }
            // 开了锁就把文稿从系统搜索里拿掉、小组件和主屏快捷操作不露标题，关了再放回去
            LibraryCore.shared?.updateSpotlight()
            LibraryCore.shared?.publishWidgetSnapshot()
            LibraryCore.shared?.publishQuickActions()
        }
    }
    /// 离开多久后锁（秒）：0 是一离开就锁
    var delay: Int {
        didSet { UserDefaults.standard.set(delay, forKey: Keys.delay) }
    }
    private(set) var isLocked = false
    /// 不在前台（手机切到别的 App、多任务界面）：盖住内容，免得在 App 切换器的缩略图里露出来
    private(set) var isCovered = false
    private(set) var isUnlocking = false
    /// 这次锁住后已经自动弹过一次验证（取消了就等用户点「解锁」，不一直弹）
    private var prompted = false
    private var leftAt: Date?

    static let delays: [(seconds: Int, title: String)] = [(0, "立刻"), (60, "1 分钟"), (180, "3 分钟"), (300, "5 分钟"), (900, "15 分钟"), (3600, "1 小时")]

    private enum Keys {
        static let enabled = "appLockEnabled"
        static let delay = "appLockDelay"
    }

    init() {
        enabled = UserDefaults.standard.bool(forKey: Keys.enabled)
        delay = UserDefaults.standard.object(forKey: Keys.delay) as? Int ?? 60
        isLocked = enabled
        observe()
    }

    /// 这台设备能不能用（没设开机密码 / 锁屏密码就锁不了）。
    var isAvailable: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    /// 用什么解锁（设置里写给用户看）。
    var methodName: String {
        let ctx = LAContext()
        _ = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch ctx.biometryType {
        case .faceID: return "面容 ID 或设备密码"
        case .touchID: return "触控 ID 或登录密码"
        case .opticID: return "视线 ID 或设备密码"
        default: return "设备密码"
        }
    }

    func lock() {
        guard enabled, !isLocked else { return }
        isLocked = true
        prompted = false
        dropKeyboardFocus()
    }

    /// 弹系统的验证。auto：锁屏盖上来时自动弹的（只弹一次）。
    func unlock(auto: Bool = false) async {
        guard isLocked, !isUnlocking else { return }
        if auto {
            guard !prompted else { return }
            prompted = true
        }
        isUnlocking = true
        defer { isUnlocking = false }
        let ctx = LAContext()
        ctx.localizedCancelTitle = "取消"
        do {
            if try await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "解锁 Ithaca") {
                isLocked = false
                isCovered = false
            }
        } catch {
            // 取消了、或验证没过：留在锁屏，等用户再点
        }
    }

    // MARK: - 什么时候锁

    private var pending: Task<Void, Never>?

    private func left() {
        leftAt = Date()
        #if os(iOS)
        // 手机：一离开就先盖住（App 切换器的缩略图里不露字）；Mac 上切到别的 App 时窗口还看得见，不盖
        if enabled { isCovered = true }
        #endif
        guard enabled else { return }
        if delay == 0 { lock(); return }
        // 离开满时间了还没回来：锁上（Mac 上窗口就盖住了）
        pending?.cancel()
        let seconds = delay
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.leftAt != nil else { return }
            self.lock()
        }
    }

    private func came() {
        pending?.cancel()
        isCovered = false
        if enabled, let leftAt, Date().timeIntervalSince(leftAt) >= Double(delay) { lock() }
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
        // 屏幕睡了、锁屏了：马上锁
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
        // 下拉通知中心、多任务界面：先盖住（不算离开）
        center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.enabled == true { self?.isCovered = true } }
        }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.leftAt == nil { self?.isCovered = false } }
        }
        #endif
    }

    /// 锁上时把光标从编辑器里拿走：不然盖着锁屏也能往正文里打字。
    private func dropKeyboardFocus() {
        #if os(macOS)
        for window in NSApp.windows { window.makeFirstResponder(nil) }
        #else
        for scene in UIApplication.shared.connectedScenes {
            (scene as? UIWindowScene)?.windows.forEach { $0.endEditing(true) }
        }
        #endif
    }
}

/// 盖在窗口上的锁屏。
struct LockScreen: View {
    @Environment(AppLock.self) private var lock
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Rectangle().fill(.background)
            if lock.isLocked {
                VStack(spacing: 16) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text("Ithaca 已锁住")
                        .font(.title3.weight(.semibold))
                    Button {
                        Task { await lock.unlock() }
                    } label: {
                        Text("解锁").frame(minWidth: 80)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(lock.isUnlocking)
                    Text("用\(lock.methodName)解开").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .ignoresSafeArea()
        .task(id: scenePhase) {
            if scenePhase == .active { await lock.unlock(auto: true) }
        }
    }
}

extension View {
    /// 锁住时盖上锁屏；不在前台时（开着锁的话）盖住内容。
    func appLock(_ lock: AppLock) -> some View {
        overlay {
            if lock.isLocked || lock.isCovered {
                LockScreen().environment(lock)
            }
        }
    }
}
