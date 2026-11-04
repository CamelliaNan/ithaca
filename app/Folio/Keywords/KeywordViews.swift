import FolioKit
import SwiftUI

extension KeywordColor {
    var color: Color {
        switch self {
        case .red: .red
        case .orange: .orange
        case .yellow: .yellow
        case .green: .green
        case .teal: .teal
        case .blue: .blue
        case .purple: .purple
        case .pink: .pink
        case .gray: .gray
        }
    }

    var name: String {
        switch self {
        case .red: "红"
        case .orange: "橙"
        case .yellow: "黄"
        case .green: "绿"
        case .teal: "青"
        case .blue: "蓝"
        case .purple: "紫"
        case .pink: "粉"
        case .gray: "灰"
        }
    }
}

/// 输入框里打的关键词：逗号（中英文都行）隔开就是几个，和 Ulysses 一样。
func splitKeywords(_ raw: String) -> [String] {
    var out: [String] = []
    for part in raw.split(whereSeparator: { $0 == "," || $0 == "，" }) {
        let k = part.trimmingCharacters(in: .whitespaces)
        if !k.isEmpty && !out.contains(k) { out.append(k) }
    }
    return out
}

/// 按拼音排（和文稿按标题排一样）。
func pinyinOrder(_ a: String, _ b: String) -> Bool {
    a.compare(b, options: [.numeric, .caseInsensitive], locale: Locale(identifier: "zh_Hans")) == .orderedAscending
}

/// 一行排不下就换行的排法（关键词标签用）。
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { x = 0; y += row + spacing; row = 0 }
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: width.isFinite ? width : widest, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}

/// 关键词小标签：有颜色就用那个颜色打底。
struct KeywordChip: View {
    @Environment(LibraryModel.self) private var library
    let name: String

    var body: some View {
        let c = library.keywordColors[name]?.color
        Text(name)
            .padding(.horizontal, 5)
            .background(c.map { AnyShapeStyle($0.opacity(0.22)) } ?? AnyShapeStyle(.quaternary), in: Capsule())
            .foregroundStyle(c.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
    }
}

// MARK: - 关键词管理

/// 全库的关键词：用了几篇、颜色；改名（改成已有的就是合并）、删除、点进去看用了它的文稿。
struct KeywordManagerView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var byCount = false
    @State private var renaming: String?
    @State private var newName = ""
    @State private var deleting: String?

    private var keywords: [(name: String, count: Int)] {
        let all = library.keywordUsage.map { ($0.key, $0.value) }
        return byCount
            ? all.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : pinyinOrder($0.0, $1.0) }
            : all.sorted { pinyinOrder($0.0, $1.0) }
    }

    var body: some View {
        List {
            Section {
                ForEach(keywords, id: \.name) { k in
                    Button {
                        library.sidebar = .keyword(k.name)
                        dismiss()
                    } label: {
                        HStack {
                            Circle().fill(library.keywordColors[k.name]?.color ?? .clear)
                                .overlay(Circle().stroke(.quaternary))
                                .frame(width: 10, height: 10)
                            Text(k.name).foregroundStyle(.primary)
                            Spacer()
                            Text("\(k.count) 篇").foregroundStyle(.secondary).monospacedDigit()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu { menu(k.name) }
                    .swipeActions(edge: .trailing) {
                        Button("删除", systemImage: "trash", role: .destructive) { deleting = k.name }
                        Button("改名", systemImage: "pencil") { newName = k.name; renaming = k.name }
                    }
                }
            } footer: {
                Text("点一个关键词看用了它的所有文稿。改名时改成已有的名字，就把两个合成一个。只改附注，正文不动。")
            }
        }
        .overlay {
            if library.keywordUsage.isEmpty {
                ContentUnavailableView("还没有关键词", systemImage: "tag", description: Text("在文稿的 Dashboard 里加，或者在列表里多选后右键「关键词…」。"))
            }
        }
        .navigationTitle("关键词")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("好") { dismiss() } }
            ToolbarItem {
                Picker("排序", selection: $byCount) {
                    Text("按名称").tag(false)
                    Text("按用得多").tag(true)
                }
                .pickerStyle(.menu)
            }
        }
        .alert("关键词改名", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("新名字", text: $newName)
            Button("改名") { if let old = renaming { library.renameKeyword(old, to: newName) } }
            Button("取消", role: .cancel) {}
        } message: {
            if let old = renaming, library.keywordUsage[newName.trimmingCharacters(in: .whitespaces)] != nil, newName != old {
                Text("「\(newName)」已经有了，会把「\(old)」合并进去。")
            } else {
                Text("所有用了它的文稿一起改。")
            }
        }
        .confirmationDialog("删除这个关键词？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { k in
            Button("从 \(library.keywordUsage[k] ?? 0) 篇文稿上去掉", role: .destructive) { library.deleteKeyword(k) }
        } message: { k in
            Text("「\(k)」会从所有文稿上去掉，文稿本身不动。")
        }
    }

    @ViewBuilder
    private func menu(_ k: String) -> some View {
        Button("改名…", systemImage: "pencil") { newName = k; renaming = k }
        Menu("颜色") {
            Button("无") { library.setKeywordColor(nil, for: k) }
            ForEach(KeywordColor.allCases, id: \.self) { c in
                Button { library.setKeywordColor(c, for: k) } label: {
                    Label(c.name, systemImage: library.keywordColors[k] == c ? "checkmark.circle.fill" : "circle.fill")
                }
                .tint(c.color)
            }
        }
        Divider()
        Button("删除…", systemImage: "trash", role: .destructive) { deleting = k }
    }
}

// MARK: - 给几篇加 / 去关键词

/// 选中的几篇一起加或去关键词：全都有的打勾，部分有的画横线，点一下就全加或全去。
struct KeywordAssignView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    let target: KeywordTarget
    @State private var newKeyword = ""

    private var metas: [SheetMeta] { target.urls.map(library.meta(for:)) }

    var body: some View {
        let metas = self.metas
        let names = Set(library.keywordUsage.keys).union(metas.flatMap(\.keywords))
            .sorted(by: pinyinOrder)
        List {
            Section {
                HStack {
                    TextField("新关键词，回车加上", text: $newKeyword)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        #endif
                        .onSubmit(addNew)
                    Button("加上", action: addNew).disabled(newKeyword.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Section {
                ForEach(names, id: \.self) { k in
                    let have = metas.filter { $0.keywords.contains(k) }.count
                    Button {
                        if have == metas.count {
                            library.removeKeywords([k], from: target.urls)
                        } else {
                            library.addKeywords([k], to: target.urls)
                        }
                    } label: {
                        HStack {
                            Image(systemName: have == metas.count ? "checkmark.circle.fill" : have > 0 ? "minus.circle.fill" : "circle")
                                .foregroundStyle(have > 0 ? Color.accentColor : .secondary)
                            KeywordChip(name: k)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } footer: {
                Text(target.urls.count > 1 ? "\(target.urls.count) 篇一起改：打勾 = 都有，横线 = 有的有。" : "")
            }
        }
        .navigationTitle(target.urls.count > 1 ? "\(target.urls.count) 篇的关键词" : "关键词")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("好") { dismiss() } } }
    }

    private func addNew() {
        let ks = splitKeywords(newKeyword)
        guard !ks.isEmpty else { return }
        library.addKeywords(ks, to: target.urls)
        newKeyword = ""
    }
}

// MARK: - 过滤器

/// 新建 / 改过滤器：名字、全部满足或任一满足、一条条条件；底下实时显示现在符合几篇。
struct FilterEditorView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    let draft: FilterDraft
    @State private var name = ""
    @State private var matchAll = true
    @State private var conditions: [EditableCondition] = []
    @State private var matching: Int?
    /// 新建时的 id 要固定住：每次现算一个的话，存的和跳过去的不是同一个（实测跳过去是空的）。
    @State private var newID = UUID().uuidString

    struct EditableCondition: Identifiable {
        let id = UUID()
        var condition: SheetFilter.Condition
    }

    private var filter: SheetFilter {
        SheetFilter(id: draft.filter?.id ?? newID, name: name.trimmingCharacters(in: .whitespaces).isEmpty ? "过滤器" : name,
                    matchAll: matchAll, conditions: conditions.map(\.condition))
    }

    var body: some View {
        Form {
            Section {
                TextField("名字", text: $name)
                LabeledContent("范围", value: scopeName)
                Picker("条件", selection: $matchAll) {
                    Text("全部满足").tag(true)
                    Text("任一满足").tag(false)
                }
            }
            ForEach($conditions) { $c in
                Section {
                    ConditionEditor(condition: $c.condition, keywords: library.keywordUsage.keys.sorted(by: pinyinOrder))
                    Button("去掉这条", role: .destructive) { conditions.removeAll { $0.id == c.id } }
                }
            }
            Section {
                Menu {
                    Button("文字包含…") { conditions.append(.init(condition: .text(.contains, "", .fullText))) }
                    Button("关键词…") { conditions.append(.init(condition: .keywords(.any, []))) }
                    Button("修改日期…") { conditions.append(.init(condition: .date(.modified, .lastDays(7)))) }
                    Button("创建日期…") { conditions.append(.init(condition: .date(.created, .lastDays(30)))) }
                } label: {
                    Label("加一条条件", systemImage: "plus.circle")
                }
            } footer: {
                if let matching { Text("现在符合：\(matching) 篇") }
            }
            if let existing = draft.filter {
                Section {
                    Button("删除过滤器", role: .destructive) {
                        library.deleteFilter(FilterRef(folder: draft.folder, filter: existing))
                        dismiss()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(draft.filter == nil ? "新建过滤器" : "改过滤器")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("好") {
                    library.saveFilter(filter, in: draft.folder)
                    library.sidebar = .filter(draft.folder, filter.id, filter.name)
                    dismiss()
                }
            }
        }
        .onAppear {
            guard let f = draft.filter else { return }
            name = f.name
            matchAll = f.matchAll
            conditions = f.conditions.map { EditableCondition(condition: $0) }
        }
        .task(id: filterKey) {
            try? await Task.sleep(for: .milliseconds(300))
            let f = filter, folder = draft.folder
            matching = await Task.detached(priority: .userInitiated) {
                FilterRunner.run(f, under: folder) { ContentCache.shared.text(of: $0) }.count
            }.value
        }
    }

    /// 条件变了就重算符合几篇。
    private var filterKey: String {
        "\(matchAll)" + conditions.map { "\($0.condition)" }.joined(separator: "|")
    }

    private var scopeName: String {
        guard let root = library.root, draft.folder.standardizedFileURL.path != root.standardizedFileURL.path else { return "整个文稿库" }
        let rel = library.relativeFolder(of: draft.folder.appendingPathComponent("x"))
        return rel.isEmpty ? draft.folder.lastPathComponent : rel
    }
}

/// 一条条件的编辑。
private struct ConditionEditor: View {
    @Binding var condition: SheetFilter.Condition
    let keywords: [String]

    var body: some View {
        switch condition {
        case .text(let op, let value, let scope):
            Picker("在", selection: Binding(get: { scope }, set: { condition = .text(op, value, $0) })) {
                Text("全文").tag(SheetFilter.TextScope.fullText)
                Text("标题").tag(SheetFilter.TextScope.title)
            }
            Picker("", selection: Binding(get: { op }, set: { condition = .text($0, value, scope) })) {
                Text("包含").tag(SheetFilter.TextOp.contains)
                Text("不包含").tag(SheetFilter.TextOp.doesNotContain)
            }
            .pickerStyle(.segmented)
            TextField("文字", text: Binding(get: { value }, set: { condition = .text(op, $0, scope) }))
        case .keywords(let match, let values):
            Picker("关键词", selection: Binding(get: { match }, set: { condition = .keywords($0, values) })) {
                Text("有其中任一个").tag(SheetFilter.KeywordMatch.any)
                Text("全都有").tag(SheetFilter.KeywordMatch.all)
                Text("都没有").tag(SheetFilter.KeywordMatch.none)
            }
            if keywords.isEmpty {
                Text("文稿库里还没有关键词").foregroundStyle(.secondary)
            } else {
                // 点一下选上 / 取消
                FlowLayout {
                    ForEach(keywords, id: \.self) { k in
                        let on = values.contains(k)
                        Button {
                            condition = .keywords(match, on ? values.filter { $0 != k } : values + [k])
                        } label: {
                            Text(k)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), in: Capsule())
                                .foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }
        case .date(let field, let range):
            Picker("日期", selection: Binding(get: { field }, set: { condition = .date($0, range) })) {
                Text("修改日期").tag(SheetFilter.DateField.modified)
                Text("创建日期").tag(SheetFilter.DateField.created)
            }
            Picker("", selection: Binding(get: { Self.isLast(range) }, set: { last in
                condition = .date(field, last ? .lastDays(7) : .between(Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date(), Date()))
            })) {
                Text("最近几天").tag(true)
                Text("某段时间").tag(false)
            }
            .pickerStyle(.segmented)
            switch range {
            case .lastDays(let n):
                Stepper("最近 \(n) 天（含今天）", value: Binding(get: { n }, set: { condition = .date(field, .lastDays(max(1, $0))) }), in: 1...3650)
            case .between(let from, let to):
                DatePicker("从", selection: Binding(get: { from }, set: { condition = .date(field, .between($0, to)) }), displayedComponents: .date)
                DatePicker("到", selection: Binding(get: { to }, set: { condition = .date(field, .between(from, $0)) }), displayedComponents: .date)
            }
        }
    }

    static func isLast(_ r: SheetFilter.DateRange) -> Bool {
        if case .lastDays = r { return true }
        return false
    }
}
