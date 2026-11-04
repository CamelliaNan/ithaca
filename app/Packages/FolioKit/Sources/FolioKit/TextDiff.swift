import Foundation

/// 两份文字哪里不一样：从头、从尾各自对齐，中间剩下的就是改了的那段。
/// 同一篇开在两个编辑器里，一边存了，另一边只换这一段（长文整篇换要重排很久，光标和滚动位置也会跳）。
public enum TextDiff {
    public struct Change: Equatable, Sendable {
        /// 旧文字里要换掉的范围
        public var range: NSRange
        /// 换成什么
        public var replacement: String
    }

    /// 一样就是 nil。边界不落在一个字的中间（表情、带声调的组合字不拆开）。
    public static func change(from old: String, to new: String) -> Change? {
        guard old != new else { return nil }
        let a = old as NSString, b = new as NSString
        let la = a.length, lb = b.length
        let limit = min(la, lb)
        var prefix = 0
        while prefix < limit, a.character(at: prefix) == b.character(at: prefix) { prefix += 1 }
        var suffix = 0
        while suffix < limit - prefix, a.character(at: la - 1 - suffix) == b.character(at: lb - 1 - suffix) { suffix += 1 }
        // 往外扩到整字：开头退到这个字的起点，结尾进到这个字的终点（两边都看，直到都不落在字中间）
        var moved = true
        while moved {
            moved = false
            for (s, length) in [(a, la), (b, lb)] {
                if prefix > 0, prefix < length {
                    let start = s.rangeOfComposedCharacterSequence(at: prefix).location
                    if start < prefix { prefix = start; moved = true }
                }
                let end = length - suffix
                if suffix > 0, end > 0, end < length {
                    let r = s.rangeOfComposedCharacterSequence(at: end)
                    if r.location < end { suffix -= NSMaxRange(r) - end; moved = true }
                }
            }
        }
        suffix = max(0, min(suffix, min(la, lb) - prefix))
        return Change(range: NSRange(location: prefix, length: la - suffix - prefix),
                      replacement: b.substring(with: NSRange(location: prefix, length: lb - suffix - prefix)))
    }

    /// 换完以后光标该在哪：在改动前面的不动，在后面的跟着挪，在改动里面的放到改动末尾。
    public static func adjust(_ selection: NSRange, for change: Change) -> NSRange {
        let delta = (change.replacement as NSString).length - change.range.length
        let end = NSMaxRange(change.range)
        func move(_ loc: Int) -> Int {
            if loc <= change.range.location { return loc }
            if loc >= end { return loc + delta }
            return change.range.location + (change.replacement as NSString).length
        }
        let start = move(selection.location)
        let stop = move(NSMaxRange(selection))
        return NSRange(location: start, length: max(0, stop - start))
    }
}

/// 文稿 / 分组搬了家（改名、移到别的组、组改名）：开着它的地方跟着换路径。
public enum SheetMoves {
    /// url 是 old 本身或在 old 下面：换成 new 下面对应的；否则原样。
    public static func remap(_ url: URL, from old: URL, to new: URL) -> URL {
        let path = url.standardizedFileURL.path
        let base = old.standardizedFileURL.path
        if path == base { return new }
        guard path.hasPrefix(base + "/") else { return url }
        let rest = String(path.dropFirst(base.count + 1))
        return new.appendingPathComponent(rest, isDirectory: url.hasDirectoryPath)
    }
}
