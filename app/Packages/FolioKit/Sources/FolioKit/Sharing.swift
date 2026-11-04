import Foundation
import Security

/// App 和分享扩展（以后还有小组件）共用的小东西：文稿库位置（书签）、分组列表、上次放进的组。
/// 放在共享的钥匙串组里（`YNMBJ5H736.com.ethanys.folio.shared`）：团队现成的描述文件就允许，不用在开发者账号上建 App Group
/// （苹果的公开 API 建不了 App Group，实测过）。只在 iPhone / iPad 上用。
public enum SharedItems {
    public static let accessGroup = "YNMBJ5H736.com.ethanys.folio.shared"
    static let service = "com.ethanys.folio.shared"

    public static let libraryBookmark = "libraryRootBookmark"
    public static let groups = "libraryGroups"
    public static let lastShareGroup = "lastShareGroup"

    public static func data(_ key: String) -> Data? {
        var query = base(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    @discardableResult
    public static func set(_ data: Data?, for key: String) -> Bool {
        let query = base(key)
        guard let data else { return SecItemDelete(query as CFDictionary) == errSecSuccess }
        let update = [kSecValueData as String: data] as CFDictionary
        if SecItemUpdate(query as CFDictionary, update) == errSecSuccess { return true }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    public static func strings(_ key: String) -> [String] {
        data(key).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
    }

    public static func set(strings: [String], for key: String) {
        set(try? JSONEncoder().encode(strings), for: key)
    }

    private static func base(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key,
         kSecAttrAccessGroup as String: accessGroup,
         kSecUseDataProtectionKeychain as String: true]
    }
}

/// App Group 的容器（排队的分享放这里）。开发者账号上还没有这个 App Group，现在拿到的是 nil，分享扩展只走直接写进文稿库那条路。
public enum AppGroup {
    public static let id = "group.com.ethanys.folio"
    public static var container: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) }
}

/// 分享过来的一份：正文（可以改）、图片、放进哪个组（相对路径，nil 是收件箱）。
public struct ShareDraft: Equatable, Sendable {
    public struct Image: Equatable, Sendable {
        public var data: Data
        public var ext: String
        public init(data: Data, ext: String) {
            self.data = data
            self.ext = ext
        }
    }

    public var text: String
    public var images: [Image]
    public var group: String?

    public init(text: String, images: [Image] = [], group: String? = nil) {
        self.text = text
        self.images = images
        self.group = group
    }

    /// 什么都没有（不存空文稿）
    public var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && images.isEmpty }
}

public enum ShareComposer {
    /// 分享过来的文字和网址拼成正文：文字在前，网址一个一行，写成 `[标题](网址)`（第一行是它的话，文稿就以标题命名）；
    /// 网页上选中的字（quotes）接在网址后面，写成引用。
    /// 没有标题的网址用网站名加路径当标题（fallbackTitle），不再写成 `<网址>`（不然真机上文件名会成一串带尖括号的网址）。
    /// 和网址一模一样的文字（有的 App 把网址也当文字给一份）不重复写。
    public static func compose(texts: [String], links: [(url: URL, title: String?)], quotes: [String] = []) -> String {
        let urls = Set(links.map(\.url.absoluteString))
        var lines: [String] = []
        for t in texts {
            let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.isEmpty || urls.contains(s) || lines.contains(s) { continue }
            lines.append(s)
        }
        for link in links {
            var title = link.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if title.isEmpty || title == link.url.absoluteString { title = fallbackTitle(for: link.url) }
            let line = "[\(escape(title))](\(link.url.absoluteString))"
            if !lines.contains(line) { lines.append(line) }
        }
        for q in quotes {
            let s = q.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.isEmpty { continue }
            let quote = s.split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces).isEmpty ? ">" : "> " + $0 }
                .joined(separator: "\n")
            if !lines.contains(quote) { lines.append(quote) }
        }
        return lines.joined(separator: "\n\n")
    }

    /// 网页没给标题、也取不到时的标题：网站名加路径（去掉 www.，中文路径解码），比如 `apple.com/iphone-18-pro`。
    public static func fallbackTitle(for url: URL) -> String {
        var host = url.host(percentEncoded: false) ?? ""
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var parts = url.path(percentEncoded: false).split(separator: "/").map(String.init)
        // 网页文件的后缀（.html / .php 之类）不要
        if let last = parts.last, let dot = last.lastIndex(of: "."), dot != last.startIndex,
           ["html", "htm", "shtml", "php", "asp", "aspx", "jsp"].contains(last[last.index(after: dot)...].lowercased()) {
            parts[parts.count - 1] = String(last[..<dot])
        }
        let path = parts.joined(separator: "/")
        var title = path.isEmpty ? host : host.isEmpty ? path : host + "/" + path
        if title.isEmpty { title = url.absoluteString }
        if title.count > 80 { title = String(title.prefix(80)) + "…" }
        return title
    }

    /// 网页的标题里常带着网站名、多余的空白（换行、连着几个空格）：压成一行。
    public static func cleanTitle(_ title: String?) -> String? {
        guard let title else { return nil }
        let s = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return s.isEmpty ? nil : s
    }

    /// 链接文字里的方括号会把链接弄断
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
    }
}

extension LibraryStore {
    /// 把分享来的存成一篇：放进 group（找不到或空着就进收件箱），文件名跟着第一行走；图片存进它旁边的 assets/，接在正文后面。
    @discardableResult
    public func saveShared(_ draft: ShareDraft) throws -> URL {
        var folder = try inbox()
        if let group = draft.group, let url = FolioURL.resolve(group, in: root, sheet: false) {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue, !isArchived(url) { folder = url }
        }
        var url = try createSheet(in: folder, text: draft.text)
        let title = SheetPreview(text: draft.text).title
        url = try renameSheetToTitle(url, title: title.isEmpty ? "分享的图片" : title)
        guard !draft.images.isEmpty else { return url }
        var text = draft.text
        for image in draft.images {
            let path = try ImageAssets.save(image.data, ext: image.ext, besides: url)
            text += (text.isEmpty ? "" : "\n\n") + ImageAssets.markdown(for: path)
        }
        try CoordinatedText.write(text, to: url)
        return url
    }
}

/// 分享扩展进不了文稿库时（拿不到文件夹的权限），先放在 App Group 的 Pending/ 里：一份一个文件夹（draft.json + 图片），
/// App 下次打开时一份份放进文稿库，放好的删掉。
public enum ShareQueue {
    struct Stored: Codable {
        var text: String
        var group: String?
        var images: [String]
        var created: Date
    }

    static func folder(in container: URL) -> URL {
        container.appendingPathComponent("Pending", isDirectory: true)
    }

    public static func enqueue(_ draft: ShareDraft, in container: URL, now: Date = Date()) throws {
        let item = folder(in: container).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)
        var names: [String] = []
        for (i, image) in draft.images.enumerated() {
            let name = "\(i).\(image.ext.isEmpty ? "png" : image.ext.lowercased())"
            try image.data.write(to: item.appendingPathComponent(name), options: .atomic)
            names.append(name)
        }
        let stored = Stored(text: draft.text, group: draft.group, images: names, created: now)
        try LibraryStore.encoder.encode(stored).write(to: item.appendingPathComponent("draft.json"), options: .atomic)
    }

    /// 等着的几份（先来的在前）
    public static func pending(in container: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder(in: container), includingPropertiesForKeys: [.creationDateKey],
                                                                  options: [.skipsHiddenFiles])) ?? []
        return items.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("draft.json").path) }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
                return da < db
            }
    }

    /// 都放进文稿库，返回新建的那几篇。放不进的那份留着，下次再试。
    @discardableResult
    public static func drain(into store: LibraryStore, from container: URL) -> [URL] {
        var created: [URL] = []
        for item in pending(in: container) {
            guard let data = try? Data(contentsOf: item.appendingPathComponent("draft.json")),
                  let stored = try? LibraryStore.decoder.decode(Stored.self, from: data) else { continue }
            let images = stored.images.compactMap { name -> ShareDraft.Image? in
                guard let d = try? Data(contentsOf: item.appendingPathComponent(name)) else { return nil }
                return ShareDraft.Image(data: d, ext: (name as NSString).pathExtension)
            }
            do {
                created.append(try store.saveShared(ShareDraft(text: stored.text, images: images, group: stored.group)))
                try? FileManager.default.removeItem(at: item)
            } catch {
                continue
            }
        }
        return created
    }
}
