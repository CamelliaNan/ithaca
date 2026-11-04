import FolioKit
import SwiftUI

/// 浏览备份（Ulysses 的 File › Browse Backups / 齿轮 › Backup）：列出每份备份，点进去像文稿库一样一层层看，
/// 单篇、分组、整份都能恢复。恢复只往文稿库里添，不覆盖现有的。
struct BackupsView: View {
    @Environment(BackupModel.self) private var backups
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var deleting: Backup?

    private static let explanation = "开着 Ithaca 满 5 分钟后自动做第一份，之后每小时一份（文稿库没改动就跳过）。保留最近 24 小时、14 天、26 周的，每月一份永久保留。手动备份会锁定，不会被自动清理。备份只在这台设备上，外部文件夹不备份。"

    var body: some View {
        List {
            Section {
                ForEach(backups.backups) { b in
                    NavigationLink {
                        BackupFolderView(place: BackupPlace(backup: b, folder: b.url))
                    } label: {
                        BackupRow(backup: b)
                    }
                    .contextMenu { menu(b) }
                    .swipeActions(edge: .leading) {
                        Button(b.isLocked ? "解锁" : "锁定", systemImage: b.isLocked ? "lock.open" : "lock") { backups.setLocked(b, !b.isLocked) }
                            .tint(.orange)
                    }
                    .swipeActions(edge: .trailing) {
                        Button("删除", systemImage: "trash", role: .destructive) { deleting = b }
                    }
                }
            } footer: {
                #if os(iOS)
                Text(Self.explanation)
                #endif
            }
        }
        #if os(macOS)
        // Mac 的列表脚注只排一行，后半句被截掉（实测），所以放到列表下面
        .safeAreaInset(edge: .bottom) {
            Text(Self.explanation)
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.vertical, 10)
        }
        #endif
        .navigationTitle("备份")
        .overlay {
            if backups.backups.isEmpty {
                ContentUnavailableView("还没有备份", systemImage: "clock.arrow.circlepath",
                                       description: Text(library.root == nil ? "先选好文稿库位置。" : "开着 Ithaca 满 5 分钟后会自动做第一份，也可以现在手动备份。"))
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await backups.backupNow() }
                } label: {
                    if backups.isWorking { ProgressView().controlSize(.small) } else { Label("立即备份", systemImage: "plus.circle") }
                }
                .disabled(backups.isWorking || library.root == nil)
                .help("手动备份一份（锁定，不会被自动清理）")
            }
            #if os(macOS)
            ToolbarItem(placement: .cancellationAction) {
                Button("完成") { dismiss() }
            }
            #endif
        }
        .onAppear { backups.refresh() }
        .confirmationDialog("删除这份备份？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { b in
            Button("删除", role: .destructive) { backups.delete(b) }
        } message: { b in
            Text("「\(b.date.formatted(date: .long, time: .shortened))」的备份会被永久删除，文稿库本身不受影响。")
        }
        .alert("出错了", isPresented: Binding(get: { backups.errorMessage != nil }, set: { if !$0 { backups.errorMessage = nil } })) {
            Button("好") {}
        } message: {
            Text(backups.errorMessage ?? "")
        }
    }

    @ViewBuilder
    private func menu(_ b: Backup) -> some View {
        Button(b.isLocked ? "解锁" : "锁定", systemImage: b.isLocked ? "lock.open" : "lock") { backups.setLocked(b, !b.isLocked) }
        #if os(macOS)
        Button("在 Finder 中显示", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([b.url]) }
        #endif
        Divider()
        Button("删除…", systemImage: "trash", role: .destructive) { deleting = b }
    }
}

struct BackupPlace: Hashable {
    var backup: Backup
    var folder: URL
    var isRoot: Bool { folder.standardizedFileURL == backup.url.standardizedFileURL }
}

struct BackupSheet: Hashable {
    var backup: Backup
    var url: URL
}

private struct BackupRow: View {
    let backup: Backup

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(backup.date.formatted(date: .long, time: .shortened))
                Text(backup.date.formatted(.relative(presentation: .named)))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if backup.isLocked {
                Image(systemName: "lock.fill").foregroundStyle(.orange).help("锁定：不会被自动清理")
            }
        }
    }
}

// MARK: - 备份里的一层

/// 备份里的一个文件夹：子分组在上、文稿在下，顺序和当时的文稿库一样。
struct BackupFolderView: View {
    let place: BackupPlace
    @Environment(LibraryModel.self) private var library
    @State private var contents: LibraryScanner.Contents?
    @State private var restoreState = RestoreState()

    var body: some View {
        List {
            if let contents {
                if !contents.folders.isEmpty {
                    Section {
                        ForEach(contents.folders, id: \.self) { f in
                            NavigationLink {
                                BackupFolderView(place: BackupPlace(backup: place.backup, folder: f))
                            } label: {
                                Label(f.lastPathComponent, systemImage: "folder")
                            }
                            .contextMenu { Button("恢复这个分组", systemImage: "arrow.uturn.backward") { restore(f) } }
                            .swipeActions { Button("恢复", systemImage: "arrow.uturn.backward") { restore(f) }.tint(.accentColor) }
                        }
                    }
                }
                Section {
                    ForEach(contents.sheets, id: \.self) { s in
                        NavigationLink {
                            BackupSheetView(sheet: BackupSheet(backup: place.backup, url: s))
                        } label: {
                            BackupSheetRow(url: s)
                        }
                        .contextMenu { Button("恢复这一篇", systemImage: "arrow.uturn.backward") { restore(s) } }
                        .swipeActions { Button("恢复", systemImage: "arrow.uturn.backward") { restore(s) }.tint(.accentColor) }
                    }
                }
            }
        }
        .navigationTitle(place.isRoot ? place.backup.date.formatted(date: .abbreviated, time: .shortened) : place.folder.lastPathComponent)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .overlay {
            if let contents, contents.folders.isEmpty, contents.sheets.isEmpty {
                ContentUnavailableView("这里是空的", systemImage: "folder")
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(place.isRoot ? "恢复整份" : "恢复这组") { restore(place.folder) }
                    .help(place.isRoot ? "整份备份放进文稿库，成为一个新分组" : "放回原来的位置；重名的会自动编号，不覆盖现有的")
            }
        }
        .task(id: place) {
            contents = try? LibraryScanner.contents(of: place.folder)
        }
        .restoreAlerts($restoreState)
    }

    private func restore(_ item: URL) {
        restoreState.run(item, backupRoot: place.backup.url, library: library)
    }
}

private struct BackupSheetRow: View {
    let url: URL
    @State private var preview: SheetPreview?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(preview?.title.isEmpty == false ? preview!.title : url.deletingPathExtension().lastPathComponent)
                .lineLimit(1)
            if let excerpt = preview?.excerpt, !excerpt.isEmpty {
                Text(excerpt).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .task(id: url) {
            let url = url
            preview = await Task.detached { SheetPreview(text: LibraryModel.readPrefix(url)) }.value
        }
    }
}

/// 备份里的一篇：只读看全文，确认是要的那一版再恢复。
struct BackupSheetView: View {
    let sheet: BackupSheet
    @Environment(LibraryModel.self) private var library
    @State private var paragraphs: [String] = []
    @State private var restoreState = RestoreState()

    var body: some View {
        ScrollView {
            // 一段一个 Text、懒加载：整篇塞进一个 Text 的话，长章节（几万字）高度超过绘制上限，整块是空白（实测）
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(paragraphs.indices, id: \.self) { i in
                    Text(paragraphs[i].isEmpty ? " " : paragraphs[i])
                        .lineSpacing(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
        }
        .navigationTitle(sheet.url.deletingPathExtension().lastPathComponent)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("恢复这一篇") {
                    restoreState.run(sheet.url, backupRoot: sheet.backup.url, library: library)
                }
                .help("放回原来的组；重名的会自动编号，不覆盖现有的")
            }
        }
        .task(id: sheet) {
            let text = (try? String(contentsOf: sheet.url, encoding: .utf8)) ?? "（读不出来）"
            paragraphs = text.components(separatedBy: "\n")
        }
        .restoreAlerts($restoreState)
    }
}

// MARK: - 恢复结果

struct RestoreState {
    var restored: URL?
    var failure: String?

    @MainActor
    mutating func run(_ item: URL, backupRoot: URL, library: LibraryModel) {
        do {
            restored = try library.restore(fromBackup: item, backupRoot: backupRoot)
        } catch {
            failure = "恢复没成功：\(error.localizedDescription)"
        }
    }
}

private struct RestoreAlerts: ViewModifier {
    @Binding var state: RestoreState
    @Environment(LibraryModel.self) private var library
    @Environment(BackupModel.self) private var backups

    func body(content: Content) -> some View {
        content
            .alert("已恢复", isPresented: Binding(get: { state.restored != nil }, set: { if !$0 { state.restored = nil } }), presenting: state.restored) { url in
                Button("去看看") {
                    library.show(restored: url)
                    library.isBackupsPresented = false
                    backups.close()
                }
                Button("好", role: .cancel) {}
            } message: { url in
                Text("「\(url.deletingPathExtension().lastPathComponent)」放在了「\(place(of: url))」。")
            }
            .alert("出错了", isPresented: Binding(get: { state.failure != nil }, set: { if !$0 { state.failure = nil } })) {
                Button("好") {}
            } message: {
                Text(state.failure ?? "")
            }
    }

    private func place(of url: URL) -> String {
        let folder = library.relativeFolder(of: url)
        return folder.isEmpty ? "文稿库" : folder
    }
}

extension View {
    func restoreAlerts(_ state: Binding<RestoreState>) -> some View {
        modifier(RestoreAlerts(state: state))
    }
}
