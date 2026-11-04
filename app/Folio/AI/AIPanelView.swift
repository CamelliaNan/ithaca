import FolioKit
import SwiftUI
import UniformTypeIdentifiers

/// AI 面板（右栏「仪表盘 | AI」里的 AI；手机上在同一个面板里）：上面整块是对话，底下一张输入卡片。
/// 「输入框收拢」：带上的几篇、直接改 / 建议、模型都收进输入卡片，
/// 顶上只剩右栏的「仪表盘 | AI」和「⋯」（AIMoreMenu，EditorArea 摆）。以前是四层：模式那一行、带上的（展开占半屏）、对话、输入框。
/// 为了点起来丝滑拆成几块各自的视图：打字只重画输入框和发送键，带上的那排、底下那排按钮不跟着重算。
struct AIPanelView: View {
    let editor: EditorState?
    let sheet: URL?
    @Environment(LibraryModel.self) private var library

    var body: some View {
        VStack(spacing: 0) {
            AIConversationView(sheet: sheet)
            AIComposer(editor: editor, sheet: sheet)
        }
        .onAppear { library.ai.attach(editor: editor, sheet: sheet) }
        .onChange(of: sheet) { library.ai.attach(editor: editor, sheet: sheet) }
        .onChange(of: editor === library.activeEditor) { library.ai.attach(editor: editor, sheet: sheet) }
    }
}

/// 输入卡片、结果小卡的底色：浅色是白的，深色比面板亮一档（卡片浮在面板上）
private var cardBackground: Color {
    #if os(macOS)
    Color(nsColor: .controlBackgroundColor)
    #else
    Color(uiColor: .tertiarySystemBackground)
    #endif
}

/// 卡片里按钮（常用、直接改、模型）的字号：手机上 13 点，Mac 照系统小一号
private var controlFont: Font {
    #if os(iOS)
    .footnote
    #else
    .callout
    #endif
}

// MARK: - ⋯（摆在右栏「仪表盘 | AI」那一行的右边）

/// 自动更新开关、你的话、清空对话、这篇累计用量。以前在面板顶上那一行，改版后挪到右栏的分段开关旁边
struct AIMoreMenu: View {
    let sheet: URL?
    @Environment(LibraryModel.self) private var library
    @State private var editingNotes = false
    @AppStorage("aiAutoUpdateRoles") private var autoUpdateRoles = true

    var body: some View {
        let ai = library.ai
        Menu {
            Toggle("续写后自动更新剧情线 / 角色设定与状态", isOn: $autoUpdateRoles)
            Button("你的话（长期交代）…") { editingNotes = true }.disabled(sheet == nil)
            Divider()
            Button("清空这篇的对话", role: .destructive) { ai.clearConversation() }.disabled(ai.messages.isEmpty)
            if ai.totalUsage.input + ai.totalUsage.output > 0 {
                Divider()
                Text("这篇累计：" + ai.totalUsage.summary)
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("更多")
        .help("更多")
        .sheet(isPresented: $editingNotes) {
            if let sheet { AINotesEditor(sheet: sheet).environment(library) }
        }
    }
}

// MARK: - 输入卡片：带上的、输入框、常用 / 模式 / 模型 / 发送

private struct AIComposer: View {
    let editor: EditorState?
    let sheet: URL?
    @Environment(LibraryModel.self) private var library
    @Environment(AIProviderStore.self) private var providers
    @FocusState private var inputFocused: Bool
    /// 拖着文稿进了卡片：带上的那排换成几个格子（AIDropZones），放在哪格就当哪种
    @State private var dragging = false
    @State private var hoveredZone: String?
    @State private var zoneFrames: [String: CGRect] = [:]

    private var managed: Bool { sheet.map(library.isManaged) ?? false }

    var body: some View {
        @Bindable var ai = library.ai
        VStack(alignment: .leading, spacing: 6) {
            if dragging {
                AIDropZones(managed: managed, hovered: hoveredZone, frames: $zoneFrames)
            } else {
                AIContextChips(sheet: sheet)
            }
            selectionHint
            TextField(sheet == nil ? "先打开一篇文稿" : "和它说…", text: $ai.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.body)
                .lineLimit(1...6)
                .padding(.horizontal, 6).padding(.vertical, 4)
                .focused($inputFocused)
                .disabled(sheet == nil)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .onSubmit { ai.send(providers: providers, library: library) }
            AIComposerControls(sheet: sheet)
        }
        .padding(10)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(dragging ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.07), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.08), radius: 14, y: 4)
        .coordinateSpace(name: "composer")
        .onDrop(of: [.fileURL, .url], delegate: ComposerDrop(frames: zoneFrames, dragging: $dragging, hovered: $hoveredZone) { zone, urls in
            drop(urls, on: zone)
        })
        .padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 10)
        .onChange(of: library.ai.focusRequest) { inputFocused = true }
    }

    /// 选了一段：卡片里先说一句「只改这一段」
    @ViewBuilder
    private var selectionHint: some View {
        if let editor, editor.selection.length > 0, let text = editor.currentText?(), NSMaxRange(editor.selection) <= (text as NSString).length {
            let selected = (text as NSString).substring(with: editor.selection)
            Label("选区：\(selected.prefix(24))…（\(selected.count) 字，只改这一段）", systemImage: "text.cursor")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                .padding(.horizontal, 6)
        }
    }

    /// 放下了：放在设定那几格就标成那一种（这篇自己不标），别的当参考
    private func drop(_ urls: [URL], on zone: String) {
        let sheets = urls.filter { $0.pathExtension.lowercased() == "md" }
        DebugLog.write("ai panel drop \(zone): \(sheets.map(\.lastPathComponent))")
        if managed, let role = AIRole(rawValue: zone) {
            let others = sheets.filter { $0.standardizedFileURL != sheet?.standardizedFileURL }
            if !others.isEmpty { library.setAIRole(role, for: others) }
        } else {
            for url in sheets { library.ai.addContext(url) }
        }
    }
}

/// 拖文稿进输入卡片：按指针在哪一格算落点（一个放下目标、自己算格子，不用每格各挂一个——那样指针在格子间挪时卡片会以为拖出去了，格子一闪一闪）
private struct ComposerDrop: DropDelegate {
    let frames: [String: CGRect]
    @Binding var dragging: Bool
    @Binding var hovered: String?
    let perform: (String, [URL]) -> Void

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL, .url]) }

    func dropEntered(info: DropInfo) {
        dragging = true
        hovered = zone(at: info.location)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let z = zone(at: info.location)
        if z != hovered { hovered = z }
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        dragging = false
        hovered = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        let target = zone(at: info.location) ?? "reference"
        dragging = false
        hovered = nil
        let providers = info.itemProviders(for: [.fileURL, .url])
        guard !providers.isEmpty else { return false }
        let perform = perform
        Task { @MainActor in
            var urls: [URL] = []
            for p in providers {
                if let url = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? URL { urls.append(url) }
                else if let data = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) { urls.append(url) }
                else if let url = try? await p.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL, url.isFileURL { urls.append(url) }
            }
            perform(target, urls)
        }
        return true
    }

    private func zone(at point: CGPoint) -> String? {
        frames.first { $0.value.contains(point) }?.key
    }
}

/// 拖文稿进卡片时，带上的那排换成这几格：背景 / 剧情线 / 角色 / 参考（文稿库外的篇只能当参考）
private struct AIDropZones: View {
    let managed: Bool
    let hovered: String?
    @Binding var frames: [String: CGRect]

    private var zones: [(id: String, title: String, symbol: String)] {
        (managed ? AIRole.allCases.map { (id: $0.rawValue, title: $0.short, symbol: $0.symbol) } : [])
            + [(id: "reference", title: managed ? "参考" : "放下当参考", symbol: "paperclip")]
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(zones, id: \.id) { z in
                let on = hovered == z.id
                Label(z.title, systemImage: z.symbol)
                    .font(.caption.weight(on ? .semibold : .regular))
                    .foregroundStyle(on ? Color.accentColor : Color.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(on ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.08),
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("composer")) } action: { frames[z.id] = $0 }
            }
        }
    }
}

/// 带上的那排：这篇（蓝底）、设定篇（各带种类的图标）、前一章、参考，最后一个「+」（加参考 / 设定篇…）。放不下就横着划。
/// 设定篇点开是菜单（打开、改成别的、不当设定了）；前一章、参考点一下打开那篇
private struct AIContextChips: View {
    let sheet: URL?
    @Environment(LibraryModel.self) private var library
    @State private var pickingReference = false
    @State private var pickingSettings = false

    private var ai: AIPanelModel { library.ai }
    private var managed: Bool { sheet.map(library.isManaged) ?? false }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip(sheet.map(title(of:)) ?? "没有打开的文稿", symbol: "doc.text", accent: true)
                    .help("正文：问它时带上这篇")
                ForEach(ai.settingSheets) { s in settingChip(s) }
                if let prev = ai.previousSheet, AIPanelModel.previousTailLength > 0 {
                    Button { library.show(.sheet(prev)) } label: { chip(title(of: prev), symbol: "arrow.turn.left.up") }
                        .buttonStyle(.plain)
                        .help("前一章：带它结尾 \(AIPanelModel.previousTailLength) 字，只为接上语气（设置 → AI 里调）")
                }
                ForEach(ai.extraContext, id: \.self) { url in referenceChip(url) }
                addMenu
            }
            .padding(.horizontal, 2).padding(.vertical, 1)
        }
    }

    private func title(of url: URL) -> String {
        AIPanelModel.title(of: url, text: ContentCache.shared.text(of: url) ?? "")
    }

    private func chip(_ title: String, symbol: String, accent: Bool = false) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.caption2.weight(.medium))
            Text(title).lineLimit(1)
        }
        .font(.caption.weight(accent ? .semibold : .regular))
        .foregroundStyle(accent ? Color.accentColor : Color.primary.opacity(0.8))
        .padding(.horizontal, 9).padding(.vertical, 5)
        .frame(maxWidth: 160)
        .fixedSize()
        .background(accent ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.1),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func settingChip(_ s: AIPanelModel.SettingSheet) -> some View {
        Menu {
            Button("打开「\(s.label)」", systemImage: "doc.text") { library.show(.sheet(s.url)) }
            Menu("改成", systemImage: "arrow.left.arrow.right") {
                ForEach(AIRole.allCases.filter { $0 != s.role }) { r in
                    Button(r.title, systemImage: r.symbol) { library.setAIRole(r, for: [s.url]) }
                }
            }
            Divider()
            Button("不当设定了", systemImage: "xmark") { library.setAIRole(nil, for: [s.url]) }
        } label: {
            chip(s.label, symbol: s.role.symbol)
        }
        // borderlessButton 在 Mac 上会把标签的底色剥掉；button + plain 原样画标签
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("\(s.role.title)：\(s.label)（\(library.relativeFolder(of: s.url))）")
    }

    private func referenceChip(_ url: URL) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "paperclip").font(.caption2.weight(.medium))
            Text(title(of: url)).lineLimit(1)
                .onTapGesture { library.show(.sheet(url)) }
            Button { ai.removeContext(url) } label: {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("不带这篇了")
            .help("不带这篇了")
        }
        .font(.caption)
        .foregroundStyle(Color.primary.opacity(0.8))
        .padding(.horizontal, 9).padding(.vertical, 5)
        .frame(maxWidth: 160)
        .fixedSize()
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .help("参考：\(title(of: url))")
    }

    /// 「+」：加参考、设定篇（以前是顶上「带上的」那行右边的两个按钮）
    private var addMenu: some View {
        Menu {
            Button("加参考…", systemImage: "paperclip") { pickingReference = true }
                .disabled(library.root == nil && library.places.folders.isEmpty)
            Button("设定篇…", systemImage: "books.vertical") { pickingSettings = true }
                .disabled(!managed)
        } label: {
            // 拿一个空格的字高撑出和胶囊一样的高（手机、Mac 小号字高不一样）
            Text(" ").font(.caption).padding(.vertical, 5).frame(width: 28)
                .overlay(Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("加参考或设定篇")
        .help("加参考、标设定篇（也可以把列表里的文稿拖到这张卡片上）")
        .popover(isPresented: $pickingReference, arrowEdge: .top) {
            AIContextPicker(current: sheet).environment(library)
        }
        .background {
            Color.clear.popover(isPresented: $pickingSettings, arrowEdge: .top) {
                AIRolePicker(current: sheet).environment(library)
            }
        }
    }
}

/// 输入卡片底下那排：常用、直接改 / 建议、模型，右边发送。不读草稿：打字时这排不重画，只有发送键自己读
private struct AIComposerControls: View {
    let sheet: URL?
    @Environment(LibraryModel.self) private var library
    @Environment(AIProviderStore.self) private var providers
    @State private var showingSettings = false

    /// 常用的几句（有选区时针对选区的那几句在 Mac 的选区浮条上）
    private var quickPrompts: [(String, String)] {
        var list: [(String, String)] = [
            ("接着写一段", "接着往下写一段，三四百字，接上现在的语气和节奏。"),
            ("挑错别字和标点", "找出错别字、用错的标点和明显的病句，直接改；别的不动。"),
            ("提意见，不改", "读一遍这篇，说说哪里好、哪里弱、哪里不顺，只说不改。"),
        ]
        if library.ai.roles[.storyline] != nil || library.ai.roles[.characters] != nil {
            list.append(("更新剧情线和角色", "按这篇现在的内容，把剧情线和角色设定与状态更新到最新；没变的不动。"))
        }
        return list
    }

    var body: some View {
        @Bindable var ai = library.ai
        HStack(spacing: 6) {
            Menu {
                ForEach(quickPrompts, id: \.0) { title, instruction in
                    Button(title) { ai.send(providers: providers, library: library, instruction: instruction) }
                }
            } label: {
                controlChip(Label("常用", systemImage: "sparkle"))
            }
            .disabled(sheet == nil || ai.isStreaming)
            .help("常用的几句")
            Menu {
                Picker("模式", selection: $ai.mode) {
                    ForEach(AIPanelModel.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                controlChip(HStack(spacing: 3) { Text(ai.mode.title); chevron })
            }
            .help("直接改：改动直接落进文稿，能撤销；建议：先列出来，你一条条接受")
            if providers.providers.isEmpty {
                Button { showingSettings = true } label: { controlChip(Text("设置模型…")) }
            } else {
                modelMenu
            }
            Spacer(minLength: 0)
            AISendButton(sheet: sheet)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .sheet(isPresented: $showingSettings) { AISettingsView().environment(providers) }
    }

    private var chevron: some View {
        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
    }

    private func controlChip<V: View>(_ content: V) -> some View {
        content
            .font(controlFont)
            .foregroundStyle(Color.primary.opacity(0.8))
            .lineLimit(1)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.3), lineWidth: 1))
            .contentShape(Capsule())
            .fixedSize()
    }

    /// 模型：一家一节，点哪个就切到哪家的哪个
    private var modelMenu: some View {
        let current = providers.selected
        return Menu {
            ForEach(providers.providers) { p in
                Section(p.name) {
                    ForEach(p.models.isEmpty ? [p.model] : p.models, id: \.self) { m in
                        Button {
                            providers.select(provider: p.id, model: m)
                        } label: {
                            if current?.id == p.id, current?.model == m {
                                Label(AIProviderConfig.displayName(of: m), systemImage: "checkmark")
                            } else {
                                Text(AIProviderConfig.displayName(of: m))
                            }
                        }
                    }
                }
            }
            Divider()
            Button("模型和 key…") { showingSettings = true }
        } label: {
            controlChip(HStack(spacing: 3) {
                Text(current.map { c in
                    let m = AIProviderConfig.displayName(of: c.model)
                    return c.kind == .anthropic && c.name == "Claude" ? m : "\(c.name) · \(m)"
                } ?? "选模型")
                .frame(maxWidth: 150)
                chevron
            })
        }
        .help(current.map { "\($0.name) · \($0.model)" } ?? "")
    }
}

/// 发送 / 停下：卡片右下角的圆钮。只有它读草稿（空的时候变灰）
private struct AISendButton: View {
    let sheet: URL?
    @Environment(LibraryModel.self) private var library
    @Environment(AIProviderStore.self) private var providers

    var body: some View {
        let ai = library.ai
        if ai.isStreaming {
            Button { ai.cancel() } label: { circle("stop.fill", enabled: true) }
                .accessibilityLabel("停下")
                .help("停下")
        } else {
            let empty = ai.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sheet == nil
            Button { ai.send(providers: providers, library: library) } label: { circle("arrow.up", enabled: !empty) }
                .disabled(empty)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel("发送")
                .help("发送（⌘↩）")
        }
    }

    private func circle(_ symbol: String, enabled: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(enabled ? Color.accentColor : Color.secondary.opacity(0.35), in: Circle())
            .padding(3)
            .contentShape(Circle())
    }
}

// MARK: - 对话

private struct AIConversationView: View {
    let sheet: URL?
    @Environment(LibraryModel.self) private var library
    @Environment(AIProviderStore.self) private var providers
    /// 点开了的自动更新那几轮（按那条自动追问的 id）
    @State private var openAuto: Set<UUID> = []

    private var ai: AIPanelModel { library.ai }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if ai.messages.isEmpty && !ai.isStreaming {
                        Text(sheet == nil ? "打开一篇文稿再问。" : "问它、让它改。选中一段再问就只改那一段。")
                            .font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 8)
                    }
                    ForEach(Array(ai.messages.enumerated()), id: \.element.id) { i, m in
                        if m.role == .user, AIPanelModel.isFollowUp(m.text) {
                            autoHeader(m, at: i)
                        } else if m.role == .user, !m.text.isEmpty {
                            userBubble(m)
                                .padding(.top, i == 0 ? 0 : 16)   // 一轮一轮隔开，同一轮里挨着
                        } else if m.role == .assistant {
                            if let owner = autoOwner(i) {
                                if openAuto.contains(owner) { autoReply(m) }
                            } else {
                                assistantBubble(m)
                            }
                        }
                    }
                    if ai.isStreaming {
                        VStack(alignment: .leading, spacing: 4) {
                            if !ai.streamingText.isEmpty { Text(ai.streamingText).font(messageFont).selectableOnMac().lineSpacing(3) }
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text(ai.activity ?? (ai.streamingText.isEmpty ? "等它开口…" : "")).font(.caption).foregroundStyle(.secondary)
                                    .contentTransition(.opacity)
                            }
                        }
                        .id("streaming")
                    }
                    if !ai.suggestions.isEmpty { suggestionList }
                    if let error = ai.error {
                        HStack(alignment: .top) {
                            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                            Text(error).font(.callout)
                            Spacer()
                            if ai.messages.last?.role == .user, !ai.isStreaming {
                                Button("重试") { ai.retry(providers: providers, library: library) }.font(.callout)
                            }
                        }
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .onChange(of: ai.messages.count) { withAnimation { proxy.scrollTo("bottom") } }
            .onChange(of: ai.streamingText) { proxy.scrollTo("bottom") }
        }
    }

    /// 对话的字号：手机上比正文小一号（回话用正文字号显得又大又挤），Mac 照系统
    private var messageFont: Font {
        #if os(iOS)
        .callout
        #else
        .body
        #endif
    }

    /// 作者说的话：靠右的浅灰圆角块
    private func userBubble(_ m: AIMessage) -> some View {
        HStack {
            Spacer(minLength: 48)
            Text(m.text)
                .font(messageFont)
                .selectableOnMac()
                .lineSpacing(2)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Color.secondary.opacity(0.13), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    /// 回话：不套框的正文，底下一排结果小卡（改了哪篇几处）和「撤销」。每条的用量在右键 / 长按菜单和悬停里，累计的在「⋯」里
    private func assistantBubble(_ m: AIMessage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let source = m.source { Text(source).font(.caption).foregroundStyle(.tertiary) }
            if !m.text.isEmpty { Text(m.text).font(messageFont).selectableOnMac().lineSpacing(3) }
            outcomeBlock(m)
        }
        .padding(.top, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(ReplyMenu(text: m.text, usage: m.usage))
    }

    /// 自动更新那一轮：一行小字，点开看它说了什么、改了哪几处（平时收着，不和正经回话抢地方）
    private func autoHeader(_ m: AIMessage, at index: Int) -> some View {
        let replies = turnReplies(after: index)
        let lines = replies.compactMap(\.outcome).flatMap { $0.components(separatedBy: "；") }
        let names = ai.settingSheets.filter { s in lines.contains { $0.hasPrefix(s.label) } }.map(\.label)
        let failed = lines.contains(where: Self.isFailed)
        let open = openAuto.contains(m.id)
        return Button {
            withAnimation(.snappy(duration: 0.2)) {
                if open { openAuto.remove(m.id) } else { openAuto.insert(m.id) }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.triangle.2.circlepath")
                Text(names.isEmpty ? "自动更新剧情线 / 角色设定与状态" : "顺手更新了" + names.joined(separator: "、")).lineLimit(1)
                if failed { Text("· 有没改成的").foregroundStyle(.orange) }
                if !replies.isEmpty {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).rotationEffect(.degrees(open ? 90 : 0))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(replies.isEmpty)
    }

    /// 自动更新那一轮点开后的回话：缩在小标题底下、小一号的灰字
    private func autoReply(_ m: AIMessage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !m.text.isEmpty { Text(m.text).font(.caption).foregroundStyle(.secondary).selectableOnMac() }
            outcomeBlock(m)
        }
        .padding(.leading, 19)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(ReplyMenu(text: m.text, usage: m.usage))
    }

    /// 结果小卡：「正文接着写了 38 字」「剧情线改了 1 处」各一张（设定篇那张点了打开那篇），最后一次真改了东西的后面跟「撤销」
    @ViewBuilder
    private func outcomeBlock(_ m: AIMessage) -> some View {
        if let outcome = m.outcome {
            FlowLayout(spacing: 6) {
                ForEach(Array(outcome.components(separatedBy: "；").enumerated()), id: \.offset) { _, line in
                    outcomeChip(line)
                }
                if ai.undoneReplies.contains(m.id) {
                    Text("已撤销").font(controlFont).foregroundStyle(.secondary).padding(.vertical, 4)
                } else if m.id == lastEditMessageID, ai.mode == .direct {
                    Button("撤销") {
                        ai.undoLast()
                        ai.undoneReplies.insert(m.id)
                    }
                    .font(controlFont)
                    .buttonStyle(.borderless)
                    .padding(.vertical, 4)
                    .help("把这次的改动退回去")
                }
            }
        }
    }

    @ViewBuilder
    private func outcomeChip(_ line: String) -> some View {
        let setting = ai.settingSheets.first { line.hasPrefix($0.label) }
        let failed = Self.isFailed(line)
        let label = HStack(spacing: 5) {
            Image(systemName: setting?.role.symbol ?? "pencil.line")
            Text(line).lineLimit(2)
        }
        .font(.caption)
        .foregroundStyle(failed ? Color.orange : Color.primary.opacity(0.75))
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.secondary.opacity(0.22), lineWidth: 1))
        if let setting {
            Button { library.show(.sheet(setting.url)) } label: { label }.buttonStyle(.plain).help("打开「\(setting.label)」")
        } else {
            label
        }
    }

    /// 改不成的那种（没对上、写不了……）标橙色
    private static func isFailed(_ line: String) -> Bool {
        line.contains("没对上") || line.contains("改不了") || line.contains("写不了") || line.contains("没有标") || line.contains("没有叫")
    }

    /// 某条话后面、下一条作者说的话之前的回话（工具来回中间那几条也算）
    private func turnReplies(after index: Int) -> [AIMessage] {
        var out: [AIMessage] = []
        for m in ai.messages[(index + 1)...] {
            if m.role == .user, !m.text.isEmpty { break }
            if m.role == .assistant { out.append(m) }
        }
        return out
    }

    /// 这条回话属于哪一轮自动更新（往前找最近一条作者说的话，是自动追问就返回它的 id）
    private func autoOwner(_ index: Int) -> UUID? {
        for j in stride(from: index - 1, through: 0, by: -1) {
            let p = ai.messages[j]
            if p.role == .user, !p.text.isEmpty { return AIPanelModel.isFollowUp(p.text) ? p.id : nil }
        }
        return nil
    }

    /// 最后一条真改了东西的回话（只有它能「撤销」）
    private var lastEditMessageID: UUID? {
        ai.messages.last { $0.role == .assistant && $0.outcome != nil && !$0.toolCalls.isEmpty }?.id
    }

    private var suggestionList: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("建议（\(ai.suggestions.count)）").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("全部接受") { ai.acceptAll() }.font(.caption)
                Button("全部不要") { ai.rejectAll() }.font(.caption)
            }
            .buttonStyle(.borderless)
            ForEach(ai.suggestions) { s in
                VStack(alignment: .leading, spacing: 3) {
                    Text(s.proposal.original).strikethrough().foregroundStyle(.secondary).font(.callout).lineLimit(4)
                    Text(s.proposal.replacement.isEmpty ? "（删掉）" : s.proposal.replacement).font(.callout).lineLimit(6)
                    if let note = s.proposal.note, !note.isEmpty { Text(note).font(.caption).foregroundStyle(.tertiary) }
                    HStack {
                        Button("接受") { ai.accept(s) }
                        Button("不要") { ai.reject(s) }
                    }
                    .font(.caption).buttonStyle(.bordered).controlSize(.small)
                }
                .padding(10)
                .background(cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.secondary.opacity(0.22), lineWidth: 1))
            }
        }
    }
}

// MARK: - 设定篇

/// 「设定篇」：这篇所在组里的文稿（和已经带上的设定篇），每篇点一下当哪种；再点一下就不当了。
/// 标了的会变成素材（不导出、不算字数）。也可以在列表里右键「AI 设定」，或者把文稿拖到面板的那几行上。
struct AIRolePicker: View {
    let current: URL?
    @Environment(LibraryModel.self) private var library

    var body: some View {
        let ai = library.ai
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("设定篇").font(.headline)
                Text("问 AI 时都带上，它写完正文会顺手更新剧情线和角色。标了的变成素材：导出整个组、字数统计都不算它。也可以在列表里右键「AI 设定」。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            Divider()
            let candidates = ai.roleCandidates
            if candidates.isEmpty {
                Text("这个组里没有别的文稿").font(.callout).foregroundStyle(.secondary).padding(12)
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(candidates, id: \.self) { url in
                        roleRow(url, role: ai.role(of: url))
                        Divider().padding(.leading, 12)
                    }
                }
            }
        }
        .frame(minWidth: 320, idealWidth: 400, maxWidth: 420, minHeight: 160, maxHeight: 480)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
    }

    private func roleRow(_ url: URL, role: AIRole?) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(AIPanelModel.title(of: url, text: ContentCache.shared.text(of: url) ?? "")).lineLimit(1)
                if url.deletingLastPathComponent().standardizedFileURL != current?.deletingLastPathComponent().standardizedFileURL {
                    Text(library.relativeFolder(of: url)).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            ForEach(AIRole.allCases) { r in
                let on = role == r
                Button {
                    library.setAIRole(on ? nil : r, for: [url])
                } label: {
                    Label(r.short, systemImage: r.symbol)
                        .font(.caption)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .foregroundStyle(on ? Color.white : Color.primary)
                        .background(on ? Color.accentColor : Color.secondary.opacity(0.12), in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .help(on ? "不当\(r.title)了" : "当\(r.title)")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

// MARK: - 参考

/// 「参考」：用快速打开那套搜索挑参考篇，点一下加进去、再点一下拿掉。
struct AIContextPicker: View {
    let current: URL?
    @Environment(LibraryModel.self) private var library
    @State private var search = SearchModel()
    @FocusState private var fieldFocused: Bool

    var body: some View {
        let ai = library.ai
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜标题和正文，点一篇加进参考", text: $search.query)
                    .textFieldStyle(.plain)
                    .focused($fieldFocused)
                if search.isSearching { ProgressView().controlSize(.small) }
            }
            .padding(10)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(search.hits) { hit in
                        let isCurrent = hit.url.standardizedFileURL == current?.standardizedFileURL
                        let setting = ai.settingSheets.first { $0.url.standardizedFileURL == hit.url.standardizedFileURL }
                        let added = ai.extraContext.contains(hit.url)
                        Button {
                            if added { ai.removeContext(hit.url) } else { ai.addContext(hit.url) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(hit.title).font(.headline).lineLimit(1)
                                    Text(library.relativeFolder(of: hit.url)).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                                }
                                Spacer()
                                if isCurrent {
                                    Text("正文").font(.caption).foregroundStyle(.secondary)
                                } else if let setting {
                                    Text(setting.role.title).font(.caption).foregroundStyle(.secondary)
                                } else if added {
                                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                }
                            }
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isCurrent || setting != nil)
                        Divider().padding(.leading, 12)
                    }
                }
            }
            .overlay {
                if search.query.isEmpty {
                    ContentUnavailableView("打几个字找", systemImage: "doc.text.magnifyingglass")
                } else if search.hits.isEmpty && !search.isSearching {
                    ContentUnavailableView.search(text: search.query)
                }
            }
        }
        .frame(minWidth: 320, idealWidth: 360, maxWidth: 420, minHeight: 320, idealHeight: 400)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
        .onAppear {
            let (root, externals, files) = (library.root, library.places.folders, library.places.files)
            search.scope = { LibraryModel.searchScope(root: root, externals: externals, files: files) }
            fieldFocused = true
        }
    }
}

/// 「你的话」：长期告诉 AI 的，按项目 / 组存。
struct AINotesEditor: View {
    let sheet: URL
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var folder: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("你的话").font(.headline)
            Text(folder.map { "存在「\($0.lastPathComponent)」上，这个组（项目）里每篇问它时都带上。比如「这本书第一人称，主角叫林雾」。" } ?? "这篇不在文稿库里，存不了。")
                .font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $text).font(.body).frame(minHeight: 120)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("存") {
                    if let folder, let store = library.store(for: folder) { try? store.setAINotes(text, of: folder) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(folder == nil)
            }
        }
        .padding(16)
        .frame(minWidth: 380, minHeight: 240)
        .onAppear {
            guard let store = library.store(for: sheet) else { return }
            folder = store.projectFolder(containing: sheet) ?? sheet.deletingLastPathComponent()
            text = folder.map { store.aiNotes(of: $0) } ?? ""
        }
    }
}

/// 回话的右键 / 长按菜单：拷贝、这条用了多少（用量不在对话里单列一行；Mac 悬停也看得到）。
/// 手机上整段长按就是这个菜单，所以回话那里不开系统的选字（两个长按会打架，系统的选字在手机上也只能整段拷）
private struct ReplyMenu: ViewModifier {
    let text: String
    let usage: AIUsage?

    func body(content: Content) -> some View {
        content
            .help(usage.map { "这条：" + $0.summary } ?? "")
            .contextMenu {
                if !text.isEmpty {
                    Button("拷贝", systemImage: "doc.on.doc") {
                        #if os(macOS)
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        #else
                        UIPasteboard.general.string = text
                        #endif
                    }
                }
                if let usage { Text("这条：" + usage.summary) }
            }
    }
}

private extension Text {
    /// Mac 上能拖着选一段；手机上不开（长按给 ReplyMenu）
    @ViewBuilder
    func selectableOnMac() -> some View {
        #if os(macOS)
        textSelection(.enabled)
        #else
        self
        #endif
    }
}
