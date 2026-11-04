import FolioKit
import SwiftUI

/// 文稿库里能链过去的一篇。
struct LinkCandidate: Identifiable, Hashable, Sendable {
    var url: URL
    var title: String
    /// 所在的组（「小说 › 第一卷」）。
    var folder: String
    var id: URL { url }
}

/// 加 / 改链接（⌘K，Ulysses 的链接面板）：打字搜文稿标题，点一下链到那篇；点「#」展开它的小标题，链到某一节。
/// 也能直接粘贴网址。改已有的链接时，上面多一栏：现在指向哪、打开它、去掉链接。
struct LinkPicker: View {
    let draft: LinkDraft
    let onEdit: (TextEdit) -> Void
    /// 打开现在这个链接（改已有链接时）。
    let onFollow: (() -> Void)?
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var candidates: [LinkCandidate] = []
    @State private var expanded: URL?
    @State private var headings: [URL: [String]] = [:]
    @State private var ownHeadings: [String] = []
    @FocusState private var searchFocused: Bool

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("搜文稿标题，或粘贴网址", text: $query)
                        .focused($searchFocused)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        #endif
                        .onSubmit { if let web = webAddress { choose(destination: web, label: query) } else if let first = filtered.first { choose(first, heading: nil) } }
                }
                if let existing = draft.existing { current(existing) }
                if let web = webAddress {
                    Section {
                        Button { choose(destination: web, label: query) } label: {
                            Label("链接到 \(web)", systemImage: "globe")
                        }
                    }
                }
                if query.isEmpty, !ownHeadings.isEmpty {
                    Section("这一篇里的小标题") {
                        ForEach(ownHeadings, id: \.self) { h in
                            Button { chooseOwn(h) } label: { Label(h, systemImage: "number").frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }
                                .buttonStyle(.borderless)
                        }
                    }
                }
                Section(query.isEmpty ? "文稿" : "找到的文稿") {
                    if candidates.isEmpty {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if filtered.isEmpty {
                        Text("没有标题里带「\(query)」的文稿").foregroundStyle(.secondary)
                    }
                    ForEach(filtered.prefix(150)) { c in
                        row(c)
                        if expanded == c.url {
                            ForEach(headings[c.url] ?? [], id: \.self) { h in
                                Button { choose(c, heading: h) } label: {
                                    Label(h, systemImage: "number").padding(.leading, 16).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                            }
                            if headings[c.url]?.isEmpty == true {
                                Text("这篇没有小标题").font(.callout).foregroundStyle(.secondary).padding(.leading, 16)
                            }
                        }
                    }
                }
            }
            .navigationTitle(draft.existing == nil ? "加链接" : "改链接")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 480, idealHeight: 560)
        #endif
        .task { await load() }
        .onAppear { searchFocused = true }
    }

    // MARK: 一行

    private func row(_ c: LinkCandidate) -> some View {
        HStack {
            Button { choose(c, heading: nil) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.title).lineLimit(1)
                    if !c.folder.isEmpty { Text(c.folder).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.primary)
            Button { toggle(c) } label: {
                Image(systemName: expanded == c.url ? "chevron.down" : "number")
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help("链到这篇里的某个小标题")
            .accessibilityLabel("小标题")
        }
    }

    /// 改已有的链接：现在指向哪。
    private func current(_ existing: String) -> some View {
        Section("现在指向") {
            let target = draft.source.flatMap { SheetLinks.resolve(existing, from: $0) }
            let missing = target.map { !FileManager.default.fileExists(atPath: $0.url.path) } ?? false
            VStack(alignment: .leading, spacing: 2) {
                Text(describe(existing)).lineLimit(2)
                if missing { Text("找不到这篇了：可能被删了，或在 Ithaca 外面改了名").font(.caption).foregroundStyle(.orange) }
            }
            if let onFollow, !missing, !existing.isEmpty {
                Button { dismiss(); onFollow() } label: { Label("打开", systemImage: "arrow.up.right") }
            }
            Button(role: .destructive) { onEdit(draft.removal); dismiss() } label: { Label("去掉链接，只留文字", systemImage: "minus.circle") }
        }
    }

    private func describe(_ destination: String) -> String {
        switch SheetLinks.target(of: destination) {
        case .external(let s): return s
        case .empty: return "（空链接）"
        case .fragment(let f): return "这一篇 › \(f)"
        case .local(let path, let fragment):
            let name = (path as NSString).lastPathComponent
            let stem = (name as NSString).deletingPathExtension
            return stem + (fragment.map { " › \($0)" } ?? "")
        }
    }

    // MARK: 搜

    private var webAddress: String? {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.contains("://") || q.hasPrefix("mailto:") { return q }
        if q.hasPrefix("www.") { return "https://" + q }
        return nil
    }

    private var filtered: [LinkCandidate] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return candidates }
        let terms = LibrarySearch.terms(q)
        let hits = candidates.filter { c in
            terms.allSatisfy { c.title.range(of: $0, options: LibrarySearch.options) != nil || c.folder.range(of: $0, options: LibrarySearch.options) != nil }
        }
        // 标题开头就对上的排前面
        return hits.filter { $0.title.range(of: q, options: LibrarySearch.options.union(.anchored)) != nil }
            + hits.filter { $0.title.range(of: q, options: LibrarySearch.options.union(.anchored)) == nil }
    }

    private func load() async {
        let root = library.root
        let source = draft.source
        let result = await Task.detached(priority: .userInitiated) { () -> ([LinkCandidate], [String]) in
            var list: [LinkCandidate] = []
            if let root {
                for e in LibraryIndex.entries(in: root) where e.url.standardizedFileURL != source?.standardizedFileURL {
                    let title = SheetPreview(text: LibraryModel.readPrefix(e.url)).title
                    list.append(LinkCandidate(url: e.url, title: title.isEmpty ? e.url.deletingPathExtension().lastPathComponent : title,
                                              folder: Self.folderPath(of: e.url, root: root)))
                }
            }
            let own = source.flatMap { try? CoordinatedText.read($0) }.map { DocumentOutline(markdown: $0).headings.map(\.title).filter { !$0.isEmpty } } ?? []
            return (list, own)
        }.value
        candidates = result.0
        ownHeadings = result.1
    }

    nonisolated static func folderPath(of url: URL, root: URL) -> String {
        let base = root.standardizedFileURL.pathComponents
        let parts = url.deletingLastPathComponent().standardizedFileURL.pathComponents
        return parts.starts(with: base) ? parts.dropFirst(base.count).joined(separator: " › ") : url.deletingLastPathComponent().lastPathComponent
    }

    private func toggle(_ c: LinkCandidate) {
        if expanded == c.url { expanded = nil; return }
        expanded = c.url
        guard headings[c.url] == nil else { return }
        let url = c.url
        Task {
            let list = await Task.detached { (try? CoordinatedText.read(url)).map { DocumentOutline(markdown: $0).headings.map(\.title).filter { !$0.isEmpty } } ?? [] }.value
            headings[url] = list
        }
    }

    // MARK: 选好了

    private func choose(_ c: LinkCandidate, heading: String?) {
        guard let source = draft.source else { return }
        choose(destination: SheetLinks.destination(from: source, to: c.url, heading: heading), label: heading ?? c.title)
    }

    private func chooseOwn(_ heading: String) {
        guard let source = draft.source else { return }
        choose(destination: SheetLinks.destination(from: source, to: source, heading: heading), label: heading)
    }

    private func choose(destination: String, label: String) {
        onEdit(draft.edit(destination: destination, suggestedLabel: label))
        dismiss()
    }
}
