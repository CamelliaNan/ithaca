import Foundation

/// 过滤器（Ulysses 的智能过滤器，§1.4）：按条件自动列出文稿，只看它所在的组和下面的子分组。
/// 存在那个组的 .folio.json 的 "filters" 里。
public struct SheetFilter: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    /// 全部条件都满足（否则任一满足就行）。
    public var matchAll: Bool
    public var conditions: [Condition]

    public enum TextOp: String, CaseIterable, Sendable { case contains, doesNotContain }
    public enum TextScope: String, CaseIterable, Sendable { case fullText, title }
    public enum KeywordMatch: String, CaseIterable, Sendable { case any, all, none }
    public enum DateField: String, CaseIterable, Sendable { case created, modified }

    public enum DateRange: Hashable, Sendable {
        /// 最近 n 天（含今天）。
        case lastDays(Int)
        /// 从哪天到哪天（含两头）。
        case between(Date, Date)
    }

    public enum Condition: Hashable, Sendable {
        case text(TextOp, String, TextScope)
        case keywords(KeywordMatch, [String])
        case date(DateField, DateRange)
    }

    public init(id: String = UUID().uuidString, name: String, matchAll: Bool = true, conditions: [Condition]) {
        self.id = id
        self.name = name
        self.matchAll = matchAll
        self.conditions = conditions
    }

    // MARK: 判断

    /// text 只在有文字条件时才读，而且一篇只读一次。
    public func matches(_ entry: SheetEntry, text: () -> String?, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard !conditions.isEmpty else { return true }
        var cached: String??
        func body() -> String {
            if cached == nil { cached = .some(text()) }
            return (cached ?? nil) ?? ""
        }
        func check(_ cond: Condition) -> Bool {
            switch cond {
            case .text(let op, let needle, let scope):
                guard !needle.isEmpty else { return true }
                let haystack = scope == .title ? SheetPreview(text: String(body().prefix(2000))).title : body()
                let found = haystack.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
                return op == .contains ? found : !found
            case .keywords(let match, let ks):
                let have = Set(entry.meta.keywords)
                switch match {
                case .any: return ks.isEmpty || ks.contains(where: have.contains)
                case .all: return ks.allSatisfy(have.contains)
                case .none: return !ks.contains(where: have.contains)
                }
            case .date(let field, let range):
                let date = field == .created ? entry.created : entry.modified
                switch range {
                case .lastDays(let n):
                    guard let start = calendar.date(byAdding: .day, value: -(max(n, 1) - 1), to: calendar.startOfDay(for: now)) else { return false }
                    return date >= start
                case .between(let from, let to):
                    let start = calendar.startOfDay(for: min(from, to))
                    guard let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: max(from, to))) else { return false }
                    return date >= start && date < end
                }
            }
        }
        for cond in conditions {
            let ok = check(cond)
            if matchAll && !ok { return false }
            if !matchAll && ok { return true }
        }
        return matchAll
    }

    // MARK: 存取

    public func dictionary(calendar: Calendar = .current) -> [String: Any] {
        let conds: [[String: Any]] = conditions.map { cond in
            switch cond {
            case .text(let op, let value, let scope):
                return ["type": "text", "op": op.rawValue, "value": value, "scope": scope.rawValue]
            case .keywords(let match, let values):
                return ["type": "keywords", "match": match.rawValue, "values": values]
            case .date(let field, .lastDays(let n)):
                return ["type": "date", "field": field.rawValue, "lastDays": n]
            case .date(let field, .between(let from, let to)):
                return ["type": "date", "field": field.rawValue,
                        "from": Day.key(from, calendar: calendar), "to": Day.key(to, calendar: calendar)]
            }
        }
        return ["id": id, "name": name, "match": matchAll ? "all" : "any", "conditions": conds]
    }

    public init?(_ dict: [String: Any], calendar: Calendar = .current) {
        guard let id = dict["id"] as? String, let name = dict["name"] as? String else { return nil }
        self.id = id
        self.name = name
        matchAll = (dict["match"] as? String) != "any"
        conditions = (dict["conditions"] as? [[String: Any]] ?? []).compactMap { c -> Condition? in
            switch c["type"] as? String {
            case "text":
                guard let op = (c["op"] as? String).flatMap(TextOp.init), let v = c["value"] as? String else { return nil }
                return .text(op, v, (c["scope"] as? String).flatMap(TextScope.init) ?? .fullText)
            case "keywords":
                guard let m = (c["match"] as? String).flatMap(KeywordMatch.init) else { return nil }
                return .keywords(m, c["values"] as? [String] ?? [])
            case "date":
                guard let f = (c["field"] as? String).flatMap(DateField.init) else { return nil }
                if let n = c["lastDays"] as? Int { return .date(f, .lastDays(n)) }
                guard let from = (c["from"] as? String).flatMap({ Day.date($0, calendar: calendar) }),
                      let to = (c["to"] as? String).flatMap({ Day.date($0, calendar: calendar) }) else { return nil }
                return .date(f, .between(from, to))
            default:
                return nil
            }
        }
    }
}

public enum FilterRunner {
    /// 组里（含子分组）符合条件的文稿，新改的在前。
    public static func run(_ filter: SheetFilter, under folder: URL, now: Date = Date(), calendar: Calendar = .current,
                           text: (URL) -> String?) -> [SheetEntry] {
        LibraryIndex.entries(in: folder).filter { e in
            filter.matches(e, text: { text(e.url) }, now: now, calendar: calendar)
        }
    }
}

extension LibraryStore {
    public func filters(in folder: URL) -> [SheetFilter] {
        (readManifest(folder)["filters"] as? [[String: Any]] ?? []).compactMap { SheetFilter($0) }
    }

    /// 新建或改（按 id）。
    public func saveFilter(_ filter: SheetFilter, in folder: URL) throws {
        try editManifest(folder) { m in
            var list = m["filters"] as? [[String: Any]] ?? []
            if let i = list.firstIndex(where: { $0["id"] as? String == filter.id }) {
                list[i] = filter.dictionary()
            } else {
                list.append(filter.dictionary())
            }
            m["filters"] = list
        }
    }

    public func deleteFilter(id: String, in folder: URL) throws {
        try editManifest(folder) { m in
            let list = (m["filters"] as? [[String: Any]] ?? []).filter { $0["id"] as? String != id }
            m["filters"] = list.isEmpty ? nil : list
        }
    }

    /// 全库所有过滤器和它所在的组。
    public func allFilters() -> [(folder: URL, filter: SheetFilter)] {
        allFolders().flatMap { folder in filters(in: folder).map { (folder, $0) } }
    }
}
