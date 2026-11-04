import AppIntents
import FolioKit
import SwiftUI
import WidgetKit

/// 控件（控制中心、锁屏、操作按钮）：新建文稿、接着写（上次打开的那篇）、搜索。点了打开 Folio 做（folio:// 链接）。
struct NewSheetControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.ethanys.folio.control.new-sheet") {
            ControlWidgetButton(action: OpenFolioIntent(target: .newSheet)) {
                Label("新建文稿", systemImage: "square.and.pencil")
            }
        }
        .displayName("新建文稿")
        .description("在 Ithaca 的收件箱里新建一篇。")
    }
}

struct ContinueWritingControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.ethanys.folio.control.continue") {
            ControlWidgetButton(action: OpenFolioIntent(target: .last)) {
                Label("接着写", systemImage: "pencil.line")
            }
        }
        .displayName("接着写")
        .description("打开上次在 Ithaca 里打开的那篇。")
    }
}

struct SearchControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.ethanys.folio.control.search") {
            ControlWidgetButton(action: OpenFolioIntent(target: .search)) {
                Label("在 Ithaca 里搜索", systemImage: "magnifyingglass")
            }
        }
        .displayName("在 Ithaca 里搜索")
        .description("打开 Ithaca 的快速打开。")
    }
}
