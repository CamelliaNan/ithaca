#if os(macOS)
import AppKit
#endif
import CoreSpotlight
import FolioKit
import SwiftUI

extension FocusedValues {
    /// 当前窗口（菜单命令对它做）。
    @Entry var library: LibraryModel?
}

/// 一个窗口：自己的侧栏、列表和两个编辑器（LibraryModel），文稿库共用（LibraryCore）。
/// Mac 上新建窗口 ⌥⌘N、新建标签页 ⌘T；iPad 上可以开几个窗口并排。
struct LibraryWindow: View {
    static let id = "library"
    @State private var model: LibraryModel
    @Environment(\.scenePhase) private var scenePhase

    init(core: LibraryCore) {
        _model = State(wrappedValue: LibraryModel(core: core))
    }

    var body: some View {
        LibraryView()
            .environment(model)
            .focusedSceneValue(\.library, model)
            .onAppear { model.attach() }
            .onDisappear { model.detach() }
            // folio:// 链接：已经开着的窗口接（不然 Mac 上每来一个链接就多开一个窗口）
            .onOpenURL { url in
                // 访达里双击、「打开方式 → Folio」、拖到程序坞图标上：Mac 上的 .md 就地打开，别的导入一份
                if url.isFileURL {
                    model.openFromOutside(url)
                } else {
                    model.core.handle(url, in: model)
                }
            }
            // 在系统搜索（Spotlight）里点了一篇
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return }
                model.core.handle(FolioURL.link("open", ["id": id]), in: model)
            }
            // 系统搜索里点了「在 Folio 中搜索」：系统搜索不搜正文（iOS 的 bug，见 SpotlightIndex），交给快速打开搜
            .onContinueUserActivity(CSQueryContinuationActionType) { activity in
                guard let query = activity.userInfo?[CSSearchQueryString] as? String, !query.isEmpty else { return }
                model.show(.search(query))
            }
            .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active {
                    model.core.activeWindow = model
                    model.core.drainSharedQueue()
                }
            }
            #if os(macOS)
            .background(WindowAccessor { model.windowAttached($0) })
            #endif
    }
}

#if os(macOS)
/// 拿到 SwiftUI 窗口背后的 NSWindow（并标签页、知道哪个窗口在前面）。
struct WindowAccessor: NSViewRepresentable {
    var onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> WindowReportingView {
        let view = WindowReportingView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: WindowReportingView, context: Context) {}
}

final class WindowReportingView: NSView {
    var onWindow: ((NSWindow) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window { onWindow?(window) }
    }
}

extension LibraryModel {
    func windowAttached(_ w: NSWindow) {
        guard window !== w else { return }
        window = w
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: w, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.core.activeWindow = self
            }
        }
        mergeIntoTab()
    }

    /// 新标签页：并到开它的那个窗口的标签里。
    func mergeIntoTab() {
        guard let w = window, let source = pendingTabSource?.window, source !== w else { return }
        pendingTabSource = nil
        source.addTabbedWindow(w, ordered: .above)
        w.makeKeyAndOrderFront(nil)
    }
}
#endif
