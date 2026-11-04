import FolioKit
import SwiftUI

/// 快速打开（⌘O）：搜整个文稿库，回车打开第一个。
struct QuickOpenView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var search = SearchModel()
    @State private var selected: URL?
    @FocusState private var fieldFocused: Bool
    /// 只在眼前这个组（含子分组）里找
    @State private var inGroup = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜标题和正文", text: $search.query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($fieldFocused)
                    .onSubmit { open(selected ?? search.hits.first?.url) }
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    #endif
                if search.isSearching { ProgressView().controlSize(.small) }
            }
            .padding(12)
            if let folder = library.currentFolder {
                Picker("范围", selection: $inGroup) {
                    Text("整个文稿库").tag(false)
                    Text("「\(folder.lastPathComponent)」里").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
            Divider()
            List(selection: $selected) {
                ForEach(search.hits) { hit in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hit.title).font(.headline).lineLimit(1)
                        if !hit.snippet.isEmpty {
                            Text(hit.snippet).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Text(library.relativeFolder(of: hit.url)).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                    }
                    .tag(hit.url)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { open(hit.url) }
                    #if os(iOS)
                    .onTapGesture { open(hit.url) }
                    #endif
                }
            }
            .listStyle(.plain)
            .overlay {
                if !search.query.isEmpty && search.hits.isEmpty && !search.isSearching {
                    ContentUnavailableView.search(text: search.query)
                }
            }
        }
        #if os(macOS)
        .frame(width: 560, height: 420)
        .onKeyPress(.escape) { dismiss(); return .handled }
        #endif
        .onChange(of: inGroup) { setScope() }
        .onAppear {
            inGroup = library.quickOpenInGroup && library.currentFolder != nil
            library.quickOpenInGroup = false
            setScope()
            if let query = library.quickOpenQuery {
                library.quickOpenQuery = nil
                search.query = query
            }
            fieldFocused = true
        }
    }

    private func setScope() {
        if inGroup, let folder = library.currentFolder {
            search.scope = { LibraryIndex.sheetsInOrder(under: folder) }
        } else {
            let (root, externals, files) = (library.root, library.places.folders, library.places.files)
            search.scope = { LibraryModel.searchScope(root: root, externals: externals, files: files) }
        }
        search.run()
    }

    private func open(_ url: URL?) {
        guard let url, let hit = search.hits.first(where: { $0.url == url }) else { return }
        library.reveal(url, jumpTo: hit.inTitle ? nil : hit.range)
        dismiss()
    }
}
