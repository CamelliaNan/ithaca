import Foundation

/// 一篇文稿的统计，口径对齐 Ulysses：
/// - 字符：去掉标记（块标记、加粗斜体等符号、链接只算显示的文字、注释整段不算）后的字，不算换行。
///   拿 Ulysses 截图里的一篇实测，和它显示的 2,169 一字不差。
/// - 字：每个汉字（含日文假名、韩文）算一个，英文 / 数字按词算。同一篇 Ulysses 显示 1,756，这里算出 1,752，
///   差的 4 个应该是它对某些英文 / 数字的切法不同，没公开，先这样。
/// - 阅读时间：字数 ÷ 每秒字数（慢 3 / 中 4 / 快 5 / 朗读 2），和 Ulysses 一样。
/// - 标准页：每行 60 字、每页 30 行。
public struct TextStatistics: Equatable, Sendable {
    public var characters = 0
    public var charactersWithoutSpaces = 0
    public var words = 0
    public var sentences = 0
    public var paragraphs = 0
    public var lines = 0

    public static let charactersPerLine = 60
    public static let linesPerPage = 30

    public var pages: Int { lines == 0 ? 0 : (lines + Self.linesPerPage - 1) / Self.linesPerPage }

    public enum ReadingSpeed: Double, Sendable, CaseIterable {
        case slow = 3, medium = 4, fast = 5, aloud = 2
    }

    /// 阅读时间（秒）。
    public func readingTime(_ speed: ReadingSpeed) -> Int {
        Int((Double(words) / speed.rawValue).rounded())
    }

    public init(markdown: String) {
        for line in Self.plainLines(markdown) {
            let n = line.count
            characters += n
            guard line.contains(where: { !$0.isWhitespace }) else { continue }
            paragraphs += 1
            lines += max(1, (n + Self.charactersPerLine - 1) / Self.charactersPerLine)
            charactersWithoutSpaces += line.filter { !$0.isWhitespace }.count
            words += Self.countWords(line)
            sentences += Self.countSentences(line)
        }
    }

    // MARK: - 目标

    public enum GoalState: Sendable { case inProgress, reached, exceeded }

    public func value(of metric: SheetGoal.Metric) -> Int {
        switch metric {
        case .characters: characters
        case .charactersWithoutSpaces: charactersWithoutSpaces
        case .words: words
        case .sentences: sentences
        case .paragraphs: paragraphs
        case .lines: lines
        case .pages: pages
        case .readingTime: readingTime(.medium)
        }
    }

    public func progress(toward goal: SheetGoal) -> Double {
        goal.target == 0 ? 0 : Double(value(of: goal.metric)) / Double(goal.target)
    }

    /// 至少：够了就达成；至多：超了就是超出；约：差 10% 以内算达成，多出 10% 算超出。
    public func goalState(_ goal: SheetGoal) -> GoalState {
        let p = progress(toward: goal)
        switch goal.kind {
        case .atLeast: return p >= 1 ? .reached : .inProgress
        case .atMost: return p > 1 ? .exceeded : .inProgress
        case .about: return p > 1.1 ? .exceeded : p >= 0.9 ? .reached : .inProgress
        }
    }

    // MARK: - 去标记

    /// 每行去掉标记后的文字（代码块里的照留，围栏行、注释不算）。
    static func plainLines(_ markdown: String) -> [String] {
        var inCode = false
        var result: [String] = []
        for raw in markdown.components(separatedBy: "\n") {
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            let m = MarkupParser.parse(line: line, inCodeBlock: inCode)
            if m.block == .codeFence { inCode.toggle(); continue }
            if m.block == .code { result.append(line); continue }
            if m.block == .comment { continue }
            if m.block == .table {
                if !MarkupParser.isTableSeparator(line) { result.append(SheetPreview.plain(line)) }
                continue
            }
            if m.block == .divider {
                // Ulysses 的分隔线要 4 个以上（----），更短的 --- 在它那里是普通文字、算字符；对齐它
                let mark = line.trimmingCharacters(in: .whitespaces)
                if mark.count < 4 { result.append(mark) }
                continue
            }
            var remove = m.marker.map { [$0] } ?? []
            for span in m.inlines {
                // 批注、脚注引用（[^1]）、公式整个不算字
                remove += [.comment, .footnoteRef, .math, .displayMath].contains(span.kind) ? [span.range] : span.markup
            }
            let s = NSMutableString(string: line)
            for r in remove.sorted(by: { $0.location > $1.location }) where NSMaxRange(r) <= s.length {
                s.deleteCharacters(in: r)
            }
            result.append(s as String)
        }
        return result
    }

    static let wordPattern = try! NSRegularExpression(
        pattern: #"[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}]|[\p{L}\p{N}]+"#
    )
    static let sentencePattern = try! NSRegularExpression(pattern: #"[。！？!?…]+|\.(?=\s|$)"#)

    static func countWords(_ line: String) -> Int {
        wordPattern.numberOfMatches(in: line, range: NSRange(line.startIndex..., in: line))
    }

    /// 句末标点切开后有字的段数。英文句点只在后面是空白或行尾时算句末（5.1 不算）。
    static func countSentences(_ line: String) -> Int {
        let ns = line as NSString
        var count = 0
        var start = 0
        let ends = sentencePattern.matches(in: line, range: NSRange(location: 0, length: ns.length)).map(\.range)
        for r in ends + [NSRange(location: ns.length, length: 0)] {
            let piece = ns.substring(with: NSRange(location: start, length: r.location - start))
            if piece.contains(where: { $0.isLetter || $0.isNumber }) { count += 1 }
            start = NSMaxRange(r)
        }
        return count
    }
}
