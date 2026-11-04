import FolioKit
import SwiftUI

@main
struct FolioApp: App {
    #if os(iOS)
    // 主屏快捷操作（长按图标）要经 App / 场景代理收
    @UIApplicationDelegateAdaptor(FolioAppDelegate.self) private var appDelegate
    #endif
    @State private var core: LibraryCore
    @State private var settings = SettingsStore()
    @State private var backups: BackupModel
    @State private var goals: GoalModel
    @State private var exportStyles = ExportStyles()
    @State private var aiProviders = AIProviderStore()
    @State private var appLock: AppLock

    init() {
        #if os(macOS)
        // 不让系统按「上次退出时的窗口」恢复：上次没开着窗口的话，这次启动就会一个窗口都没有（实测踩过）。
        // 窗口大小、侧栏宽度照样会记住；上次打开的文稿由 Folio 自己记。
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
        #endif
        // 导出 HTML / PDF 时公式画成图片
        MarkdownExport.mathHTML = { MathCache.exportHTML(latex: $0, display: $1) }
        let core = LibraryCore()
        // 文稿改名 / 搬家：AI 对话（按路径存）跟着走
        FileOps.onMoved = { from, to in Task { @MainActor in AIPanelModel.moved(from: from, to: to) } }
        let backups = BackupModel()
        // 自动备份从启动就开始计时，不靠窗口在不在（Mac 上关了窗口 App 还开着）
        backups.attach(root: core.root)
        let goals = GoalModel()
        goals.attach(roots: core.goalRoots)
        core.onSheetSaved = { [weak goals] in goals?.sheetSaved($0) }
        core.onSheetClosed = { [weak goals] in goals?.sheetClosed($0) }
        // 小组件上的项目进度
        core.groupGoal = { [weak goals] url in
            guard let s = goals?.summary(for: url), let goal = s.goal, let p = s.progress() else { return nil }
            return (p, goal.metric, goal.daily)
        }
        goals.onChange = { [weak core] in core?.publishWidgetSnapshot() }
        // 快捷指令动作（FolioIntents）用的是同一份文稿库和密码锁
        let appLock = AppLock()
        LibraryCore.shared = core
        AppLock.shared = appLock
        #if os(macOS)
        // 给外部 AI 用的 MCP 服务器（设置里开了才起）
        if MCPServer.isEnabled { MCPServer.shared.start() }
        #endif
        // 控制中心的控件按下去（OpenFolioIntent）
        FolioIntentRouter.open = { [weak core] in core?.handleLink($0) }
        _appLock = State(initialValue: appLock)
        #if DEBUG
        // 调试：-FolioIntentSelfTest 把快捷指令动作在 App 里跑一遍就退出
        if ProcessInfo.processInfo.arguments.contains("-FolioIntentSelfTest") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                await IntentSelfTest.run(core: core, lock: appLock)
            }
        }
        #endif
        _core = State(initialValue: core)
        _backups = State(initialValue: backups)
        _goals = State(initialValue: goals)
        #if DEBUG
        // 调试：-FolioAIScript 按脚本跑 AI 面板（真模型自测）
        AIScriptRunner.providers = aiProviders
        #endif
    }

    var body: some Scene {
        // 每个窗口（Mac 的窗口和标签页、iPad 的窗口）有自己的侧栏、列表和两个编辑器，文稿库共用一份
        WindowGroup(id: LibraryWindow.id) {
            LibraryWindow(core: core)
                .environment(core)
                .environment(settings)
                .environment(backups)
                .environment(goals)
                .environment(exportStyles)
                .environment(aiProviders)
                .environment(appLock)
                .appLock(appLock)
                .preferredColorScheme(settings.colorScheme)
        }
        #if os(macOS)
        .defaultSize(width: 1300, height: 860)
        .defaultLaunchBehavior(.presented)
        .commands { FolioCommands(core: core, settings: settings, backups: backups, exportStyles: exportStyles) }
        #endif
        #if os(macOS)
        // 导出预览：单独的窗口，可以和编辑器并排，正文存了跟着重排
        WindowGroup("导出预览", id: ExportPreviewLauncher.windowID, for: ExportTarget.self) { $target in
            if let target {
                ExportPreviewView(target: target)
                    .environment(core)
                    .environment(exportStyles)
                    .appLock(appLock)
                    .preferredColorScheme(settings.colorScheme)
            }
        }
        .defaultSize(width: 1040, height: 860)
        // folio:// 链接不交给预览窗口
        .handlesExternalEvents(matching: [])
        #endif
        #if os(macOS)
        Settings {
            SettingsView()
                .environment(settings)
                .environment(appLock)
                .environment(aiProviders)
        }
        #endif
    }

}
