import Foundation

/// 关键词颜色（Ulysses §1.6）。存在文稿库根的 .folio.json 的 "keywordColors" 里。
public enum KeywordColor: String, CaseIterable, Sendable {
    case red, orange, yellow, green, teal, blue, purple, pink, gray
}

/// 关键词管理：全库改名 / 合并 / 删除 / 颜色，多篇一起加和去。只改 .folio.json，正文一个字不动。
extension LibraryStore {
    /// 全库每个关键词用了几篇（废纸篓里的不算）。
    public func keywordUsage() -> [String: Int] {
        var usage: [String: Int] = [:]
        for entry in LibraryIndex.entries(in: root) {
            for k in Set(entry.meta.keywords) { usage[k, default: 0] += 1 }
        }
        return usage
    }

    public func keywordColors() -> [String: KeywordColor] {
        let raw = readManifest(root)["keywordColors"] as? [String: String] ?? [:]
        return raw.compactMapValues(KeywordColor.init(rawValue:))
    }

    public func setKeywordColor(_ color: KeywordColor?, for keyword: String) throws {
        try editManifest(root) { m in
            var colors = m["keywordColors"] as? [String: String] ?? [:]
            colors[keyword] = color?.rawValue
            m["keywordColors"] = colors.isEmpty ? nil : colors
        }
    }

    /// 全库把 old 改成 new；new 已经有了就是合并（一篇里不会出现两次）。返回改了几篇。
    /// 颜色跟着走（new 原来没颜色时）；过滤器条件里的也一起改。
    @discardableResult
    public func renameKeyword(_ old: String, to new: String) throws -> Int {
        let new = new.trimmingCharacters(in: .whitespaces)
        guard !new.isEmpty, new != old else { return 0 }
        let changed = try rewriteKeywords { keywords in
            guard keywords.contains(old) else { return nil }
            var seen = Set<String>()
            return keywords.map { $0 == old ? new : $0 }.filter { seen.insert($0).inserted }
        }
        let colors = keywordColors()
        if let c = colors[old] {
            if colors[new] == nil { try setKeywordColor(c, for: new) }
            try setKeywordColor(nil, for: old)
        }
        for (folder, filter) in allFilters() {
            var f = filter
            f.conditions = f.conditions.map { cond in
                guard case .keywords(let match, let ks) = cond, ks.contains(old) else { return cond }
                var seen = Set<String>()
                return .keywords(match, ks.map { $0 == old ? new : $0 }.filter { seen.insert($0).inserted })
            }
            if f != filter { try saveFilter(f, in: folder) }
        }
        return changed
    }

    /// 从所有文稿上去掉这个关键词，颜色一起清。返回改了几篇。
    @discardableResult
    public func deleteKeyword(_ keyword: String) throws -> Int {
        let changed = try rewriteKeywords { keywords in
            keywords.contains(keyword) ? keywords.filter { $0 != keyword } : nil
        }
        if keywordColors()[keyword] != nil { try setKeywordColor(nil, for: keyword) }
        return changed
    }

    /// 多篇一起加关键词（已有的不重复）。
    public func addKeywords(_ keywords: [String], to urls: [URL]) throws {
        try editSheets(urls) { current in
            current + keywords.filter { !current.contains($0) }
        }
    }

    /// 多篇一起去掉关键词。
    public func removeKeywords(_ keywords: [String], from urls: [URL]) throws {
        try editSheets(urls) { current in current.filter { !keywords.contains($0) } }
    }

    // MARK: -

    /// 文稿库里所有分组（含根，不含废纸篓）。
    func allFolders() -> [URL] {
        var result: [URL] = []
        var stack = [root]
        while let folder = stack.popLast() {
            result.append(folder)
            stack.append(contentsOf: (try? LibraryScanner.contents(of: folder).folders) ?? [])
        }
        return result
    }

    /// 每个文件夹的清单里每篇的关键词过一遍 transform（返回 nil 表示这篇不改）。只写有改动的清单。
    private func rewriteKeywords(_ transform: ([String]) -> [String]?) throws -> Int {
        var count = 0
        for folder in allFolders() {
            guard var sheets = readManifest(folder)["sheets"] as? [String: Any] else { continue }
            var touched = false
            for (name, value) in sheets {
                guard var meta = value as? [String: Any],
                      let keywords = meta["keywords"] as? [String],
                      let updated = transform(keywords) else { continue }
                meta["keywords"] = updated.isEmpty ? nil : updated
                sheets[name] = meta
                touched = true
                count += 1
            }
            if touched { try editManifest(folder) { $0["sheets"] = sheets } }
        }
        return count
    }

    private func editSheets(_ urls: [URL], _ transform: @escaping ([String]) -> [String]) throws {
        let byFolder = Dictionary(grouping: urls) { $0.deletingLastPathComponent() }
        for (folder, files) in byFolder {
            try editManifest(folder) { m in
                var sheets = m["sheets"] as? [String: Any] ?? [:]
                for url in files {
                    var meta = sheets[url.lastPathComponent] as? [String: Any] ?? [:]
                    let updated = transform(meta["keywords"] as? [String] ?? [])
                    meta["keywords"] = updated.isEmpty ? nil : updated
                    sheets[url.lastPathComponent] = meta.isEmpty ? nil : meta
                }
                m["sheets"] = sheets
            }
        }
    }
}
