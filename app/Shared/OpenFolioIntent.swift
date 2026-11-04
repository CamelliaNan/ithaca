import AppIntents
import FolioKit
import Foundation

// App 和小组件扩展都编进去的（控件按下去要在 App 里做：系统只在两边都有这个动作、且标了 openAppWhenRun 时把 Folio 叫起来执行）。

enum FolioTarget: String, AppEnum {
    case newSheet, last, search

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "打开")
    static let caseDisplayRepresentations: [FolioTarget: DisplayRepresentation] = [
        .newSheet: "新建文稿", .last: "接着写", .search: "搜索",
    ]

    /// 和主屏快捷操作、小组件一样走 folio:// 链接
    var link: URL {
        switch self {
        case .newSheet: FolioURL.link("new-sheet", ["open": "yes"])
        case .last: FolioURL.link("open-last")
        case .search: FolioURL.link("search")
        }
    }
}

/// App 启动时放进来：把链接交给文稿库（LibraryCore.handleLink）。小组件扩展里是空的（动作不在那边执行）。
enum FolioIntentRouter {
    @MainActor static var open: ((URL) -> Void)?
}

/// 控件按下去：打开 Folio 里对应的地方（新建一篇、上次那篇、快速打开）
struct OpenFolioIntent: AppIntent {
    static let title: LocalizedStringResource = "打开 Ithaca"
    static let isDiscoverable = false
    static let openAppWhenRun = true

    @Parameter(title: "打开")
    var target: FolioTarget

    init() {}

    init(target: FolioTarget) {
        self.target = target
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        FolioIntentRouter.open?(target.link)
        return .result()
    }
}
