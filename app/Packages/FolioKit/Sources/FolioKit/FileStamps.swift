import Foundation

/// 文件的「指纹」：修改时间 + 大小 + 系统给的版本号。只看修改时间不够——改链接时保留了原来的修改时间。
/// 链接索引、搜索缓存靠它认「没变的不重读」；文件监视器靠它认「系统报了改动其实没改」
/// （自动备份时 APFS 克隆会把源文件也报一遍，Spotlight、扩展属性变化也会报）。
public struct FileStamp: Equatable, Sendable {
    var modified: Date
    var size: Int
    var generation: String?

    /// 文件不在了返回 nil。文件夹也有：里面加减了东西它的修改时间会变。
    /// URL 会缓存取过的属性，同一个 URL 再取还是旧的，所以每次先清掉。
    public init?(_ url: URL) {
        var url = url
        url.removeAllCachedResourceValues()
        guard let v = try? url.resourceValues(forKeys: Self.keys) else { return nil }
        self.init(v)
    }

    private init(_ v: URLResourceValues) {
        modified = v.contentModificationDate ?? .distantPast
        size = v.fileSize ?? 0
        generation = v.generationIdentifier.map { String(describing: $0) }
    }

    private static let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .generationIdentifierKey]

    /// 几个文件夹里所有东西的指纹，按标准化后的路径。
    /// .git、node_modules 里的不记（外部文件夹可能是别人的仓库，很大，那里的变动也不关文稿的事）。
    public static func scan(_ roots: [URL]) -> [String: FileStamp] {
        var result: [String: FileStamp] = [:]
        for root in roots {
            let base = root.standardizedFileURL
            if let s = FileStamp(base) { result[base.path] = s }
            guard let e = FileManager.default.enumerator(at: base, includingPropertiesForKeys: Array(keys)) else { continue }
            for case let url as URL in e {
                let name = url.lastPathComponent
                if name == ".git" || name == "node_modules" {
                    e.skipDescendants()
                    continue
                }
                // 枚举时已经顺带取好了，刚取的不会旧
                if let v = try? url.resourceValues(forKeys: keys) { result[url.standardizedFileURL.path] = FileStamp(v) }
            }
        }
        return result
    }
}
