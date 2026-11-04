import FolioKit
import SwiftUI

/// 「导出」子菜单：导出预览… / 复制为… / 存成…（编辑器工具栏、列表右键、分组右键共用）。
/// 存成的排版格式用上次在导出预览里选的样式。
struct ExportMenu: View {
    let title: String
    let urls: [URL]
    let exportTitle: String
    @Environment(LibraryModel.self) private var library
    @Environment(ExportStyles.self) private var styles
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Menu(title, systemImage: "square.and.arrow.up") {
            Button("导出预览…", systemImage: "doc.text.magnifyingglass") {
                ExportPreviewLauncher.open(ExportTarget(urls: urls, title: exportTitle), library: library, openWindow: openWindow)
            }
            Section("复制为") {
                ForEach(CopyFormat.allCases) { f in
                    Button(f.title) { library.copy(urls, as: f) }
                }
            }
            // 项目里的用这个项目上次用的样式
            let style = library.core.exportStyle(for: urls, styles: styles)
            Section("存成（「\(style.name)」样式）") {
                ForEach(ExportFormat.allCases) { f in
                    Button("\(f.title)…") {
                        styles.lastFormat = f
                        library.export(urls, as: f, title: exportTitle, style: style, author: styles.author)
                    }
                }
            }
        }
        .disabled(urls.isEmpty)
    }
}

/// 打开导出预览：Mac 是单独的窗口（可以和编辑器并排，改了正文跟着变），手机 / iPad 弹出来。
enum ExportPreviewLauncher {
    static let windowID = "exportPreview"

    @MainActor
    static func open(_ target: ExportTarget, library: LibraryModel, openWindow: OpenWindowAction) {
        library.core.flushEditors()
        #if os(macOS)
        openWindow(id: windowID, value: target)
        #else
        library.previewTarget = target
        #endif
    }
}
