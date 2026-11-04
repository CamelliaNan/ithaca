import Foundation

/// 右侧栏「大纲」和「链接」：从整篇里摘出标题和链接，带位置（点了跳过去）。
public struct DocumentOutline: Equatable, Sendable {
    public struct Heading: Equatable, Sendable, Identifiable {
        public var level: Int
        public var title: String
        /// 这一行在整篇里的位置（UTF-16）。
        public var range: NSRange
        public var id: Int { range.location }
    }

    public struct Link: Equatable, Sendable, Identifiable {
        public var text: String
        public var url: String
        public var range: NSRange
        public var id: Int { range.location }
    }

    public var headings: [Heading] = []
    public var links: [Link] = []

    public init(markdown: String) {
        var lineStart = 0
        var inCode = false
        for raw in markdown.components(separatedBy: "\n") {
            let length = (raw as NSString).length
            let m = MarkupParser.parse(line: raw, inCodeBlock: inCode)
            if m.block == .codeFence { inCode.toggle() }
            if case .heading(let level) = m.block {
                headings.append(Heading(level: level, title: SheetPreview.plain(raw),
                                        range: NSRange(location: lineStart, length: length)))
            }
            lineStart += length + 1
        }
        links = SheetLinks.occurrences(in: markdown).filter { !$0.isImage }
            .map { Link(text: $0.label, url: $0.destination, range: $0.range) }
    }
}
