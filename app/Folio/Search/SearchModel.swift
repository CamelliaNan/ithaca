import FolioKit
import Foundation
import Observation

/// 搜索：后台跑，新查询作废旧查询；全文按修改时间缓存，没改的不重读。
@MainActor
@Observable
final class SearchModel {
    var query = "" {
        didSet { if query != oldValue { run() } }
    }
    var hits: [SearchHit] = []
    var isSearching = false
    /// 在哪些文稿里搜（快速打开 = 整库；组内过滤 = 当前列表）。在后台调用、只算一次：扫整库不能卡主线程（会丢按键）。
    var scope: @Sendable () -> [URL] = { [] } {
        didSet { scopeURLs = nil }
    }
    private var scopeURLs: [URL]?

    private var task: Task<Void, Never>?
    private nonisolated static var cache: ContentCache { .shared }

    func run() {
        task?.cancel()
        let q = query
        guard !LibrarySearch.terms(q).isEmpty else { hits = []; isSearching = false; return }
        isSearching = true
        let known = scopeURLs
        let scope = self.scope
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))  // 打字时别每个字都搜
            guard !Task.isCancelled else { return }
            let urls = if let known { known } else { await Task.detached(priority: .userInitiated) { scope() }.value }
            self?.scopeURLs = urls
            let results = await Task.detached(priority: .userInitiated) {
                LibrarySearch.search(q, in: urls, content: { Self.cache.text(of: $0) }, isCancelled: { Task.isCancelled })
            }.value
            guard !Task.isCancelled else { return }
            self?.hits = results
            self?.isSearching = false
        }
    }
}

/// 全文缓存（线程安全），按文件指纹失效（改链接时保留了修改时间，只看修改时间会拿到旧的）。
final class ContentCache: @unchecked Sendable {
    /// 搜索和过滤器共用一份。
    static let shared = ContentCache()
    private var store: [URL: (FileStamp, String)] = [:]
    private let lock = NSLock()

    func text(of url: URL) -> String? {
        guard let stamp = FileStamp(url) else { return nil }
        lock.lock()
        if let (t, s) = store[url], t == stamp { lock.unlock(); return s }
        lock.unlock()
        guard let s = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        lock.lock()
        store[url] = (stamp, s)
        lock.unlock()
        return s
    }

    func invalidate(_ urls: [URL]) {
        lock.lock()
        for u in urls { store[u] = nil }
        lock.unlock()
    }
}
