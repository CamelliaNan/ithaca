import FolioKit
import LinkPresentation
import Observation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 分享扩展（Ulysses §8.3）：别的 App 里「分享 → Folio」。网址、文字、图片拼成一篇（存之前能改），选放进哪个组，存进文稿库。
/// 进不了文稿库（这个扩展拿不到那个文件夹的权限）就先排队，Folio 下次打开时放进去——两条路都不丢东西。
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        model.finish = { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) }
        model.cancel = { [weak self] in self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled)) }
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        Task { await model.load(items) }
    }
}

enum ShareError: LocalizedError {
    case noLibraryAccess
    var errorDescription: String? { "进不了文稿库。先打开一次 Ithaca（让它记下文稿库的位置），再分享。" }
}

@MainActor
@Observable
final class ShareModel {
    var text = ""
    var images: [ShareDraft.Image] = []
    /// 文稿库里的组（相对路径，Folio 打开文稿库时记下的）
    var groups: [String] = []
    /// nil：收件箱
    var group: String?
    var isLoading = true
    var isSaving = false
    var error: String?
    @ObservationIgnored var finish: () -> Void = {}
    @ObservationIgnored var cancel: () -> Void = {}

    var isEmpty: Bool { ShareDraft(text: text, images: images).isEmpty }

    func load(_ items: [NSExtensionItem]) async {
        defer { isLoading = false }
        groups = SharedItems.strings(SharedItems.groups).filter { $0 != "收件箱" }
        if let last = SharedItems.data(SharedItems.lastShareGroup).flatMap({ String(data: $0, encoding: .utf8) }), groups.contains(last) { group = last }

        var texts: [String] = []
        var links: [(url: URL, title: String?)] = []
        var quotes: [String] = []
        for item in items {
            // Safari 等把页面标题（或选中的字）放在这里（不一定有，真机上 Safari 就有没给的时候）
            let note = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines)
            var gotLink = false
            var gotPage = false
            var itemURLs: [URL] = []
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier) {
                    // Safari 在网页里跑 GetPageInfo.js 拿到的：标题、网址、选中的字
                    if let page = await Self.loadPage(provider) {
                        links.append((page.url, page.title))
                        if let s = page.selection { quotes.append(s) }
                        gotLink = true
                        gotPage = true
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    if let image = await Self.loadImage(provider) { images.append(image) }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let url = await Self.loadURL(provider), !url.isFileURL {
                        itemURLs.append(url)
                        gotLink = true
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let s = await Self.loadText(provider) { texts.append(s) }
                }
            }
            // 网页本身给了标题时，Safari 另外放的那段字（选中的字或标题）不再当标题用
            links += itemURLs.map { ($0, gotPage ? nil : note) }
            if !gotLink, let note, !note.isEmpty { texts.insert(note, at: 0) }
        }
        links = Self.merge(links)
        // 还是没有标题的网址（别的 App 只给了网址）：上网取一下网页标题，取不到就用网站名加路径（ShareComposer）
        for i in links.indices where (links[i].title ?? "").isEmpty || links[i].title == links[i].url.absoluteString {
            if let title = await Self.fetchTitle(links[i].url) { links[i].title = title }
        }
        text = ShareComposer.compose(texts: texts, links: links, quotes: quotes)
    }

    /// 同一个网址给了几份（Safari 既给网页信息又给网址）：留一份，有标题的那份优先。
    static func merge(_ links: [(url: URL, title: String?)]) -> [(url: URL, title: String?)] {
        // 网页里拿到的网址可能多带一个 #小节
        func key(_ url: URL) -> String { url.absoluteString.split(separator: "#", maxSplits: 1).first.map(String.init) ?? "" }
        var result: [(url: URL, title: String?)] = []
        for link in links {
            if let i = result.firstIndex(where: { key($0.url) == key(link.url) }) {
                if (result[i].title ?? "").isEmpty { result[i].title = link.title }
            } else {
                result.append(link)
            }
        }
        return result
    }

    /// 网页标题（分享时替用户去网页上取）：最多等 5 秒。
    static func fetchTitle(_ url: URL) async -> String? {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        let provider = LPMetadataProvider()
        provider.timeout = 5
        provider.shouldFetchSubresources = false
        let metadata = try? await provider.startFetchingMetadata(for: url)
        return ShareComposer.cleanTitle(metadata?.title)
    }

    func save() {
        guard !isSaving else { return }
        isSaving = true
        error = nil
        let draft = ShareDraft(text: text, images: images, group: group)
        SharedItems.set(group.map { Data($0.utf8) }, for: SharedItems.lastShareGroup)
        do {
            try Self.store(draft)
            finish()
        } catch {
            self.error = "没存成：\(error.localizedDescription)"
            isSaving = false
        }
    }

    /// 先试直接写进文稿库（Folio 记在共享钥匙串里的文件夹书签）；不行就排队（有 App Group 时），等 Folio 打开时放进去。
    nonisolated static func store(_ draft: ShareDraft) throws {
        if let data = SharedItems.data(SharedItems.libraryBookmark) {
            var stale = false
            if let root = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) {
                let accessing = root.startAccessingSecurityScopedResource()
                defer { if accessing { root.stopAccessingSecurityScopedResource() } }
                if FileManager.default.isWritableFile(atPath: root.path), (try? LibraryStore(root: root).saveShared(draft)) != nil { return }
            }
        }
        guard let container = AppGroup.container else { throw ShareError.noLibraryAccess }
        try ShareQueue.enqueue(draft, in: container)
    }

    // MARK: - 读分享过来的东西

    struct Page {
        var url: URL
        var title: String?
        var selection: String?
    }

    /// Safari 跑 GetPageInfo.js 的结果。标题先用网页的 <title>，没有就用 og:title。
    static func loadPage(_ provider: NSItemProvider) async -> Page? {
        let results: [String: String]? = await withCheckedContinuation { c in
            _ = provider.loadItem(forTypeIdentifier: UTType.propertyList.identifier) { item, _ in
                let dict = (item as? NSDictionary)?[NSExtensionJavaScriptPreprocessingResultsKey] as? [String: Any]
                c.resume(returning: dict?.compactMapValues { $0 as? String })
            }
        }
        guard let results, let url = results["url"].flatMap(URL.init(string:)), !url.isFileURL else { return nil }
        let title = ShareComposer.cleanTitle(results["title"]) ?? ShareComposer.cleanTitle(results["ogTitle"])
        let selection = results["selection"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Page(url: url, title: title, selection: selection?.isEmpty == false ? selection : nil)
    }

    static func loadURL(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { c in
            _ = provider.loadItem(forTypeIdentifier: UTType.url.identifier) { item, _ in
                c.resume(returning: (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) })
            }
        }
    }

    static func loadText(_ provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { c in
            _ = provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) { item, _ in
                c.resume(returning: (item as? String) ?? (item as? NSAttributedString)?.string ?? (item as? Data).flatMap { String(data: $0, encoding: .utf8) })
            }
        }
    }

    /// PNG / JPEG / GIF 原样存，别的（照片的 HEIC 等）转成 JPEG。
    static func loadImage(_ provider: NSItemProvider) async -> ShareDraft.Image? {
        let type = provider.registeredContentTypes.first { $0.conforms(to: .image) } ?? .image
        let data: Data? = await withCheckedContinuation { c in
            _ = provider.loadDataRepresentation(for: type) { data, _ in c.resume(returning: data) }
        }
        guard let data else { return nil }
        let ext = type.preferredFilenameExtension?.lowercased() ?? ""
        if ["png", "jpg", "jpeg", "gif"].contains(ext) { return ShareDraft.Image(data: data, ext: ext) }
        guard let jpeg = UIImage(data: data)?.jpegData(compressionQuality: 0.9) else { return nil }
        return ShareDraft.Image(data: jpeg, ext: "jpg")
    }
}

struct ShareView: View {
    @Bindable var model: ShareModel

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $model.text)
                        .frame(minHeight: 180)
                } footer: {
                    Text("第一行是标题，文稿按它命名。")
                }
                if !model.images.isEmpty {
                    Section("图片（接在正文后面）") {
                        ScrollView(.horizontal) {
                            HStack(spacing: 8) {
                                ForEach(model.images.indices, id: \.self) { i in
                                    if let image = UIImage(data: model.images[i].data) {
                                        Image(uiImage: image)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 72, height: 72)
                                            .clipShape(.rect(cornerRadius: 8))
                                    }
                                }
                            }
                        }
                    }
                }
                Section {
                    Picker("放进", selection: $model.group) {
                        Text("收件箱").tag(String?.none)
                        ForEach(model.groups, id: \.self) { g in
                            Text(g.replacingOccurrences(of: "/", with: " › ")).tag(String?.some(g))
                        }
                    }
                    .pickerStyle(.navigationLink)
                }
                if let error = model.error {
                    Section {
                        Text(error).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("存到 Ithaca")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { model.cancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("存") { model.save() }
                        .disabled(model.isLoading || model.isSaving || model.isEmpty)
                }
            }
            .overlay {
                if model.isLoading { ProgressView() }
            }
        }
    }
}
