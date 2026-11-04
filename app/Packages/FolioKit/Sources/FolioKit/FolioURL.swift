import Foundation

/// folio:// 链接（Ulysses 的 x-callback-url）：别的 App、快捷指令、外部工具往 Folio 里新建 / 追加 / 打开文稿。
/// 写法 `folio://x-callback-url/new-sheet?text=…&group=小说/卷一&x-success=…`，也认 `folio://new-sheet?…`。
/// 文稿、分组用相对文稿库的路径认（`小说/卷一/第一章.md`，.md 可省），返回给 x-success 的 targetId 也是它。
/// 只做不删东西的动作，所以不要授权（Ulysses 不要授权的那几个也是这些）。
public enum FolioURL {
    public enum Position: String, Sendable {
        case begin, end
    }

    public enum Command: Equatable, Sendable {
        /// 新建一篇（group 空着就进收件箱）；open：建好打开它
        case newSheet(text: String, group: String?, open: Bool)
        /// 往一篇里加字（开头或末尾，另起一行）
        case insert(id: String, text: String, position: Position)
        /// 新建分组（parent 空着就在文稿库最外层）
        case newGroup(name: String, parent: String?)
        /// 打开一篇 / 一个组
        case open(id: String)
        /// 打开快速打开并填上要搜的字
        case search(query: String)
        /// 打开「全部」「近 7 天」「收藏」（Ulysses 的 open-all / open-recent / open-favorites）
        case openList(List)
        /// 打开上次打开的那篇（Folio 自己的；控制中心「上一篇」用）
        case openLast
        case getVersion
    }

    public enum List: String, Equatable, Sendable {
        case all, recent, favorites
    }

    public struct Request: Equatable, Sendable {
        public var command: Command
        public var success: URL?
        public var error: URL?
        public var cancel: URL?
    }

    public enum ParseError: Error, Equatable, Sendable {
        case unknownAction(String)
        case missing(String)
    }

    public static let scheme = "folio"

    /// 拼一个 folio:// 链接（小组件、控件、主屏快捷操作点开用）
    public static func link(_ action: String, _ params: [String: String] = [:]) -> URL {
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = "x-callback-url"
        parts.path = "/" + action
        if !params.isEmpty { parts.queryItems = params.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        return parts.url!
    }

    public static func parse(_ url: URL) -> Result<Request, ParseError> {
        guard url.scheme?.lowercased() == scheme, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .failure(.unknownAction(url.absoluteString))
        }
        // folio://x-callback-url/new-sheet 或 folio://new-sheet
        var action = parts.host ?? ""
        if action == "x-callback-url" { action = String(parts.path.drop { $0 == "/" }) }
        var q: [String: String] = [:]
        for item in parts.queryItems ?? [] { q[item.name] = item.value ?? "" }
        func value(_ k: String) -> String? { q[k].flatMap { $0.isEmpty ? nil : $0 } }
        func flag(_ k: String) -> Bool { ["yes", "true", "1"].contains((q[k] ?? "").lowercased()) }

        let command: Command
        switch action.lowercased() {
        case "new-sheet":
            command = .newSheet(text: q["text"] ?? "", group: value("group"), open: flag("open"))
        case "insert":
            guard let id = value("id") else { return .failure(.missing("id")) }
            guard let text = q["text"] else { return .failure(.missing("text")) }
            command = .insert(id: id, text: text, position: Position(rawValue: (q["position"] ?? "end").lowercased()) ?? .end)
        case "new-group":
            guard let name = value("name") else { return .failure(.missing("name")) }
            command = .newGroup(name: name, parent: value("parent"))
        case "open":
            guard let id = value("id") else { return .failure(.missing("id")) }
            command = .open(id: id)
        case "search":
            command = .search(query: q["query"] ?? "")
        case "open-all":
            command = .openList(.all)
        case "open-recent":
            command = .openList(.recent)
        case "open-favorites":
            command = .openList(.favorites)
        case "open-last":
            command = .openLast
        case "get-version":
            command = .getVersion
        default:
            return .failure(.unknownAction(action))
        }
        let cb = callbacks(of: url)
        return .success(Request(command: command, success: cb.success, error: cb.error, cancel: cb.cancel))
    }

    /// 三个回调地址（解析不了的链接也要能回 x-error，所以单独取）。
    public static func callbacks(of url: URL) -> (success: URL?, error: URL?, cancel: URL?) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func link(_ k: String) -> URL? { items.last { $0.name == k }?.value.flatMap { $0.isEmpty ? nil : URL(string: $0) } }
        return (link("x-success"), link("x-error"), link("x-cancel"))
    }

    /// 回调：在 x-success / x-error 后面接上参数。
    public static func callback(_ base: URL, _ params: [String: String]) -> URL {
        guard var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return base }
        var items = parts.queryItems ?? []
        for (k, v) in params.sorted(by: { $0.key < $1.key }) { items.append(URLQueryItem(name: k, value: v)) }
        parts.queryItems = items
        return parts.url ?? base
    }

    /// 相对文稿库的路径 → 文件位置（文稿补上 .md）。跑出文稿库的（../）、隐藏的（废纸篓 .folio-trash、.folio.json）不认。
    public static func resolve(_ id: String, in root: URL, sheet: Bool) -> URL? {
        let trimmed = id.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !trimmed.isEmpty || !sheet else { return nil }
        let parts = trimmed.split(separator: "/").map(String.init)
        guard !parts.contains(where: { $0.hasPrefix(".") }) else { return nil }
        var url = root
        for p in parts { url.appendPathComponent(p) }
        if sheet, url.pathExtension.lowercased() != "md", url.pathExtension.lowercased() != "txt" { url.appendPathExtension("md") }
        return url
    }

    /// 文件位置 → 相对文稿库的路径（给 x-success 的 targetId）。
    public static func identifier(of url: URL, in root: URL) -> String {
        let base = root.standardizedFileURL.pathComponents
        let parts = url.standardizedFileURL.pathComponents
        return parts.starts(with: base) ? parts.dropFirst(base.count).joined(separator: "/") : url.lastPathComponent
    }

    /// 往一篇里加字：开头或末尾，各自另起一行。
    public static func inserting(_ text: String, into existing: String, at position: Position) -> String {
        switch position {
        case .end:
            if existing.isEmpty { return text }
            return existing + (existing.hasSuffix("\n") ? "" : "\n") + text
        case .begin:
            if existing.isEmpty { return text }
            return text + (text.hasSuffix("\n") ? "" : "\n") + existing
        }
    }
}
