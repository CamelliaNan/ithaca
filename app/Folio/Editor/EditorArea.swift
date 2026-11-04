#if os(macOS)
import AppKit
#endif
import FolioKit
import SwiftUI

/// 编辑器那一栏：一个编辑器，或两个（第二编辑器，Mac ⌥⌘3）左右 / 上下并排。
/// 活动的那个（光标在里面）接列表里点的文稿，工具栏的导出和 Dashboard 也跟着它；不活动的那个变淡（可关）。
struct EditorArea: View {
    @Environment(LibraryModel.self) private var library
    @Environment(SettingsStore.self) private var settings
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    @AppStorage("showDashboard") private var showDashboard = false
    /// 右栏显示哪个：仪表盘 / AI
    @AppStorage("inspectorTab") private var inspectorTab = "dashboard"
    /// 第二编辑器放在下面（不然在右边）。
    @AppStorage("secondEditorBelow") private var below = false
    /// 不活动的那个编辑器变淡（Ulysses 默认也是）。
    @AppStorage("dimInactiveEditor") private var dimInactive = true
    @State private var fraction: CGFloat = 0.5

    private var active: EditorState? { library.activeEditor }
    /// 活动的那一栏开着网页
    private var activePage: URL? { library.activePage }

    #if os(macOS)
    /// 看 PDF 时工具栏右边那组：第几页、缩放（不是 100% 时）、在「预览」中打开（打印、标注、签名去那里）
    private func pdfControls(_ pdf: URL) -> some View {
        HStack(spacing: 10) {
            Label("PDF", systemImage: "doc.richtext")
                .labelStyle(.titleAndIcon)
                .font(.callout)
                .foregroundStyle(.secondary)
            if let position = library.pdfPosition[library.activeSlot], position.count > 0 {
                Text("第 \(position.page) / \(position.count) 页")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if abs(library.pageZoom - 1) > 0.001 {
                Button("\(Int((library.pageZoom * 100).rounded()))%") { library.zoomPage(0) }
                    .help("PDF 缩放：点一下回到按栏宽（⌘0）")
            }
            Button { PDFFiles.openInPreview(pdf) } label: { Label("在「预览」中打开", systemImage: "eye").labelStyle(.titleAndIcon) }
                .help("在「预览」里打印、标注、签名")
        }
    }

    /// 看网页时工具栏右边那组：返回（点过链接时）、源码开关、缩放（不是 100% 时）、刷新、在浏览器中打开、导入成文稿
    private func pageControls(_ page: URL) -> some View {
        let source = library.showsSource(page, in: library.activeSlot)
        let current = library.pageNavigation[library.activeSlot]?.current
        return HStack(spacing: 10) {
            if !source, library.pageCanStep(-1) {
                Button { library.pageStep(-1) } label: { Label("返回", systemImage: "chevron.backward").labelStyle(.titleAndIcon) }
                    .help("回到上一页（⌘[）")
            } else {
                Label("网页", systemImage: "globe")
                    .labelStyle(.titleAndIcon)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Toggle(isOn: Binding(get: { source }, set: { _ in library.toggleSource() })) {
                Label("源码", systemImage: "chevron.left.forwardslash.chevron.right").labelStyle(.titleAndIcon)
            }
            .toggleStyle(.button)
            .disabled(!source && library.pageBrowsedAway)
            .help(library.pageBrowsedAway ? "点链接走开了：先回到这个文件再改源码" : "改源码：左边改，右边网页跟着变（⌥⌘U）")
            if !source, abs(library.pageZoom - 1) > 0.001 {
                Button("\(Int((library.pageZoom * 100).rounded()))%") { library.zoomPage(0) }
                    .help("网页缩放：点一下回到 100%（⌘0）")
            }
            ControlGroup {
                Button { library.pageReloadRequest += 1 } label: { Label("刷新", systemImage: "arrow.clockwise") }
                    .help("文件改过了：重新读一遍")
                Button { NSWorkspace.shared.open(library.pageBrowsedAway ? (current ?? page) : page) } label: {
                    Label("在浏览器中打开", systemImage: "safari").labelStyle(.titleAndIcon)
                }
                Button { library.importFiles([page]) } label: { Label("导入成文稿", systemImage: "square.and.arrow.down").labelStyle(.titleAndIcon) }
                    .disabled(library.root == nil)
                    .help("把网页里的字转成一篇 Markdown 文稿，放进眼前的组（网页本身不动）")
            }
        }
    }
    #endif

    /// 活动编辑器里的几篇（导出、收藏跟着它）；开着网页时是空的——网页不导出、不收藏
    private var activeURLs: [URL] { library.panes[library.activeSlot.rawValue].urls.filter { !ViewOnlyFiles.isViewOnly($0) } }

    var body: some View {
        PaneSplit(showsSecond: library.showsSecondEditor, vertical: below, fraction: $fraction) {
            pane(.primary)
        } second: {
            pane(.secondary)
        }
        // 配色的底色铺满整栏（手机上导航栏底下、屏幕最下面也是）；默认配色照系统的，不加
        .background {
            if settings.editor.palette != .standard {
                Color(settings.editor.palette.background).ignoresSafeArea()
            }
        }
        #if os(macOS)
        // Mac 的工具栏能自定义（Ulysses 41 版）：右键工具栏「自定义工具栏…」，拖进拖出、排顺序。三栏的工具栏都用 folio.main（LibraryView）
        // 默认还是导出、仪表盘两个；快速打开、第二编辑器、导出预览、收藏默认不放，想要的拖进来
        .toolbar(id: "folio.main") {
            ToolbarItem(id: "quickOpen", placement: .primaryAction) {
                Button { library.isQuickOpenPresented = true } label: { Label("快速打开", systemImage: "magnifyingglass") }
                    .disabled(library.root == nil)
            }
            .defaultCustomization(.hidden)
            ToolbarItem(id: "secondEditor", placement: .primaryAction) {
                Button { library.toggleSecondEditor() } label: { Label("第二编辑器", systemImage: "rectangle.split.2x1") }
            }
            .defaultCustomization(.hidden)
            ToolbarItem(id: "favorite", placement: .primaryAction) {
                Button { library.toggleFavorite(Set(activeURLs)) } label: { Label("收藏", systemImage: "heart") }
                    .disabled(activeURLs.isEmpty || !activeURLs.allSatisfy(library.isManaged))
            }
            .defaultCustomization(.hidden)
            ToolbarItem(id: "preview", placement: .primaryAction) {
                Button {
                    ExportPreviewLauncher.open(ExportTarget(urls: activeURLs, title: exportTitle), library: library, openWindow: openWindow)
                } label: { Label("导出预览", systemImage: "doc.text.magnifyingglass") }
                    .disabled(activeURLs.isEmpty)
            }
            .defaultCustomization(.hidden)
            // 弹性空白：编辑器这一栏的按钮靠右，不跟在列表那一栏的按钮后面挤成一长条
            ToolbarSpacer(.flexible)
            // 看网页时这里换成网页自己的几个按钮（网页不导出）；网页上面不再另占一行
            if let page = activePage {
                ToolbarItem(id: "page", placement: .primaryAction) { pageControls(page) }
            } else if let pdf = library.activePDF {
                ToolbarItem(id: "pdf", placement: .primaryAction) { pdfControls(pdf) }
            } else {
                ToolbarItem(id: "export", placement: .primaryAction) {
                    ExportMenu(title: "导出", urls: activeURLs, exportTitle: exportTitle)
                        .menuIndicator(.hidden)
                        .disabled(activeURLs.isEmpty)
                }
            }
            // 右栏开关（开了在右栏里切仪表盘 / AI）；以前是个「仪表盘」表盘图标，和右栏顶上的分段开关重复
            ToolbarItem(id: "dashboard", placement: .primaryAction) {
                Toggle(isOn: $showDashboard) { Label("右栏", systemImage: "sidebar.right") }
                    .toggleStyle(.button)
                    .keyboardShortcut("4")
                    .help("右栏：仪表盘 / AI（⌘4）")
            }
        }
        #else
        .toolbar {
            if !activeURLs.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    ExportMenu(title: "导出", urls: activeURLs, exportTitle: exportTitle)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { library.showAIPanel() } label: { Label("AI", systemImage: "sparkles") }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { showDashboard.toggle() } label: { Label("仪表盘", systemImage: "gauge.with.dots.needle.33percent") }
                    .keyboardShortcut("4")
            }
        }
        #endif
        .inspector(isPresented: $showDashboard) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Picker("右栏", selection: $inspectorTab) {
                        Text("仪表盘").tag("dashboard")
                        Text("AI").tag("ai")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    // AI 面板的「⋯」（自动更新、你的话、清空、累计用量）摆在这一行，面板里不再单占一行
                    if inspectorTab == "ai" {
                        AIMoreMenu(sheet: active?.currentURL)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                if inspectorTab == "ai" {
                    AIPanelView(editor: active, sheet: active?.currentURL)
                } else if let active {
                    DashboardView(url: active.currentURL, editor: active)
                } else {
                    ContentUnavailableView("没有打开的文稿", systemImage: "gauge.with.dots.needle.33percent")
                }
            }
            .inspectorColumnWidth(min: 260, ideal: 320, max: 560)
        }
        #if os(macOS)
        // 标签页的标题是活动编辑器里那篇（窗口标题还是组名）
        .onChange(of: tabTitle, initial: true) { _, title in library.tabTitle = title }
        #endif
    }

    @ViewBuilder
    private func pane(_ slot: EditorSlot) -> some View {
        let p = library.panes[slot.rawValue]
        let isActive = library.activeSlot == slot
        ZStack(alignment: .topLeading) {
            Group {
                if p.urls.count == 1, let pdf = p.urls.first, PDFFiles.isPDF(pdf) {
                    // PDF：只看
                    PDFPageView(url: pdf, slot: slot).id(pdf)
                } else if p.urls.count == 1, let page = p.urls.first, HTMLPages.isPage(page) {
                    #if os(macOS)
                    if library.showsSource(page, in: slot) {
                        // 改源码：左边源码、右边网页
                        HTMLSourceSplit(url: page).id("source:" + page.path)
                    } else {
                        HTMLPageView(url: page, slot: slot).id(page)
                    }
                    #else
                    // 网页：只看
                    HTMLPageView(url: page).id(page)
                    #endif
                } else if !p.urls.isEmpty {
                    EditorScreen(urls: p.urls, focus: p.focus, slot: slot).id(p.urls)
                } else if library.root == nil, slot == .primary {
                    EditorScreen(urls: [], slot: .primary)
                } else if p.selection.count > 1 {
                    ContentUnavailableView("选了 \(p.selection.count) 篇", systemImage: "doc.on.doc",
                                           description: Text("一次最多连着显示 \(LibraryModel.maxEditorSheets) 篇。"))
                } else if slot == .secondary {
                    ContentUnavailableView("第二编辑器", systemImage: "rectangle.split.2x1",
                                           description: Text("点一下这里，再在列表里点一篇，就开在这里。"))
                        .contentShape(Rectangle())
                        .onTapGesture { library.activate(.secondary) }
                } else {
                    ContentUnavailableView("选一篇文稿", systemImage: "text.alignleft")
                        .contentShape(Rectangle())
                        .onTapGesture { library.activate(.primary) }
                }
            }
            .opacity(library.showsSecondEditor && !isActive && dimInactive ? 0.45 : 1)
            if library.showsSecondEditor && isActive {
                secondEditorMenu
            }
        }
    }

    /// 活动的那个编辑器左上角的小按钮（Ulysses 也有）：标出哪个是活动的，点开交换、换方向、关掉。
    private var secondEditorMenu: some View {
        Menu {
            Button("交换两边", systemImage: "arrow.left.arrow.right") { library.swapEditors() }
            Button("切到另一边", systemImage: "arrow.uturn.forward") { library.focusOtherEditor() }
            Button(below ? "改成左右并排" : "改成上下排", systemImage: below ? "rectangle.split.2x1" : "rectangle.split.1x2") { below.toggle() }
            Toggle("不活动的那个变淡", isOn: $dimInactive)
            Divider()
            Button("关闭第二编辑器", systemImage: "xmark") { library.closeSecondEditor() }
        } label: {
            let primary = library.activeSlot == .primary
            Image(systemName: below ? (primary ? "rectangle.tophalf.filled" : "rectangle.bottomhalf.filled")
                                    : (primary ? "rectangle.lefthalf.filled" : "rectangle.righthalf.filled"))
                .accessibilityLabel("第二编辑器")
        }
        .menuIndicator(.hidden)
        .fixedSize()
        #if os(macOS)
        .menuStyle(.borderlessButton)
        #endif
        .foregroundStyle(.secondary)
        .padding(10)
        .help("活动的编辑器：列表里点的文稿开在这里")
    }

    private var exportTitle: String {
        guard let first = activeURLs.first else { return "" }
        return activeURLs.count > 1 ? (library.sidebar?.title ?? first.deletingPathExtension().lastPathComponent) : first.deletingPathExtension().lastPathComponent
    }

    private var tabTitle: String {
        guard let first = activeURLs.first else { return library.sidebar?.title ?? "Ithaca" }
        let name = library.sheets.first { $0.url == first }?.preview.title ?? ""
        let title = name.isEmpty ? first.deletingPathExtension().lastPathComponent : name
        return activeURLs.count > 1 ? "\(title) 等 \(activeURLs.count) 篇" : title
    }
}

/// 两个编辑器并排（左右）或上下，中间一条能拖的分隔线；第二个关着时第一个占满。
/// 第一个始终在同一个位置上（开关第二个、拖分隔线时不重建，光标和滚动位置都不丢）。
struct PaneSplit<First: View, Second: View>: View {
    var showsSecond: Bool
    var vertical: Bool
    @Binding var fraction: CGFloat
    @ViewBuilder var first: First
    @ViewBuilder var second: Second
    /// 分隔条的宽度（中间一条细线，两边留出好抓的地方）。
    private let gap: CGFloat = 7

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let total = vertical ? size.height : size.width
            let firstLength = showsSecond ? max(120, min(total - 120 - gap, (total * fraction).rounded())) : total
            let secondLength = max(0, total - firstLength - gap)
            ZStack(alignment: .topLeading) {
                first
                    .frame(width: vertical ? size.width : firstLength, height: vertical ? firstLength : size.height)
                    .position(x: vertical ? size.width / 2 : firstLength / 2, y: vertical ? firstLength / 2 : size.height / 2)
                if showsSecond {
                    divider(total: total)
                        .frame(width: vertical ? size.width : gap, height: vertical ? gap : size.height)
                        .position(x: vertical ? size.width / 2 : firstLength + gap / 2, y: vertical ? firstLength + gap / 2 : size.height / 2)
                    second
                        .frame(width: vertical ? size.width : secondLength, height: vertical ? secondLength : size.height)
                        .position(x: vertical ? size.width / 2 : firstLength + gap + secondLength / 2,
                                  y: vertical ? firstLength + gap + secondLength / 2 : size.height / 2)
                }
            }
            .coordinateSpace(.named("paneSplit"))
        }
    }

    private func divider(total: CGFloat) -> some View {
        ZStack {
            Rectangle().fill(.background)
            Rectangle().fill(.separator)
                .frame(width: vertical ? nil : 1, height: vertical ? 1 : nil)
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named("paneSplit"))
                .onChanged { v in
                    guard total > 0 else { return }
                    let at = vertical ? v.location.y : v.location.x
                    fraction = min(max(at / total, 0.15), 0.85)
                }
        )
        // 双击分隔条：两边一样大
        .onTapGesture(count: 2) { fraction = 0.5 }
        #if os(macOS)
        .onHover { inside in
            if inside { (vertical ? NSCursor.resizeUpDown : NSCursor.resizeLeftRight).push() } else { NSCursor.pop() }
        }
        #endif
    }
}
