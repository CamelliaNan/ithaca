#if os(macOS)
import AppKit
#endif
import FolioKit
import Foundation
import Observation

/// 一篇打开着的文稿的「旁边的东西」：统计、大纲、选区统计、要跳去的位置。编辑器写，计数器和 Dashboard 读。
@MainActor
@Observable
final class EditorState {
    var stats = TextStatistics(markdown: "")
    var outline = DocumentOutline(markdown: "")
    /// 选中了文字时，选中部分的统计（Ulysses 用蓝色单独显示）。
    var selectionStats: TextStatistics?
    /// 当前选区（没选就是光标位置、长度 0）。AI 面板「只改选区」、选区浮条用。
    var selection = NSRange(location: 0, length: 0)
    /// 选区第一行在编辑器视图里的位置（左上角原点；Mac 选区浮条挂在它上面）。没选就是 nil。
    var selectionRect: CGRect?
    /// 手机文字菜单「AI…」：打开面板（带着选区）
    @ObservationIgnored var requestAI: (() -> Void)?
    /// 点大纲 / 链接后要跳去的位置，编辑器跳完清掉。
    var pendingJump: NSRange?
    /// 要选中的一段（跳过去并选上；AI 自测脚本、以后「定位到这条改法」用）
    var pendingSelect: NSRange?
    /// 这次跳转把那一行放到屏幕顶上（在一串里点开某一篇时，从它的开头读起）。
    var jumpToTop = false
    /// 别处改了这篇：编辑器在没有未存改动时换成这份（换完清掉）。
    var replacementText: String?
    /// 要在编辑器里做的一次修改（插链接、修好断了的链接）：走文字视图，能撤销。做完清掉。
    var pendingEdit: TextEdit?

    // MARK: AI 改文（AI 协作设计稿第一段）

    /// AI 的一批改法：编辑器在一个撤销组里逐条做（⌘Z 一下全回），做完把淡底换成这批换上去的那几段。做完清掉。
    var pendingBatch: AIEditBatch?
    /// AI 改过、作者还没碰过的地方（当前文字里的范围）：画淡底。作者在那处打字就去掉；不写进文件，这篇关掉就没了。
    var aiTint: [NSRange] = []

    /// 加一就让编辑器撤销一步（AI 面板「撤销这次」：一批改法是一个撤销组）
    var undoRequest = 0

    /// 文字改了（作者打字、撤销、别处的改动换进来）：淡底跟着挪，被改到的那段去掉。editedRange 是改完后新文字里的范围。
    func textEdited(_ editedRange: NSRange, delta: Int) {
        guard !aiTint.isEmpty else { return }
        let oldStart = editedRange.location
        let oldEnd = editedRange.location + editedRange.length - delta
        aiTint = aiTint.compactMap { t in
            if NSMaxRange(t) <= oldStart { return t }
            if t.location >= oldEnd { return NSRange(location: t.location + delta, length: t.length) }
            return nil
        }
    }

    // MARK: 两个编辑器 / 几个窗口

    /// 这个编辑器开着哪几篇。
    var urls: [URL] = []
    /// 光标所在的那篇。
    var currentURL: URL? { urls.indices.contains(currentSegment) ? urls[currentSegment] : urls.first }
    /// 别处（另一个编辑器、另一个窗口）存了其中一篇：编辑器页面设，这边没改过那篇就马上换成新的。
    @ObservationIgnored var receiveSave: ((URL, String) -> Void)?
    /// 编辑器给的：换成这份全文（只换改了的那段，光标跟着挪；不算这边的编辑、不存盘）。
    @ObservationIgnored var applyReplacement: ((String) -> Void)?
    /// 编辑器给的：正在用输入法拼字（这时不换内容，拼完再换）。
    @ObservationIgnored var isComposing: () -> Bool = { false }
    /// 文字视图成了焦点（第二编辑器：它成了活动的那个）。编辑器页面设。
    @ObservationIgnored var onFocus: (() -> Void)?
    /// 编辑器给的：把光标放进来。
    @ObservationIgnored var focus: (() -> Void)?
    /// 光标在里面、键盘弹着（手机顶栏据此显示「完成」）。文字视图设。
    var isEditing = false
    /// 编辑器给的：收起键盘（手机顶栏的「完成」）。
    @ObservationIgnored var endEditing: (() -> Void)?
    /// 建好后要不要抢焦点（第二编辑器里不活动的那个不抢）。
    @ObservationIgnored var takesFocus = true
    #if os(macOS)
    /// 按着 ⌥ 滚动：编辑器页面设，另一个编辑器跟着滚。
    @ObservationIgnored var onOptionScroll: ((NSEvent) -> Void)?
    /// 编辑器给的：跟着另一个编辑器滚这一下。
    @ObservationIgnored var followScroll: ((NSEvent) -> Void)?
    #endif

    // MARK: 链接

    /// 正在加 / 改的链接（⌘K、工具条的链接按钮）：弹出选文稿的面板。
    var linkDraft: LinkDraft?
    /// 跟着链接走（⌘ 点击、右键「打开链接」、Dashboard）：给链接的目标和它在文字里的位置。编辑器页面设。
    @ObservationIgnored var followLink: ((_ destination: String, _ location: Int) -> Void)?
    /// ⌥⌘ 点击：在另一个编辑器里打开（第二编辑器没开就开出来）。
    @ObservationIgnored var followLinkElsewhere: ((_ destination: String, _ location: Int) -> Void)?

    /// 光标处（或选区）要加 / 改链接：光标在已有的链接里就改它，不然把选中的字变成链接。
    func requestLink(text: String, selection: NSRange) {
        if let o = SheetLinks.occurrence(at: selection.location, in: text),
           selection.location > o.range.location, NSMaxRange(selection) <= NSMaxRange(o.range) {
            linkDraft = LinkDraft(range: o.range, label: o.label, existing: o.destination, source: sheetAt?(o.range.location))
        } else {
            let label = (text as NSString).substring(with: selection)
            linkDraft = LinkDraft(range: selection, label: label.contains("\n") ? "" : label, existing: nil, source: sheetAt?(selection.location))
        }
    }

    // MARK: 脚注

    /// 正在加 / 改的脚注：弹框。
    var footnoteDraft: FootnoteDraft?

    /// 光标在脚注引用上就改它，不然在光标处加一条新的（编号接着这一篇往下）。
    func requestFootnote(text: String, selection: NSRange) {
        let segment = CompositeText.segmentRange(at: selection.location, in: text)
        if let r = Footnotes.reference(at: selection.location, in: text) {
            footnoteDraft = FootnoteDraft(label: r.label, reference: r.range, note: Footnotes.noteText(r.label, in: text, segment: segment),
                                          location: NSMaxRange(r.range))
        } else {
            footnoteDraft = FootnoteDraft(label: Footnotes.nextLabel(in: text, segment: segment), reference: nil, note: "",
                                          location: NSMaxRange(selection))
        }
    }

    // MARK: 几篇连着显示

    /// 编辑器里是几篇连着的（黏着的一串、多选的几篇）。
    var isComposite = false
    /// 每篇从哪开始（拼好的文字里的位置）。
    private(set) var segmentStarts: [Int] = [0]
    /// 每篇自己的统计（单篇目标用这篇的）。
    private(set) var segmentStats: [TextStatistics] = []
    /// 光标在第几篇。
    private(set) var currentSegment = 0
    /// 光标位置：动得很勤，不让界面跟着刷新，只在换了一篇时更新 currentSegment。
    @ObservationIgnored private(set) var caretLocation = 0
    /// 编辑器给的：马上存盘、取现在的全文（拆分前要用最新的）。
    @ObservationIgnored var flush: (() -> Void)?
    /// 编辑器给的：现在就当作关掉（存盘、按标题改名、同步链接）。Mac 上退出 App 时用，不然开着的那篇不会改名。
    @ObservationIgnored var close: (() -> Void)?
    @ObservationIgnored var currentText: (() -> String)?
    /// 手机工具条上的「在这里拆开」。
    var splitRequest = 0
    /// 某个位置在哪篇里（找图片、存图片用）。
    @ObservationIgnored var sheetAt: ((Int) -> URL?)?

    /// 光标所在那篇的统计。
    var sheetStats: TextStatistics {
        isComposite && segmentStats.indices.contains(currentSegment) ? segmentStats[currentSegment] : stats
    }

    func caretMoved(to location: Int) {
        caretLocation = location
        let i = CompositeText.segmentIndex(at: location, starts: segmentStarts)
        if i != currentSegment { currentSegment = i }
    }

    private var analysis: Task<Void, Never>?

    /// 文字变了：停一下再在后台算，长文也不拖慢打字。
    func textChanged(_ text: String, immediately: Bool = false) {
        analysis?.cancel()
        let composite = isComposite
        if composite && immediately { segmentStarts = CompositeText.segmentStarts(in: text) }
        analysis = Task { [weak self] in
            if !immediately { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .utility) { () -> (TextStatistics, DocumentOutline, [Int], [TextStatistics]) in
                guard composite else { return (TextStatistics(markdown: text), DocumentOutline(markdown: text), [0], []) }
                let parts = CompositeText.split(text).map(TextStatistics.init(markdown:))
                return (parts.reduce(TextStatistics(), +), DocumentOutline(markdown: text), CompositeText.segmentStarts(in: text), parts)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.stats = result.0
            self.outline = result.1
            if composite {
                self.segmentStarts = result.2
                self.segmentStats = result.3
                self.caretMoved(to: self.caretLocation)
            }
        }
    }

    func selectionChanged(_ selected: String) {
        selectionStats = selected.isEmpty ? nil : TextStatistics(markdown: CompositeText.plain(selected))
    }
}

/// 要加 / 改的一处链接。
/// 弹框里改的一条脚注。
struct FootnoteDraft: Identifiable {
    let id = UUID()
    var label: String
    /// 改已有的：正文里那处引用。新加的是 nil（加在 location）。
    var reference: NSRange?
    var note: String
    /// 新加的引用放在哪；改已有的时，改完光标停在哪。
    var location: Int
}

struct LinkDraft: Identifiable {
    let id = UUID()
    /// 选好以后换掉的范围：改已有的链接时是整个链接，新加时是选区。
    var range: NSRange
    /// 链接文字：已有链接的文字，或选中的字（空的话用选中的文稿 / 小标题的名字）。
    var label: String
    /// 已有链接的目标（改链接时）。
    var existing: String?
    /// 链接写在哪篇里（相对路径从它算）。
    var source: URL?

    /// 选好了目标：要做的修改。
    func edit(destination: String, suggestedLabel: String) -> TextEdit {
        let text = label.isEmpty ? suggestedLabel.replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "") : label
        let replacement = "[\(text)](\(destination))"
        return TextEdit(range: range, replacement: replacement,
                        selection: NSRange(location: range.location + (replacement as NSString).length, length: 0))
    }

    /// 去掉链接，只留文字。
    var removal: TextEdit {
        TextEdit(range: range, replacement: label, selection: NSRange(location: range.location + (label as NSString).length, length: 0))
    }
}

/// 计数器能显示的指标（点一下换下一个）。
enum CounterMetric: String, CaseIterable {
    case words, characters, readingTime, paragraphs, pages

    func text(_ s: TextStatistics) -> String {
        switch self {
        case .words: "\(s.words.formatted()) 字"
        case .characters: "\(s.characters.formatted()) 字符"
        case .readingTime: "约 \(Self.duration(s.readingTime(.medium)))"
        case .paragraphs: "\(s.paragraphs.formatted()) 段"
        case .pages: "\(s.pages.formatted()) 页"
        }
    }

    var next: CounterMetric {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }

    static func duration(_ seconds: Int) -> String {
        if seconds >= 3600 { return "\(seconds / 3600) 小时 \(seconds % 3600 / 60) 分" }
        return seconds >= 60 ? "\(seconds / 60) 分 \(seconds % 60) 秒" : "\(seconds) 秒"
    }
}

/// AI 的一批改法，已经在正文里定好位（EditProposals.resolve）：edits 从后往前，tint 是换上去的那几段在新文字里的范围。
struct AIEditBatch: Equatable {
    var edits: [TextEdit]
    var tint: [NSRange]
    var id = UUID()

    init(_ resolution: EditProposals.Resolution, in text: String) {
        edits = resolution.edits
        tint = EditProposals.apply(resolution, to: text).changedRanges.filter { $0.length > 0 }
    }

    /// 接在末尾另起一段
    init(appending addition: String, to text: String) {
        let ns = text as NSString
        let glue = ns.length == 0 ? "" : (text.hasSuffix("\n\n") ? "" : text.hasSuffix("\n") ? "\n" : "\n\n")
        let start = ns.length + (glue as NSString).length
        let length = (addition as NSString).length
        edits = [TextEdit(range: NSRange(location: ns.length, length: 0), replacement: glue + addition, selection: NSRange(location: start, length: length))]
        tint = [NSRange(location: start, length: length)]
    }
}
