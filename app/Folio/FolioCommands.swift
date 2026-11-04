#if os(macOS)
import AppKit
import FolioKit
import SwiftUI

/// Mac 的菜单。对当前窗口做（每个窗口有自己的列表和编辑器）；格式菜单经响应链送给光标所在的编辑器。
struct FolioCommands: Commands {
    let core: LibraryCore
    let settings: SettingsStore
    let backups: BackupModel
    let exportStyles: ExportStyles
    @FocusedValue(\.library) private var library
    @Environment(\.openWindow) private var openWindow
    /// 第二编辑器放在下面（不然在右边）。
    @AppStorage("secondEditorBelow") private var secondEditorBelow = false
    /// 不活动的那个编辑器变淡。
    @AppStorage("dimInactiveEditor") private var dimInactiveEditor = true

    private var hasRoot: Bool { core.root != nil }
    private var selection: Set<URL> { library?.selection ?? [] }
    private var showsSecond: Bool { library?.showsSecondEditor ?? false }
    private var sourceShown: Bool {
        guard let library, let page = library.activePage else { return false }
        return library.showsSource(page, in: library.activeSlot)
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新建文稿") { library?.newSheet() }
                .keyboardShortcut("n")
                .disabled(library == nil || !hasRoot)
            Button("新建素材文稿") { library?.newSheet(material: true) }
                .keyboardShortcut("n", modifiers: [.command, .option, .control])
                .disabled(library == nil || !hasRoot)
            Menu("从模板新建") {
                ForEach(library?.templates ?? [], id: \.self) { t in
                    Button(t.deletingPathExtension().lastPathComponent) { library?.newSheet(fromTemplate: t) }
                }
            }
            .disabled(library?.templates.isEmpty ?? true)
            Button("新建分组") { library?.newFolder() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(library == nil || !hasRoot)
            Button("新建项目…") { library?.newProject() }
                .disabled(library == nil || !hasRoot)
            Divider()
            Button("新建窗口") { newWindow(asTab: false) }
                .keyboardShortcut("n", modifiers: [.command, .option])
            Button("新建标签页") { newWindow(asTab: true) }
                .keyboardShortcut("t")
            Divider()
            Button("快速打开…") { library?.isQuickOpenPresented = true }
                .keyboardShortcut("o")
                .disabled(library == nil || !hasRoot)
            Button("在这个组里快速打开…") {
                library?.quickOpenInGroup = true
                library?.isQuickOpenPresented = true
            }
            .keyboardShortcut("o", modifiers: [.command, .option])
            .disabled(library?.currentFolder == nil)
            Button("打开文件…") { library?.importing = .file }
                .disabled(library == nil)
            Button("导入…") { library?.importing = .sheets }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(library == nil || !hasRoot)
            Button("添加外部文件夹…") { library?.importing = .externalFolder }
                .disabled(library == nil)
            Button("换一个文稿库位置…") { library?.importing = .root }
            Divider()
            Button("锁上私密组") { library?.core.privateLock.lock() }
                .keyboardShortcut("l", modifiers: [.control, .command])
                .disabled(!(library?.core.privateLock.isUnlocked ?? false))
                .disabled(library == nil)
            Divider()
            Button("导出预览…") { exportPreview() }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(library?.exportTarget == nil)
            Button("快速导出（\(exportStyles.lastFormat.title)）…") { quickExport() }
                .keyboardShortcut("6")
                .disabled(library?.exportTarget == nil)
            Divider()
            Button("立即备份") { Task { await backups.backupNow() } }
                .disabled(!hasRoot || backups.isWorking)
            Button("浏览备份…") { library?.isBackupsPresented = true }
                .disabled(library == nil)
        }
        CommandGroup(after: .toolbar) {
            // 视图切换（Ulysses ⌘1 / ⌘2 / ⌘3）和隐藏界面（⌘.）
            Button("文稿库、列表和编辑器") { library?.columnVisibility = .all }
                .keyboardShortcut("1")
                .disabled(library == nil)
            Button("列表和编辑器") { library?.columnVisibility = .doubleColumn }
                .keyboardShortcut("2")
                .disabled(library == nil)
            Button("只看编辑器") { library?.columnVisibility = .detailOnly }
                .keyboardShortcut("3")
                .disabled(library == nil)
            Button(library?.columnVisibility == .detailOnly ? "显示界面" : "隐藏界面") { library?.toggleInterface() }
                .keyboardShortcut(".")
            Divider()
            Button("AI 面板") { library?.showAIPanel() }
                .keyboardShortcut("a", modifiers: [.command, .option])
                .disabled(library == nil)
            // 开着网页时：左边改源码、右边看网页
            Button(sourceShown ? "只看网页" : "改网页源码") { library?.toggleSource() }
                .keyboardShortcut("u", modifiers: [.command, .option])
                .disabled(library?.activePage == nil)
            Divider()
            // 只看网页时缩放网页，别的时候是编辑器的字号
            Button("放大") { if library?.zoomsPage == true { library?.zoomPage(1) } else { settings.zoomIn() } }.keyboardShortcut("+")
            Button("缩小") { if library?.zoomsPage == true { library?.zoomPage(-1) } else { settings.zoomOut() } }.keyboardShortcut("-")
            Button("实际大小") { if library?.zoomsPage == true { library?.zoomPage(0) } else { settings.resetZoom() } }.keyboardShortcut("0")
            Divider()
            Button(showsSecond ? "关闭第二编辑器" : "第二编辑器") { library?.toggleSecondEditor() }
                .keyboardShortcut("3", modifiers: [.command, .option])
                .disabled(library == nil)
            Button("切到另一个编辑器") { library?.focusOtherEditor() }
                .disabled(!showsSecond)
            Button("交换两个编辑器") { library?.swapEditors() }
                .disabled(!showsSecond)
            Toggle("第二编辑器放在下面", isOn: $secondEditorBelow)
            Toggle("不活动的编辑器变淡", isOn: $dimInactiveEditor)
            Divider()
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            markup("拷贝为…", #selector(FolioTextView.folioCopyMenu(_:)), "c", [.command, .shift])
            Menu("拷贝为") {
                markup("Markdown", #selector(FolioTextView.folioCopyAsMarkdown(_:)))
                markup("网页（HTML）", #selector(FolioTextView.folioCopyAsHTML(_:)))
                markup("纯文本", #selector(FolioTextView.folioCopyAsPlainText(_:)))
                markup("富文本（贴进 Word / Pages）", #selector(FolioTextView.folioCopyAsRichText(_:)))
            }
            markup("按上次的方式拷贝", #selector(FolioTextView.folioCopyAgain(_:)), "c", [.command, .option])
            markup("粘贴为…", #selector(FolioTextView.folioPasteMenu(_:)), "v", [.command, .shift])
            Menu("粘贴为") {
                markup(PasteFormat.richText.title, #selector(FolioTextView.folioPasteFromRichText(_:)))
                markup(PasteFormat.markdownOrHTML.title, #selector(FolioTextView.folioPasteFromMarkdown(_:)))
                markup(PasteFormat.plainText.title, #selector(FolioTextView.folioPastePlainText(_:)))
                markup(PasteFormat.codeBlock.title, #selector(FolioTextView.folioPasteCodeBlock(_:)))
                markup(PasteFormat.raw.title, #selector(FolioTextView.folioPasteRaw(_:)))
            }
            markup("按上次的方式粘贴", #selector(FolioTextView.folioPasteAgain(_:)), "v", [.command, .option])
        }
        TextEditingCommands()
        CommandMenu("格式") {
            markup("加粗", #selector(FolioTextView.folioStrong(_:)), "b")
            markup("斜体", #selector(FolioTextView.folioEmphasis(_:)), "i")
            markup("链接", #selector(FolioTextView.folioLink(_:)), "k")
            markup("行内代码", #selector(FolioTextView.folioCode(_:)))
            markup("删除线", #selector(FolioTextView.folioStrikethrough(_:)))
            markup("高亮", #selector(FolioTextView.folioHighlight(_:)))
            Divider()
            // ⌥⌘3 让给第二编辑器（和 Ulysses 一样），标题三个一起用 ⌃⌘
            markup("一级标题", #selector(FolioTextView.folioHeading1(_:)), "1", [.command, .control])
            markup("二级标题", #selector(FolioTextView.folioHeading2(_:)), "2", [.command, .control])
            markup("三级标题", #selector(FolioTextView.folioHeading3(_:)), "3", [.command, .control])
            markup("引用", #selector(FolioTextView.folioBlockquote(_:)))
            markup("无序列表", #selector(FolioTextView.folioUnorderedList(_:)))
            markup("有序列表", #selector(FolioTextView.folioOrderedList(_:)))
            markup("代码块", #selector(FolioTextView.folioCodeBlock(_:)))
            Divider()
            markup("清除标记", #selector(FolioTextView.folioRemoveMarkup(_:)), "l")
            markup("换成弯引号", #selector(FolioTextView.folioCurlyQuotes(_:)))
            Divider()
            markup("插入图片…", #selector(FolioTextView.folioInsertImage(_:)))
            markup("插入表格", #selector(FolioTextView.folioInsertTable(_:)))
            markup("插入脚注", #selector(FolioTextView.folioInsertFootnote(_:)))
            markup("插入公式", #selector(FolioTextView.folioInsertMath(_:)))
            Menu("表格") {
                markup("在上面插入一行", #selector(FolioTextView.folioTableRowAbove(_:)), KeyEquivalent.upArrow.character, [.control, .option])
                markup("在下面插入一行", #selector(FolioTextView.folioTableRowBelow(_:)), KeyEquivalent.downArrow.character, [.control, .option])
                markup("在左边插入一列", #selector(FolioTextView.folioTableColumnLeft(_:)), KeyEquivalent.leftArrow.character, [.control, .option])
                markup("在右边插入一列", #selector(FolioTextView.folioTableColumnRight(_:)), KeyEquivalent.rightArrow.character, [.control, .option])
                Divider()
                markup("删除这一行", #selector(FolioTextView.folioTableDeleteRow(_:)))
                markup("删除这一列", #selector(FolioTextView.folioTableDeleteColumn(_:)))
                Divider()
                markup("上移这一行", #selector(FolioTextView.folioTableMoveRowUp(_:)), KeyEquivalent.upArrow.character, [.control, .command])
                markup("下移这一行", #selector(FolioTextView.folioTableMoveRowDown(_:)), KeyEquivalent.downArrow.character, [.control, .command])
                markup("左移这一列", #selector(FolioTextView.folioTableMoveColumnLeft(_:)), KeyEquivalent.leftArrow.character, [.control, .command])
                markup("右移这一列", #selector(FolioTextView.folioTableMoveColumnRight(_:)), KeyEquivalent.rightArrow.character, [.control, .command])
                Divider()
                markup("这一列靠左", #selector(FolioTextView.folioTableAlignLeft(_:)))
                markup("这一列居中", #selector(FolioTextView.folioTableAlignCenter(_:)))
                markup("这一列靠右", #selector(FolioTextView.folioTableAlignRight(_:)))
                Divider()
                markup("按这一列排序（升序）", #selector(FolioTextView.folioTableSortAscending(_:)))
                markup("按这一列排序（降序）", #selector(FolioTextView.folioTableSortDescending(_:)))
            }
        }
        CommandMenu("文稿") {
            Button("复制") { library?.duplicate(selection) }
                .keyboardShortcut("d")
                .disabled(selection.isEmpty)
            Button("收藏") { library?.toggleFavorite(selection) }
                .keyboardShortcut("u", modifiers: [.command, .control])
                .disabled(selection.isEmpty)
            Button("素材") { library?.toggleMaterial(selection) }
                .keyboardShortcut("m", modifiers: [.command, .control])
                .disabled(selection.isEmpty)
            // 和列表右键一样：选中的几篇当 AI 的背景设定 / 剧情线 / 角色设定与状态
            Menu("AI 设定") {
                let current = library?.aiRole(of: selection)
                let ordered = library?.selectedInOrder(selection) ?? []
                ForEach(AIRole.allCases) { role in
                    Toggle("当\(role.title)", isOn: Binding(get: { current == role },
                                                           set: { on in library?.setAIRole(on ? role : nil, for: ordered) }))
                }
                Divider()
                Button("不当设定了") { library?.setAIRole(nil, for: ordered) }
                    .disabled(!(library?.hasAIRole(selection) ?? false))
            }
            .disabled(selection.isEmpty || !selection.allSatisfy { core.isManaged($0) && $0.pathExtension.lowercased() == "md" })
            Button("黏合") { library?.glue(selection) }
                .disabled(!(library?.canGlue(selection) ?? false))
            Button("取消黏合") { library?.unglue(selection) }
                .disabled(!selection.contains { library?.isGlued($0) ?? false })
            Button("合并成一篇…") { library?.mergeCandidate = selection }
                .disabled(selection.count < 2 || !selection.allSatisfy { library?.isManaged($0) ?? false })
            Button("在光标处拆开") { library?.requestSplit() }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled((library?.editorURLs ?? []).isEmpty || !(library?.editorURLs ?? []).allSatisfy(core.isManaged))
            Divider()
            Button("在第二编辑器中打开") { library?.openInSecondEditor(selection) }
                .disabled(selection.isEmpty)
            Button("在新窗口中打开") { newWindow(asTab: false, selecting: selection) }
                .disabled(selection.isEmpty)
            Button("在新标签页中打开") { newWindow(asTab: true, selecting: selection) }
                .disabled(selection.isEmpty)
            Divider()
            Button("关键词…") { library?.assigningKeywords = KeywordTarget(urls: library?.selectedInOrder(selection) ?? []) }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(selection.isEmpty || !selection.allSatisfy(core.isManaged))
            Divider()
            Button("关键词管理…") { library?.isKeywordManagerPresented = true }
                .disabled(library == nil || !hasRoot)
            Button("新建过滤器…") {
                if let library, let folder = library.currentFolder ?? library.root { library.editingFilter = FilterDraft(folder: folder, filter: nil) }
            }
            .keyboardShortcut("n", modifiers: [.command, .control])
            .disabled(library == nil || !hasRoot)
            Divider()
            Button("上一篇") { library?.selectAdjacent(-1) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            Button("下一篇") { library?.selectAdjacent(1) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            Button("后退") { library?.goBack() }
                .keyboardShortcut("[")
                .disabled(!(library?.canGoBack ?? false))
            Button("前进") { library?.goForward() }
                .keyboardShortcut("]")
                .disabled(!(library?.canGoForward ?? false))
            Divider()
            Button("移到废纸篓") { library?.trash(selection) }
                .disabled(selection.isEmpty)
        }
    }

    /// 导出预览：活动的编辑器里那几篇（没开着就是列表里选的）。
    private func exportPreview() {
        guard let library, let target = library.exportTarget else { return }
        ExportPreviewLauncher.open(target, library: library, openWindow: openWindow)
    }

    /// 快速导出：按上次的格式和样式直接存。
    private func quickExport() {
        guard let library, let target = library.exportTarget else { return }
        library.export(target.urls, as: exportStyles.lastFormat, title: target.title, style: core.exportStyle(for: target.urls, styles: exportStyles), author: exportStyles.author)
    }

    /// 新窗口 / 新标签页：照着当前窗口摆（同一个组），给了几篇就打开它们。
    private func newWindow(asTab: Bool, selecting urls: Set<URL> = []) {
        library?.prepareNewWindow(selecting: urls, asTab: asTab)
        openWindow(id: LibraryWindow.id)
    }

    /// 格式菜单的一项：经响应链送给当前的编辑器（没在编辑时什么也不做）。
    @ViewBuilder
    private func markup(_ title: String, _ action: Selector, _ key: Character? = nil, _ modifiers: EventModifiers = .command) -> some View {
        let button = Button(title) { NSApp.sendAction(action, to: nil, from: nil) }
        if let key {
            button.keyboardShortcut(KeyEquivalent(key), modifiers: modifiers)
        } else {
            button
        }
    }
}
#endif
