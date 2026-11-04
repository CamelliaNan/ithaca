import FolioKit
import SwiftUI

/// 右侧栏（Ulysses 的 Dashboard）：进度、目标、关键字、附注、大纲、链接。
struct DashboardView: View {
    let url: URL?
    let editor: EditorState
    @Environment(LibraryModel.self) private var library
    @State private var newKeyword = ""
    @State private var newNote = ""
    @State private var editingGoal = false
    /// 改了创建日期后重读
    private var datesVersion: Int { library.datesVersion }
    /// 链到这篇的地方（Ulysses 的 Incoming Links）。
    @State private var backlinks: [Backlink] = []

    private var meta: SheetMeta { url.map(library.meta(for:)) ?? SheetMeta([:]) }
    private var editable: Bool { url.map(library.isManaged) ?? false }

    var body: some View {
        Form {
            if editable, let url { marks(url) }
            if editor.isComposite { total }
            progress
            if let url { dates(url) }
            if editable {
                goal
                keywords
                notes
            }
            outline
            if !editor.outline.links.isEmpty { links }
            if !backlinks.isEmpty { incoming }
        }
        .formStyle(.grouped)
        .task(id: BacklinkKey(url: url, version: library.linksVersion)) { await loadBacklinks() }
        .sheet(isPresented: $editingGoal) {
            GoalEditor(goal: meta.goal) { goal in
                if let url { library.updateMeta(url) { $0["goal"] = goal?.dictionary } }
            }
        }
    }

    // MARK: 收藏 / 素材

    /// 收藏、素材在这里也能切（Ulysses §4.2，手机上尤其方便：不用退回列表左滑）
    private func marks(_ url: URL) -> some View {
        Section {
            Toggle(isOn: Binding(get: { meta.favorite }, set: { _ in library.toggleFavorite([url]) })) {
                Label("收藏", systemImage: "heart")
            }
            Toggle(isOn: Binding(get: { meta.material }, set: { _ in library.toggleMaterial([url]) })) {
                Label("素材（不导出、不算进统计）", systemImage: "paperclip")
            }
        }
        .disabled(library.isReadOnly(url))
    }

    // MARK: 合计

    /// 几篇连着显示（黏着的一串、多选）时：几篇合在一起的数（Ulysses §4.1「多选文稿时汇总多篇」）
    private var total: some View {
        let s = editor.stats
        return Section("合计（\(editor.urls.count) 篇）") {
            row("字符", s.characters, nil)
            row("字", s.words, nil)
            row("段落", s.paragraphs, nil)
            row("页", s.pages, nil)
            LabeledContent("阅读时间", value: CounterMetric.duration(s.readingTime(.medium)))
        }
    }

    // MARK: 进度

    private var progress: some View {
        // 几篇连着显示时，这里是光标所在那篇（右上角计数器是合计）
        let s = editor.sheetStats
        let sel = editor.selectionStats
        return Section(editor.isComposite ? "进度（光标所在这篇）" : "进度") {
            row("字符", s.characters, sel?.characters)
            row("不含空格", s.charactersWithoutSpaces, sel?.charactersWithoutSpaces)
            row("字", s.words, sel?.words)
            row("句", s.sentences, sel?.sentences)
            row("段落", s.paragraphs, sel?.paragraphs)
            row("行", s.lines, sel?.lines)
            row("页", s.pages, sel?.pages)
            DisclosureGroup("阅读时间 · \(CounterMetric.duration(s.readingTime(.medium)))") {
                LabeledContent("慢", value: CounterMetric.duration(s.readingTime(.slow)))
                LabeledContent("中", value: CounterMetric.duration(s.readingTime(.medium)))
                LabeledContent("快", value: CounterMetric.duration(s.readingTime(.fast)))
                LabeledContent("朗读", value: CounterMetric.duration(s.readingTime(.aloud)))
            }
        }
    }

    private func row(_ name: String, _ value: Int, _ selected: Int?) -> some View {
        LabeledContent(name) {
            HStack(spacing: 6) {
                if let selected { Text(selected.formatted()).foregroundStyle(.blue) }
                Text(value.formatted()).monospacedDigit()
            }
        }
    }

    // MARK: 日期

    private func dates(_ url: URL) -> some View {
        let v = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return Section("日期") {
            // 创建日期能改（Ulysses §2.1「调整创建日期」）：导进来的旧稿、从别处抄过来的，按真正写的那天排
            if let c = v?.creationDate {
                if library.isManaged(url) && !library.isReadOnly(url) {
                    DatePicker("创建", selection: Binding(get: { c }, set: { library.setCreationDate($0, for: url) }),
                               in: ...Date(), displayedComponents: [.date, .hourAndMinute])
                } else {
                    LabeledContent("创建", value: c.formatted(date: .abbreviated, time: .shortened))
                }
            }
            if let m = v?.contentModificationDate { LabeledContent("修改", value: m.formatted(date: .abbreviated, time: .shortened)) }
        }
        .id(datesVersion)
    }

    // MARK: 目标

    private var goal: some View {
        Section("目标") {
            if let g = meta.goal {
                let state = editor.sheetStats.goalState(g)
                let color: Color = state == .reached ? .green : state == .exceeded ? .red : .blue
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: min(editor.sheetStats.progress(toward: g), 1))
                        .tint(color)
                    Text("\(editor.sheetStats.value(of: g.metric).formatted()) / \(g.target.formatted()) \(GoalEditor.metricName(g.metric))（\(GoalEditor.kindName(g.kind))）")
                        .font(.caption)
                        .foregroundStyle(color)
                }
                Button("改目标…") { editingGoal = true }
            } else {
                Button("设一个目标…") { editingGoal = true }
            }
        }
    }

    // MARK: 关键字

    private var keywords: some View {
        Section("关键字") {
            if !meta.keywords.isEmpty {
                FlowChips(items: meta.keywords) { k in
                    if let url { library.removeKeywords([k], from: [url]) }
                }
            }
            TextField("加关键字，回车", text: $newKeyword)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
                .onSubmit { addKeyword(newKeyword) }
            // 打字时提示文稿库里已有的关键词，点一下就加上
            let typed = newKeyword.trimmingCharacters(in: .whitespaces)
            let suggestions = library.keywordUsage.keys
                .filter { !meta.keywords.contains($0) && (typed.isEmpty || $0.localizedCaseInsensitiveContains(typed)) && $0 != typed }
                .sorted { (library.keywordUsage[$0] ?? 0) > (library.keywordUsage[$1] ?? 0) }
                .prefix(8)
            if !suggestions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(suggestions), id: \.self) { k in
                            Button { addKeyword(k) } label: { KeywordChip(name: k) }
                                .buttonStyle(.plain)
                        }
                    }
                }
                .font(.caption)
            }
        }
    }

    private func addKeyword(_ raw: String) {
        let ks = splitKeywords(raw).filter { !meta.keywords.contains($0) }
        defer { newKeyword = "" }
        guard !ks.isEmpty, let url else { return }
        library.addKeywords(ks, to: [url])
    }

    // MARK: 附注

    private var notes: some View {
        Section("附注") {
            ForEach(Array(meta.notes.enumerated()), id: \.offset) { _, note in
                Text(note)
                    .font(.callout)
                    .contextMenu {
                        Button("删掉这条", role: .destructive) {
                            // 从 .folio.json 里现在的那份删（列表里那份可能是 iCloud 还没下好时读的空的），按内容删第一条一样的
                            if let url {
                                library.updateMeta(url) { m in
                                    var n = m["notes"] as? [String] ?? []
                                    if let j = n.firstIndex(of: note) { n.remove(at: j) }
                                    m["notes"] = n.nilIfEmpty
                                }
                            }
                        }
                    }
            }
            TextField("加一条附注，回车", text: $newNote, axis: .vertical)
                .onSubmit {
                    let n = newNote.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !n.isEmpty, let url else { return }
                    library.updateMeta(url) { $0["notes"] = ($0["notes"] as? [String] ?? []) + [n] }
                    newNote = ""
                }
        }
    }

    // MARK: 大纲 / 链接

    private var outline: some View {
        Section("大纲") {
            if editor.outline.headings.isEmpty {
                Text("还没有标题").foregroundStyle(.tertiary)
            }
            ForEach(editor.outline.headings) { h in
                Button { editor.pendingJump = h.range } label: {
                    Text(h.title.isEmpty ? "（空标题）" : h.title)
                        .font(h.level == 1 ? .body.weight(.semibold) : .body)
                        .padding(.leading, CGFloat(h.level - 1) * 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// 这篇里的链接：点一下跳到链接所在的地方，点右边的箭头跟着链接走。指到文稿库里不存在的那篇标成橙色。
    private var links: some View {
        Section("链接") {
            ForEach(editor.outline.links) { link in
                let info = describe(link)
                HStack {
                    Button { editor.pendingJump = link.range } label: {
                        HStack {
                            Image(systemName: info.symbol).foregroundStyle(info.color).font(.caption).frame(width: 14)
                            VStack(alignment: .leading) {
                                Text(link.text.isEmpty ? "（没有文字）" : link.text).lineLimit(1)
                                Text(info.subtitle).font(.caption).foregroundStyle(info.broken ? Color.orange : Color.secondary).lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if !link.url.isEmpty {
                        Button { editor.followLink?(link.url, link.range.location) } label: { Image(systemName: "arrow.up.right") }
                            .buttonStyle(.borderless)
                            .help("打开链接")
                    }
                }
            }
        }
    }

    private func describe(_ link: DocumentOutline.Link) -> (symbol: String, color: Color, subtitle: String, broken: Bool) {
        switch SheetLinks.target(of: link.url) {
        case .empty:
            return ("circle.fill", .gray, "空链接", false)
        case .external(let s):
            return ("globe", .blue, s, false)
        case .fragment(let f):
            return ("number", .blue, "这一篇 › \(f)", false)
        case .local(let path, let fragment):
            let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            let name = stem + (fragment.map { " › \($0)" } ?? "")
            let source = editor.sheetAt?(link.range.location) ?? url
            let missing = source.flatMap { SheetLinks.resolve(link.url, from: $0) }.map { !FileManager.default.fileExists(atPath: $0.url.path) } ?? false
            return missing ? ("exclamationmark.triangle.fill", .orange, "找不到「\(stem)」", true) : ("doc.text", .blue, name, false)
        }
    }

    // MARK: 链入

    private var incoming: some View {
        Section("链入") {
            ForEach(backlinks) { b in
                Button { library.reveal(b.source, jumpTo: b.range) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(b.title).lineLimit(1)
                        Text(b.snippet).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func loadBacklinks() async {
        guard let url, let root = library.root, library.isInLibrary(url) else { backlinks = []; return }
        let hidden = LibraryStore(root: root).privateFolders().map { $0.standardizedFileURL.path + "/" }
        let currentPrivate = hidden.contains { url.standardizedFileURL.path.hasPrefix($0) }
        backlinks = await Task.detached(priority: .utility) {
            // 链入里不露私密组的篇（自己也在私密组里时可以）
            LinkIndex.shared.backlinks(to: url, in: root).filter { source, _ in
                currentPrivate || !hidden.contains { source.standardizedFileURL.path.hasPrefix($0) }
            }.map { source, link in
                let text = (try? String(contentsOf: source, encoding: .utf8)) ?? ""
                let title = SheetPreview(text: String(text.prefix(2000))).title
                return Backlink(source: source, title: title.isEmpty ? source.deletingPathExtension().lastPathComponent : title,
                                snippet: SheetLinks.snippet(around: link.range, in: text), range: link.range)
            }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }.value
    }
}

/// 链到这篇的一处：哪篇、那句话、链接在那篇里的位置。
struct Backlink: Identifiable, Sendable {
    var source: URL
    var title: String
    var snippet: String
    var range: NSRange
    var id: String { source.path + "#\(range.location)" }
}

private struct BacklinkKey: Equatable {
    var url: URL?
    var version: Int
}

/// 关键字小胶囊，点 × 删掉。
struct FlowChips: View {
    @Environment(LibraryModel.self) private var library
    let items: [String]
    let onRemove: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(items, id: \.self) { item in
                    HStack(spacing: 4) {
                        Text(item)
                        Button { onRemove(item) } label: { Image(systemName: "xmark").font(.caption2) }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(library.keywordColors[item].map { AnyShapeStyle($0.color.opacity(0.22)) } ?? AnyShapeStyle(.quaternary), in: Capsule())
                }
            }
        }
    }
}

/// 设 / 改写作目标。
struct GoalEditor: View {
    @Environment(\.dismiss) private var dismiss
    let goal: SheetGoal?
    let onSave: (SheetGoal?) -> Void
    @State private var target = 2000
    @State private var metric = SheetGoal.Metric.words
    @State private var kind = SheetGoal.Kind.atLeast

    static func metricName(_ m: SheetGoal.Metric) -> String {
        switch m {
        case .characters: "字符"
        case .charactersWithoutSpaces: "字符（不含空格）"
        case .words: "字"
        case .sentences: "句"
        case .paragraphs: "段落"
        case .lines: "行"
        case .pages: "页"
        case .readingTime: "秒阅读时间"
        }
    }

    static func kindName(_ k: SheetGoal.Kind) -> String {
        switch k {
        case .about: "约"
        case .atLeast: "至少"
        case .atMost: "至多"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("方式", selection: $kind) {
                    ForEach(SheetGoal.Kind.allCases, id: \.self) { Text(Self.kindName($0)).tag($0) }
                }
                LabeledContent("数量") {
                    TextField("数量", value: $target, format: .number)
                        .labelsHidden()   // Mac 上不藏的话「数量」会在左边标签之外再显示一遍
                        .multilineTextAlignment(.trailing)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                }
                Picker("单位", selection: $metric) {
                    ForEach(SheetGoal.Metric.allCases, id: \.self) { Text(Self.metricName($0)).tag($0) }
                }
                if goal != nil {
                    Button("去掉目标", role: .destructive) { onSave(nil); dismiss() }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("写作目标")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("好") {
                        onSave(SheetGoal(target: max(1, target), metric: metric, kind: kind))
                        dismiss()
                    }
                }
            }
        }
        .frame(minWidth: 320, minHeight: 260)
        .onAppear {
            if let goal { target = goal.target; metric = goal.metric; kind = goal.kind }
        }
    }
}

extension Array {
    var nilIfEmpty: Self? { isEmpty ? nil : self }
}
