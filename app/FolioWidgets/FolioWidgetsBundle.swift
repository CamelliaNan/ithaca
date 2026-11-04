import SwiftUI
import WidgetKit

/// 小组件和控件（Ulysses §8.3）：新建文稿、收件箱、项目；控制中心 / 锁屏 / 操作按钮的「新建文稿」「接着写」「搜索」。
/// 显示的东西都来自 App 写进共享钥匙串的那一小份（WidgetSnapshot），点了走 folio:// 链接回到 Folio。
@main
struct FolioWidgetsBundle: WidgetBundle {
    var body: some Widget {
        NewSheetWidget()
        InboxWidget()
        ProjectWidget()
        NewSheetControl()
        ContinueWritingControl()
        SearchControl()
    }
}
