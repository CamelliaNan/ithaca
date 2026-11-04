import FolioKit
import Foundation
#if os(iOS)
import UIKit
#endif

/// 最近打开的几篇（这台设备上，相对文稿库的路径，新的在前）：控制中心「上一篇」、folio://open-last、主屏快捷操作「接着写」、小组件用。
extension LibraryCore {
    static let recentSheetsKey = "recentSheets"

    var recentSheetIDs: [String] { UserDefaults.standard.stringArray(forKey: Self.recentSheetsKey) ?? [] }

    func noteVisited(_ url: URL) {
        guard isInLibrary(url), !isPrivate(url) else { return }
        let id = identifier(of: url)
        var ids = recentSheetIDs.filter { $0 != id }
        ids.insert(id, at: 0)
        UserDefaults.standard.set(Array(ids.prefix(10)), forKey: Self.recentSheetsKey)
        publishQuickActions()
        publishWidgetSnapshot()
    }

    /// 上次打开的那篇（还在的；改了名、扔了的跳过）。
    func lastSheet() -> URL? {
        recentSheetIDs.lazy.compactMap { try? self.sheet($0) }.first
    }

    /// 主屏长按图标的菜单：「新建文稿」「搜索」是写在 Info.plist 里的；这里加一条「接着写：上次那篇」。
    func publishQuickActions() {
        #if os(iOS)
        guard let url = lastSheet() else {
            UIApplication.shared.shortcutItems = []
            return
        }
        // 开着密码锁：不在主屏上露标题。还在 iCloud 上的不读（读它会在主线程上等下载），用文件名
        var subtitle: String?
        if !(AppLock.shared?.enabled ?? false) {
            let stem = url.deletingPathExtension().lastPathComponent
            let title = CloudDownloads.isPlaceholder(url) ? stem : SheetPreview(text: LibraryModel.readPrefix(url)).title
            subtitle = title.isEmpty ? stem : title
        }
        UIApplication.shared.shortcutItems = [
            UIApplicationShortcutItem(type: QuickAction.continueWriting.rawValue, localizedTitle: "接着写",
                                      localizedSubtitle: subtitle,
                                      icon: UIApplicationShortcutIcon(systemImageName: "pencil.line"), userInfo: nil)
        ]
        #endif
    }
}

/// 主屏快捷操作（长按 Folio 图标，Ulysses §8.3）：都转成 folio:// 链接，走和别的 App 发来的链接同一条路。
enum QuickAction: String {
    case newSheet = "com.ethanys.folio.new-sheet"
    case search = "com.ethanys.folio.search"
    case continueWriting = "com.ethanys.folio.continue"

    var link: URL {
        switch self {
        case .newSheet: FolioTarget.newSheet.link
        case .search: FolioTarget.search.link
        case .continueWriting: FolioTarget.last.link
        }
    }
}

#if os(iOS)
/// 收主屏快捷操作：SwiftUI 没有现成的入口，要自己的 App / 场景代理（窗口还是 SwiftUI 管）。
final class FolioAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        // 冷启动：从快捷操作点进来的，等窗口出来再做
        if let item = options.shortcutItem { FolioSceneDelegate.perform(item) }
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = FolioSceneDelegate.self
        return config
    }
}

final class FolioSceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem) async -> Bool {
        Self.perform(shortcutItem)
    }

    @discardableResult
    @MainActor
    static func perform(_ item: UIApplicationShortcutItem) -> Bool {
        guard let action = QuickAction(rawValue: item.type), let core = LibraryCore.shared else { return false }
        DebugLog.write("quick action: \(item.type)")
        core.handleLink(action.link)
        return true
    }
}
#endif
