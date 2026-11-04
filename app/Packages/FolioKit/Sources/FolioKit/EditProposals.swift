import Foundation

/// AI 的改法（AI 协作设计稿第一段）：AI 永远不直接动正文，只能交一组「原文 → 新文」对。
/// 原文必须逐字抄自当前篇；Folio 在正文里找到它再换，找不到 / 找到不止一处 / 和别的改法重叠 / 超出选区，这条就作废，绝不猜。
/// API 面板、MCP 工具、外部的 AI 助手交来的都是这个格式。
public struct EditProposal: Equatable, Sendable, Codable {
    /// 要换掉的原文（逐字）。整篇重写就是全文；文稿还是空的时候可以是空串
    public var original: String
    /// 换成什么
    public var replacement: String
    /// 一句理由（可选，显示在对话流里）
    public var note: String?

    public init(original: String, replacement: String, note: String? = nil) {
        self.original = original
        self.replacement = replacement
        self.note = note
    }
}

public enum EditProposals {
    /// 一条改法为什么作废
    public enum Failure: Equatable, Sendable {
        /// 正文里没有这段原文（空白、引号归一后也没有）
        case notFound
        /// 正文里不止一处
        case ambiguous
        /// 在正文里有，但不在选中的那段里
        case outsideSelection
        /// 和前面一条改法重叠
        case overlapping
        /// 原文是空的（文稿不空时不知道该放哪）
        case empty

        public var description: String {
            switch self {
            case .notFound: "原文没对上"
            case .ambiguous: "原文在正文里不止一处"
            case .outsideSelection: "原文不在选中的那段里"
            case .overlapping: "和前一条改法重叠"
            case .empty: "没说要换哪段"
            }
        }
    }

    /// 对上了的一条
    public struct Match: Equatable, Sendable {
        /// 第几条改法（从 0 起）
        public var index: Int
        /// 在原正文里的范围（UTF-16）
        public var range: NSRange
        public var replacement: String
    }

    /// 没对上的一条
    public struct Rejection: Equatable, Sendable {
        public var index: Int
        public var reason: Failure
    }

    /// 定位的结果
    public struct Resolution: Equatable, Sendable {
        /// 对上了的，按在正文里的位置从前到后
        public var matches: [Match]
        /// 作废的，按改法顺序
        public var rejections: [Rejection]

        public var isEmpty: Bool { matches.isEmpty }

        /// 交给文字视图逐条改的：从后往前（后面的先改，前面的位置才不会漂）；每条改完选中换上去的那段
        public var edits: [TextEdit] {
            matches.reversed().map { m in
                TextEdit(range: m.range, replacement: m.replacement, selection: NSRange(location: m.range.location, length: (m.replacement as NSString).length))
            }
        }
    }

    /// 在正文里给每条改法定位。selection 给了（且不是空选区）就只在选区里找。
    public static func resolve(_ proposals: [EditProposal], in text: String, selection: NSRange? = nil) -> Resolution {
        let ns = text as NSString
        let scope: NSRange? = selection.flatMap { $0.length > 0 && NSMaxRange($0) <= ns.length ? $0 : nil }
        var matches: [Match] = []
        var rejections: [Rejection] = []
        for (i, p) in proposals.enumerated() {
            switch locate(p.original, in: ns, scope: scope) {
            case .failure(let reason):
                rejections.append(Rejection(index: i, reason: reason))
            case .success(let range):
                if matches.contains(where: { NSIntersectionRange($0.range, range).length > 0 || ($0.range.length == 0 && $0.range.location == range.location) || (range.length == 0 && NSLocationInRange(range.location, $0.range)) }) {
                    rejections.append(Rejection(index: i, reason: .overlapping))
                } else {
                    matches.append(Match(index: i, range: range, replacement: p.replacement))
                }
            }
        }
        matches.sort { $0.range.location < $1.range.location }
        return Resolution(matches: matches, rejections: rejections)
    }

    /// 应用的结果
    public struct Applied: Equatable, Sendable {
        public var text: String
        /// 换上去的那几段在新正文里的范围，按位置从前到后（淡色底画这些）
        public var changedRanges: [NSRange]
    }

    /// 把对上了的全部换掉（直接改模式；没开着的篇改文件也用它）。
    public static func apply(_ resolution: Resolution, to text: String) -> Applied {
        let m = NSMutableString(string: text)
        var changed: [NSRange] = []
        var shift = 0
        for match in resolution.matches {
            let newLength = (match.replacement as NSString).length
            changed.append(NSRange(location: match.range.location + shift, length: newLength))
            shift += newLength - match.range.length
        }
        for match in resolution.matches.reversed() {
            m.replaceCharacters(in: match.range, with: match.replacement)
        }
        return Applied(text: m as String, changedRanges: changed)
    }

    // MARK: - 定位

    private enum Located {
        case success(NSRange)
        case failure(Failure)
    }

    private static func locate(_ original: String, in ns: NSString, scope: NSRange?) -> Located {
        if original.isEmpty {
            return ns.length == 0 ? .success(NSRange(location: 0, length: 0)) : .failure(.empty)
        }
        let whole = NSRange(location: 0, length: ns.length)
        // 先在选区里找；选区里没有再看整篇，有的话是「不在选区里」
        if let scope {
            switch find(original, in: ns, within: scope) {
            case .success(let r): return .success(r)
            case .failure(.notFound):
                if case .success = find(original, in: ns, within: whole) { return .failure(.outsideSelection) }
                return .failure(.notFound)
            case .failure(let f): return .failure(f)
            }
        }
        return find(original, in: ns, within: whole)
    }

    /// 逐字找；没有就把空白、引号归一后再找。要正好一处，且边界不落在一个字中间。
    private static func find(_ original: String, in ns: NSString, within scope: NSRange) -> Located {
        let exact = occurrences(of: original as NSString, in: ns, within: scope)
        if exact.count == 1 { return aligned(exact[0], in: ns) }
        if exact.count > 1 { return .failure(.ambiguous) }

        let normalizedScope = Normalized(ns.substring(with: scope))
        let needle = Normalized(original).text
        guard !needle.isEmpty else { return .failure(.notFound) }
        let loose = occurrences(of: needle as NSString, in: normalizedScope.text as NSString, within: NSRange(location: 0, length: (normalizedScope.text as NSString).length))
        if loose.count > 1 { return .failure(.ambiguous) }
        guard let r = loose.first, let back = normalizedScope.originalRange(of: r) else { return .failure(.notFound) }
        return aligned(NSRange(location: scope.location + back.location, length: back.length), in: ns)
    }

    private static func occurrences(of needle: NSString, in ns: NSString, within scope: NSRange) -> [NSRange] {
        var found: [NSRange] = []
        var search = scope
        while search.length > 0 {
            let r = ns.range(of: needle as String, options: [.literal], range: search)
            guard r.location != NSNotFound else { break }
            found.append(r)
            if found.count > 1 { break }
            let next = r.location + max(r.length, 1)
            search = NSRange(location: next, length: NSMaxRange(scope) - next)
        }
        return found
    }

    /// 边界落在表情 / 组合字中间的不算对上
    private static func aligned(_ r: NSRange, in ns: NSString) -> Located {
        guard r.length > 0 else { return .success(r) }
        let composed = ns.rangeOfComposedCharacterSequences(for: r)
        return composed == r ? .success(r) : .failure(.notFound)
    }

    /// 空白连成一个空格、弯引号变直引号，并记住每个归一后的字在原文里的范围
    private struct Normalized {
        var text: String
        /// 归一后第 i 个 UTF-16 单元 → 原文里的范围
        private var spans: [NSRange]

        init(_ s: String) {
            let ns = s as NSString
            var out = ""
            var spans: [NSRange] = []
            var i = 0
            var pendingSpace: NSRange?
            let whitespace = CharacterSet.whitespacesAndNewlines
            while i < ns.length {
                let r = ns.rangeOfComposedCharacterSequence(at: i)
                let piece = ns.substring(with: r)
                if piece.unicodeScalars.allSatisfy({ whitespace.contains($0) }) {
                    pendingSpace = pendingSpace.map { NSUnionRange($0, r) } ?? r
                } else {
                    if let sp = pendingSpace {
                        if !out.isEmpty { out += " "; spans.append(sp) }
                        pendingSpace = nil
                    }
                    let mapped: String
                    switch piece {
                    case "\u{201C}", "\u{201D}", "\u{201E}", "\u{201F}", "\u{301D}", "\u{301E}": mapped = "\""
                    case "\u{2018}", "\u{2019}", "\u{201A}", "\u{201B}": mapped = "'"
                    default: mapped = piece
                    }
                    let units = (mapped as NSString).length
                    out += mapped
                    spans.append(contentsOf: Array(repeating: r, count: units))
                }
                i = NSMaxRange(r)
            }
            text = out
            self.spans = spans
        }

        func originalRange(of r: NSRange) -> NSRange? {
            guard r.length > 0, NSMaxRange(r) <= spans.count else { return nil }
            let first = spans[r.location], last = spans[NSMaxRange(r) - 1]
            return NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        }
    }

    // MARK: - 不支持工具调用的模型：固定格式的代码块

    /// 从回话里解析 ```edits 代码块（JSON 数组，每项 original / replacement / note）。没有就是空。
    public static func parse(fencedIn reply: String) -> [EditProposal] {
        var result: [EditProposal] = []
        let ns = reply as NSString
        var search = NSRange(location: 0, length: ns.length)
        let decoder = JSONDecoder()
        while true {
            let open = ns.range(of: "```edits", options: [], range: search)
            guard open.location != NSNotFound else { break }
            let bodyStart = NSMaxRange(open)
            let close = ns.range(of: "```", options: [], range: NSRange(location: bodyStart, length: ns.length - bodyStart))
            guard close.location != NSNotFound else { break }
            let body = ns.substring(with: NSRange(location: bodyStart, length: close.location - bodyStart))
            if let data = body.data(using: .utf8), let items = try? decoder.decode([EditProposal].self, from: data) {
                result += items
            }
            let next = NSMaxRange(close)
            search = NSRange(location: next, length: ns.length - next)
        }
        return result
    }
}
