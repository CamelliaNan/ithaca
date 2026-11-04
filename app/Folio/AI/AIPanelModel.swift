import FolioKit
import Foundation
import Observation

/// 长篇四层：标几篇当背景设定 / 剧情线 / 角色设定与状态，每章问 AI 时都带上，AI 也能改它们。
/// 每种可以几篇，标在各篇自己身上（列表右键「AI 设定」）。剧情线、角色设定与状态原来叫故事线、角色状态。
enum AIRole: String, CaseIterable, Identifiable {
    case background, storyline, characters
    var id: String { rawValue }
    var title: String {
        switch self {
        case .background: "背景设定"
        case .storyline: "剧情线"
        case .characters: "角色设定与状态"
        }
    }
    /// 面板里一行开头的短名
    var short: String {
        switch self {
        case .background: "背景"
        case .storyline: "剧情线"
        case .characters: "角色"
        }
    }
    /// 工具里 sheet 写种类名的旧写法（英文键、中文名、改名前的叫法）
    init?(key: String) {
        switch key {
        case "background", "背景设定", "背景": self = .background
        case "storyline", "剧情线", "故事线": self = .storyline
        case "characters", "角色设定与状态", "角色状态", "角色设定", "角色": self = .characters
        default: return nil
        }
    }
    var symbol: String {
        switch self {
        case .background: "globe.asia.australia"
        case .storyline: "point.topleft.down.to.point.bottomright.curvepath"
        case .characters: "person.2"
        }
    }
}

/// AI 面板（AI 协作设计稿第二段）：一个窗口一份，跟着活动编辑器里的那篇；对话按篇存在 App 数据目录（不进文稿库、不进 iCloud）。
/// 改法进来走 EditProposals：直接改模式交给编辑器一批落地（淡底、一步撤销），建议模式先列出来等作者逐条接受。
@MainActor
@Observable
final class AIPanelModel {
    enum Mode: String, CaseIterable {
        case direct, suggest
        var title: String { self == .direct ? "直接改" : "建议" }
    }

    /// 建议模式里等作者决定的一条
    struct Suggestion: Identifiable, Equatable {
        var id = UUID()
        var proposal: EditProposal
    }

    var mode: Mode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "aiMode") }
    }
    private(set) var sheet: URL?
    private(set) var messages: [AIMessage] = []
    /// 除了当前篇，还勾了哪几篇当参考
    private(set) var extraContext: [URL] = []
    /// 这篇问 AI 时带上的设定篇：每种几篇（离它最近、底下标了设定的那一层里的，LibraryStore.aiRoleSheets）
    private(set) var roles: [AIRole: [URL]] = [:]
    /// 设定篇在上下文里的叫法（标题；重名的后面加组名），模型改它时工具的 sheet 填这个
    struct SettingSheet: Identifiable, Equatable {
        var url: URL
        var role: AIRole
        var label: String
        var id: URL { url }
    }
    private(set) var settingSheets: [SettingSheet] = []
    /// 同组里排在当前篇前面的那篇（续写时带它的结尾）
    private(set) var previousSheet: URL?
    /// 续写时带前一章结尾多少字（0 = 不带），设置里调
    static var previousTailLength: Int {
        get { UserDefaults.standard.object(forKey: "aiPreviousTail") as? Int ?? 2000 }
        set { UserDefaults.standard.set(newValue, forKey: "aiPreviousTail") }
    }
    /// 上一次 AI 改到的文件（不是当前篇的那几篇）改之前的内容：「撤销这次」写回去
    private var fileSnapshots: [URL: String] = [:]
    var draft = ""
    private(set) var isStreaming = false
    /// 正在流进来的回话（结束后并进 messages）
    private(set) var streamingText = ""
    /// 还没出字时它在干什么（想、写正文、改剧情线……）
    private(set) var activity: String?
    private(set) var error: String?
    private(set) var suggestions: [Suggestion] = []
    /// 这篇累计用量
    private(set) var totalUsage = AIUsage(input: 0, output: 0)
    /// 面板要把焦点给输入框（⌥⌘A、选区浮条「自己说」）
    var focusRequest = 0
    /// 选区浮条带过来、还没发出去的指令（「改写」等直接发；「自己说」只带选区）
    private weak var editor: EditorState?
    private var task: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?

    init() {
        mode = Mode(rawValue: UserDefaults.standard.string(forKey: "aiMode") ?? "") ?? .direct
    }

    // MARK: 跟着哪篇

    /// 活动编辑器 / 它里面那篇变了：存上一篇的对话，读这篇的。
    func attach(editor: EditorState?, sheet: URL?) {
        self.editor = editor
        guard sheet?.standardizedFileURL != self.sheet?.standardizedFileURL else { return }
        flushSave()
        task?.cancel()
        isStreaming = false
        streamingText = ""
        error = nil
        suggestions = []
        self.sheet = sheet
        fileSnapshots = [:]
        reloadRoles()
        if let sheet, let saved = Self.load(for: sheet) {
            messages = saved.messages
            extraContext = saved.extraContext.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
            totalUsage = saved.usage ?? AIUsage(input: 0, output: 0)
        } else {
            messages = []
            extraContext = []
            totalUsage = AIUsage(input: 0, output: 0)
        }
    }

    /// 重读这篇带哪些设定篇、前一章是哪篇（换了篇、标了设定、别处改了附注时）
    func reloadRoles() {
        guard let sheet, let store = LibraryCore.shared?.store(for: sheet) else {
            if !roles.isEmpty { roles = [:] }
            if !settingSheets.isEmpty { settingSheets = [] }
            if previousSheet != nil { previousSheet = nil }
            return
        }
        let me = sheet.standardizedFileURL
        var found: [AIRole: [URL]] = [:]
        for (key, urls) in store.aiRoleSheets(for: sheet) {
            guard let role = AIRole(rawValue: key) else { continue }
            let others = urls.filter { $0.standardizedFileURL != me }
            if !others.isEmpty { found[role, default: []] += others }
        }
        var list: [SettingSheet] = []
        for role in AIRole.allCases {
            for url in found[role] ?? [] {
                list.append(SettingSheet(url: url, role: role, label: Self.title(of: url, text: ContentCache.shared.text(of: url) ?? "")))
            }
        }
        // 重名的后面加组名，模型才分得清
        let counts = Dictionary(grouping: list, by: \.label).mapValues(\.count)
        for i in list.indices where (counts[list[i].label] ?? 0) > 1 {
            list[i].label += "（\(list[i].url.deletingLastPathComponent().lastPathComponent)）"
        }
        // 前一篇：同一个组里排在它前面的那篇（设定篇不算）
        let settingURLs = Set(list.map { $0.url.standardizedFileURL })
        let siblings = LibraryIndex.sheetsInOrder(under: sheet.deletingLastPathComponent()).filter { !settingURLs.contains($0.standardizedFileURL) }
        var previous: URL?
        if let i = siblings.firstIndex(where: { $0.standardizedFileURL == me }), i > 0 { previous = siblings[i - 1] }
        // 没变就不动（面板不用重画）
        if roles != found { roles = found }
        if settingSheets != list { settingSheets = list }
        if previousSheet != previous { previousSheet = previous }
    }

    /// 「设定篇」里列出来能标的：这篇所在组里的文稿（不含它自己），加上已经带上的设定篇
    var roleCandidates: [URL] {
        guard let sheet else { return [] }
        let me = sheet.standardizedFileURL
        var list = LibraryIndex.sheetsInOrder(under: sheet.deletingLastPathComponent()).filter { $0.standardizedFileURL != me }
        for s in settingSheets where !list.contains(where: { $0.standardizedFileURL == s.url.standardizedFileURL }) { list.append(s.url) }
        return list
    }

    /// 某篇现在当哪种设定（没标是 nil）
    func role(of url: URL) -> AIRole? {
        settingSheets.first { $0.url.standardizedFileURL == url.standardizedFileURL }?.role
            ?? LibraryCore.shared?.store(for: url)?.sheetMeta(url)["aiRole"].flatMap { ($0 as? String).flatMap(AIRole.init(rawValue:)) }
    }

    /// 续写后模型没动剧情线 / 角色设定与状态：自动追问一句让它更新（这一轮上下文都命中缓存）。菜单里能关
    static var autoUpdateRoles: Bool {
        get { UserDefaults.standard.object(forKey: "aiAutoUpdateRoles") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "aiAutoUpdateRoles") }
    }
    /// 自动追问那条的话（用它认出来，不再追问第二次）
    static let followUpInstruction = "（自动）按刚才写的正文，把剧情线和角色设定与状态更新到最新：剧情推进了就改剧情线，角色的处境、关系、身体和心情变了就改角色设定与状态；没变就回「不用改」，不要重写正文。"
    /// 认得出以前存下的自动追问（改名前的说法）
    static func isFollowUp(_ text: String) -> Bool {
        text == followUpInstruction || text.hasPrefix("（自动）按刚才写的正文，把故事线和角色状态更新到最新")
    }

    func addContext(_ url: URL) {
        guard url.standardizedFileURL != sheet?.standardizedFileURL, !extraContext.contains(url),
              !settingSheets.contains(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) else { return }
        extraContext.append(url)
        scheduleSave()
    }

    func removeContext(_ url: URL) {
        extraContext.removeAll { $0 == url }
        scheduleSave()
    }

    func clearConversation() {
        task?.cancel()
        messages = []
        suggestions = []
        streamingText = ""
        error = nil
        totalUsage = AIUsage(input: 0, output: 0)
        scheduleSave()
    }

    // MARK: 发送

    /// 系统提示：固定一段，不开放改。
    static let systemPrompt = """
    你是写作 App Ithaca 里的助手，帮作者改自己的文稿（多是中文小说和文章）。
    规则：
    1. 用中文回答，简短，不客套。
    2. 要改文时调用 propose_edits 工具：每条 original 必须逐字抄自「当前文稿」（含标点、空格、换行），只抄要换掉的那一段；replacement 是换成的文字。原文在文稿里不止一处时多抄一点让它唯一。不要在回话里重复贴改后的全文；调用工具时可以用一句话说做了什么。
    3. 不改意思、不改风格，除非作者要求；只动作者问到的地方。给了「选中的一段」时，只改这一段里的内容。
    4. 保留 Markdown 写法（标题的 #、强调的 *、链接、脚注、表格），不要加作者没用的标记。
    5. 作者只是提问、讨论、要意见时，直接回答，不要调用工具。
    6. 续写正文用 append_text（sheet = current）接在当前文稿末尾，不要把续写的内容塞进 propose_edits 的 replacement。
    7. 每一轮给你的「当前文稿」和各篇设定（背景设定 / 剧情线 / 角色设定与状态）都是此刻最新的内容：你之前用工具做的改动已经在里面了（对话里早先的工具调用是历史记录，不是待办），不要再做一遍，也不要因为早先改过的原句现在找不到就以为改错了。
    8. 给了设定篇时：背景设定是定下来的世界观和规则，照着写，一般不改；剧情线记写到哪了、接下来往哪走；角色设定与状态记每个角色的设定（一般不改）和此刻的处境、关系、身体和心情（剧情推进了要更新）。同一种可能有好几篇，各管各的，看标题和内容决定改哪篇。写完一段正文后，如果剧情推进了或角色的状态变了，用 propose_edits / append_text 更新对应的那篇（sheet 填它在上下文里「」中的标题），改动要小而准。「前一章结尾」只是为了接得上语气，不要改它。
    """

    func send(providers: AIProviderStore, library: LibraryModel, instruction: String? = nil) {
        let text = (instruction ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isStreaming else { return }
        guard let provider = providers.selected else { error = AIClientError.noProvider.errorDescription; return }
        var key = provider.needsKey ? AIKeys.key(for: provider.id) : nil
        #if DEBUG
        // 自测：环境变量 FOLIO_AI_KEY 顶替钥匙串里的（密文不进启动参数、不进日志）
        if provider.needsKey, let env = ProcessInfo.processInfo.environment["FOLIO_AI_KEY"], !env.isEmpty { key = env }
        #endif
        if provider.needsKey, (key ?? "").isEmpty { error = AIClientError.noKey(provider.name).errorDescription; return }

        let current = editor?.currentText?() ?? ""
        let selection = editor?.selection ?? NSRange(location: 0, length: 0)
        let selected: String? = selection.length > 0 && NSMaxRange(selection) <= (current as NSString).length
            ? (current as NSString).substring(with: selection) : nil
        // 对话里只放作者的话和选区；文稿、设定都在上下文块里（稳的在前、变的在后，能缓存）
        var prompt = ""
        if let selected { prompt += "【选中的一段（只改这里）】\n" + selected + "\n\n" }
        prompt += "【作者说】\n" + text
        var system = Self.systemPrompt
        if let sheet, let notes = Self.notes(for: sheet, library: library), !notes.isEmpty {
            system += "\n\n作者长期的交代（作者写的）：\n" + notes
        }
        let context = contextBlocks(current: current, library: library)
        if instruction == nil { draft = "" }
        error = nil
        messages.append(AIMessage(role: .user, text: text, promptText: prompt))
        scheduleSave()

        let request = AIRequest(model: provider.model, system: system, context: context, messages: messages, tools: AITool.all)
        isStreaming = true
        streamingText = ""
        activity = "连上了…"
        task = Task { [weak self] in
            var reply = AIMessage(role: .assistant, text: "")
            var usage: AIUsage?
            var failure: String?
            do {
                for try await event in AIClient.stream(request, provider: provider, key: key) {
                    guard let self, !Task.isCancelled else { return }
                    switch event {
                    case .text(let t):
                        self.streamingText += t
                    case .toolCall(let call):
                        reply.toolCalls.append(call)
                        self.activity = nil
                    case .thinking(let block):
                        reply.thinking = (reply.thinking ?? []) + [block]
                        self.activity = nil
                    case .activity(let a):
                        self.activity = self.label(for: a)
                    case .usage(let u):
                        usage = u
                    case .done:
                        break
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                failure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                DebugLog.write("ai: failed: \(failure ?? "")")
            }
            guard let self, !Task.isCancelled else { return }
            reply.text = self.streamingText
            reply.usage = usage
            if let usage { self.totalUsage = self.totalUsage + usage }
            // 不支持工具调用的模型：回话里的 ```edits 代码块
            var fenced: [EditProposal] = []
            if reply.toolCalls.isEmpty {
                fenced = EditProposals.parse(fencedIn: reply.text)
            }
            var results: [AIToolResult] = []
            var outcomes: [String] = []
            if !reply.toolCalls.isEmpty { self.fileSnapshots = [:] }
            for call in reply.toolCalls {
                let outcome: String
                switch call.name {
                case AITool.proposeEdits.name:
                    outcome = self.handle(AITool.proposals(from: call.arguments), sheet: AITool.sheet(from: call.arguments))
                case AITool.appendText.name:
                    outcome = self.append(AITool.appendedText(from: call.arguments), sheet: AITool.sheet(from: call.arguments))
                default:
                    outcome = "不认识的工具 \(call.name)"
                }
                outcomes.append(outcome)
                results.append(AIToolResult(toolCallID: call.id, content: outcome + "（已落地；下一轮给你的文稿就是改后的内容，不用再做一遍）"))
            }
            if !fenced.isEmpty { outcomes.append(self.handle(fenced, sheet: "current")) }
            reply.outcome = outcomes.isEmpty ? nil : outcomes.joined(separator: "；")
            if let failure {
                self.error = failure
                if reply.text.isEmpty && reply.toolCalls.isEmpty {
                    // 一个字都没收到：把作者那条留着，可以重试
                    self.isStreaming = false
                    self.streamingText = ""
                    self.activity = nil
                    return
                }
            }
            self.messages.append(reply)
            if !results.isEmpty { self.messages.append(AIMessage(role: .user, text: "", toolResults: results)) }
            self.isStreaming = false
            self.streamingText = ""
            self.activity = nil
            self.scheduleSave()
            // 续写了正文、但没动剧情线 / 角色设定与状态：自动追问一句（AI 要知道更新故事线——提示里写了，这里保底）
            if Self.autoUpdateRoles, !Self.isFollowUp(text), failure == nil,
               reply.toolCalls.contains(where: { $0.name == AITool.appendText.name && AITool.sheet(from: $0.arguments) == "current" }),
               !reply.toolCalls.contains(where: { [.storyline, .characters].contains(self.target(for: AITool.sheet(from: $0.arguments))?.role) }),
               self.roles[.storyline] != nil || self.roles[.characters] != nil {
                self.send(providers: providers, library: library, instruction: Self.followUpInstruction)
            }
        }
    }

    /// 别的 AI（MCP）改了这篇：对话流里记一条，不发给模型
    func noteExternal(_ outcome: String, from source: String) {
        messages.append(AIMessage(role: .assistant, text: "", outcome: outcome, source: source))
        scheduleSave()
    }

    func cancel() {
        task?.cancel()
        task = nil
        if !streamingText.isEmpty {
            messages.append(AIMessage(role: .assistant, text: streamingText, outcome: "（中断了）"))
        }
        isStreaming = false
        streamingText = ""
        activity = nil
        scheduleSave()
    }

    /// 流里还没出字时显示的：想、写正文、改剧情线……
    private func label(for a: AIActivity) -> String {
        switch a {
        case .thinking: return "想想…"
        case .tool(let name, let sheet):
            let target = sheet.map { s in
                let key = AITool.normalizedSheet(s)
                return self.target(for: key)?.name ?? key
            }
            if name == AITool.appendText.name { return "正在写\(target ?? "")…" }
            if name == AITool.proposeEdits.name { return "正在改\(target ?? "")…" }
            return "正在\(name)…"
        }
    }

    /// 最后一条作者的话没得到回复（出错了）：再发一次
    func retry(providers: AIProviderStore, library: LibraryModel) {
        guard !isStreaming, let last = messages.last, last.role == .user, last.toolResults.isEmpty else { return }
        messages.removeLast()
        send(providers: providers, library: library, instruction: last.text)
    }

    // MARK: 改法

    /// 工具说的 sheet → 哪篇（url nil = 当前篇）。设定篇按上下文里的标题对；也认去掉组名的标题、文件名；
    /// 旧写法（background / storyline / characters、种类的中文名）在那种只有一篇时就是它
    func target(for sheet: String) -> (name: String, url: URL?, role: AIRole?)? {
        if sheet == "current" { return ("正文", nil, nil) }
        let hit = settingSheets.first { $0.label == sheet }
            ?? settingSheets.first { $0.label.hasPrefix(sheet + "（") }
            ?? settingSheets.first { $0.url.deletingPathExtension().lastPathComponent == sheet }
        if let hit { return (hit.label, hit.url, hit.role) }
        if let role = AIRole(key: sheet), let only = settingSheets.filter({ $0.role == role }).first,
           settingSheets.filter({ $0.role == role }).count == 1 {
            return (only.label, only.url, role)
        }
        return nil
    }

    private func missing(_ sheet: String) -> String {
        if let role = AIRole(key: sheet) {
            let n = settingSheets.filter { $0.role == role }.count
            return n > 1 ? "「\(role.title)」有 \(n) 篇，sheet 要写那篇的标题" : "没有标成「\(role.title)」的篇，改不了"
        }
        return "没有叫「\(sheet)」的设定篇，改不了"
    }

    /// 一批改法进来：定位，直接改就落地，建议就先列着。返回给对话流和模型的一句结果。
    private func handle(_ proposals: [EditProposal], sheet: String) -> String {
        guard !proposals.isEmpty else { return "没有改法" }
        guard let target = target(for: sheet) else { return missing(sheet) }
        if let url = target.url {
            // 不是当前篇：直接改文件（开着的编辑器会按「别处改动」换过来）
            return editFile(url, name: target.name) { text in
                let r = EditProposals.resolve(proposals, in: text)
                let rejected = r.rejections.map { "第 \($0.index + 1) 条\($0.reason.description)" }
                let outcome = "\(target.name)改了 \(r.matches.count) 处" + (rejected.isEmpty ? "" : "，" + rejected.joined(separator: "、"))
                return (r.isEmpty ? nil : EditProposals.apply(r, to: text).text, outcome)
            }
        }
        guard let editor, let current = editor.currentText?() else { return "编辑器没开着，改不了" }
        let selection = editor.selection
        let resolution = EditProposals.resolve(proposals, in: current, selection: selection.length > 0 ? selection : nil)
        let rejected = resolution.rejections.map { "第 \($0.index + 1) 条\($0.reason.description)" }
        switch mode {
        case .direct:
            if !resolution.isEmpty { editor.pendingBatch = AIEditBatch(resolution, in: current) }
            var s = "正文改了 \(resolution.matches.count) 处"
            if !rejected.isEmpty { s += "，" + rejected.joined(separator: "、") }
            return s
        case .suggest:
            let kept = resolution.matches.map { proposals[$0.index] }
            suggestions += kept.map { Suggestion(proposal: $0) }
            var s = "提了 \(kept.count) 条建议，等作者决定"
            if !rejected.isEmpty { s += "，" + rejected.joined(separator: "、") }
            return s
        }
    }

    /// 接在某篇末尾写
    private func append(_ addition: String, sheet: String) -> String {
        let text = addition.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "没有要接的文字" }
        guard let target = target(for: sheet) else { return missing(sheet) }
        if let url = target.url {
            return editFile(url, name: target.name) { old in
                let glue = old.isEmpty ? "" : (old.hasSuffix("\n\n") ? "" : old.hasSuffix("\n") ? "\n" : "\n\n")
                return (old + glue + text + "\n", "\(target.name)末尾加了 \(text.count) 字")
            }
        }
        guard let editor, let current = editor.currentText?() else { return "编辑器没开着，写不了" }
        if mode == .suggest {
            suggestions.append(Suggestion(proposal: EditProposal(original: "", replacement: text, note: "接在末尾")))
            return "提了 1 条续写建议，等作者决定"
        }
        editor.pendingBatch = AIEditBatch(appending: text, to: current)
        return "正文接着写了 \(text.count) 字"
    }

    /// 改不是当前篇的那几篇：先让编辑器都存盘，读文件，改，写回；改前的内容记下来给「撤销这次」
    private func editFile(_ url: URL, name: String, _ change: (String) -> (String?, String)) -> String {
        guard let core = LibraryCore.shared else { return "改不了" }
        core.flushEditors()
        guard let old = try? CoordinatedText.read(url) else { return "读不到\(name)" }
        let (new, outcome) = change(old)
        guard let new, new != old else { return outcome }
        do {
            if fileSnapshots[url] == nil { fileSnapshots[url] = old }
            try CoordinatedText.write(new, to: url)
            core.wroteFiles([url])
            return outcome
        } catch {
            return "\(name)写不进去：\(error.localizedDescription)"
        }
    }

    /// 建议模式：接受一条，现在就落地（一条一批，也能撤销）
    func accept(_ suggestion: Suggestion) {
        suggestions.removeAll { $0.id == suggestion.id }
        guard let editor, let current = editor.currentText?() else { return }
        if suggestion.proposal.original.isEmpty, !current.isEmpty {
            editor.pendingBatch = AIEditBatch(appending: suggestion.proposal.replacement, to: current)
            return
        }
        let r = EditProposals.resolve([suggestion.proposal], in: current)
        if r.isEmpty {
            error = "这条现在对不上了（正文改过）：" + (r.rejections.first?.reason.description ?? "")
        } else {
            editor.pendingBatch = AIEditBatch(r, in: current)
        }
    }

    func reject(_ suggestion: Suggestion) {
        suggestions.removeAll { $0.id == suggestion.id }
    }

    func acceptAll() { for s in suggestions { accept(s) } }
    func rejectAll() { suggestions = [] }

    /// 「撤销这次」：当前篇让编辑器撤销一步（一批改法是一个撤销组）；改过的别的篇把改前的内容写回去
    /// 已经撤销过的那几条回话：「撤销」变成灰字「已撤销」，免得再点一次把作者自己打的字也撤了（编辑器的撤销是一步一步往回退的）
    var undoneReplies: Set<UUID> = []

    func undoLast() {
        editor?.undoRequest += 1
        guard !fileSnapshots.isEmpty, let core = LibraryCore.shared else { return }
        core.flushEditors()
        for (url, old) in fileSnapshots {
            try? CoordinatedText.write(old, to: url)
        }
        core.wroteFiles(Array(fileSnapshots.keys))
        fileSnapshots = [:]
    }

    // MARK: 提示拼装

    /// 上下文块，按变动频率从稳到快：背景设定、剧情线、角色设定与状态、参考篇、前一章结尾 + 当前篇（前面没变的就命中缓存）。
    /// 每篇设定一块，标题就是工具里 sheet 要填的叫法
    private func contextBlocks(current: String, library: LibraryModel) -> [AIContextBlock] {
        let limit = 100_000
        var blocks: [AIContextBlock] = []
        // 断点（Anthropic 最多 4 个）：背景设定的最后一块、剧情线 + 角色设定与状态的最后一块、正文；对话最后一条一个（AnthropicAPI 打）
        for stable in [true, false] {
            let start = blocks.count
            for s in settingSheets where (s.role == .background) == stable {
                guard let t = ContentCache.shared.text(of: s.url) else { continue }
                blocks.append(AIContextBlock(title: s.role.title + "「\(s.label)」", text: String(t.prefix(limit / 2))))
            }
            if blocks.count > start { blocks[blocks.count - 1].cacheBreakpoint = true }
        }
        let extras = extraContext.compactMap { url in ContentCache.shared.text(of: url).map { (url, $0) } }
        if !extras.isEmpty {
            blocks.append(AIContextBlock(title: "参考", text: extras.map { url, t in
                "「\(Self.title(of: url, text: t))」（\(library.relativeFolder(of: url))）\n" + String(t.prefix(limit / 2))
            }.joined(separator: "\n\n")))
        }
        var last = ""
        let tail = Self.previousTailLength
        if tail > 0, let prev = previousSheet, let t = ContentCache.shared.text(of: prev), !t.isEmpty {
            last += "【前一章结尾「\(Self.title(of: prev, text: t))」（只为接上语气，不要改它）】\n" + (t.count > tail ? "……" : "") + String(t.suffix(tail)) + "\n\n"
        }
        let title = sheet.map { Self.title(of: $0, text: current) } ?? "未命名"
        last += "【当前文稿「\(title)」】\n" + String(current.prefix(limit)) + (current.count > limit ? "\n（后面还有，略）" : "")
        blocks.append(AIContextBlock(title: "正文", text: last, cacheBreakpoint: true))
        return blocks
    }

    static func title(of url: URL, text: String) -> String {
        let t = SheetPreview(text: text).title
        return t.isEmpty ? url.deletingPathExtension().lastPathComponent : t
    }

    /// 「你的话」：这篇所在项目的；不在项目里就它所在组的
    static func notes(for sheet: URL, library: LibraryModel) -> String? {
        guard let store = library.store(for: sheet) else { return nil }
        let folder = store.projectFolder(containing: sheet) ?? sheet.deletingLastPathComponent()
        return store.aiNotes(of: folder)
    }

    // MARK: 存

    private struct Saved: Codable {
        var messages: [AIMessage]
        var extraContext: [String]
        var usage: AIUsage?
    }

    /// 路径当键（和附注一样挂在路径上）：文稿库里的用相对路径（换了设备、重装数据目录变了也还对得上），外面的用绝对路径；斜杠换成全角
    private static func key(for url: URL) -> String {
        let path = url.standardizedFileURL.path
        var key = path
        if let root = LibraryCore.shared?.root?.standardizedFileURL.path, path.hasPrefix(root + "/") {
            key = "库/" + String(path.dropFirst(root.count + 1))
        }
        return key.replacingOccurrences(of: "/", with: "／")
    }

    private static func file(for sheet: URL) -> URL {
        URL.applicationSupportDirectory.appendingPathComponent("AI", isDirectory: true).appendingPathComponent(key(for: sheet) + ".json")
    }

    private static func load(for sheet: URL) -> Saved? {
        (try? Data(contentsOf: file(for: sheet))).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.flushSave()
        }
    }

    private func flushSave() {
        saveTask?.cancel()
        guard let sheet else { return }
        let file = Self.file(for: sheet)
        if messages.isEmpty && extraContext.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return
        }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let saved = Saved(messages: messages, extraContext: extraContext.map(\.path), usage: totalUsage)
        try? JSONEncoder().encode(saved).write(to: file, options: .atomic)
    }

    /// 文稿改名 / 搬家 / 进出废纸篓、组改名（FileOps.onMoved）：对话文件跟着走。一篇就是一个文件；组就是按前缀把下面的都挪
    static func moved(from old: URL, to new: URL) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: new.path, isDirectory: &isDir) else { return }
        let dir = URL.applicationSupportDirectory.appendingPathComponent("AI", isDirectory: true)
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        let oldKey = key(for: old), newKey = key(for: new)
        for name in names {
            let target: String
            if isDir.boolValue {
                guard name.hasPrefix(oldKey + "／") else { continue }
                target = newKey + String(name.dropFirst(oldKey.count))
            } else {
                guard name == oldKey + ".json" else { continue }
                target = newKey + ".json"
            }
            let a = dir.appendingPathComponent(name), b = dir.appendingPathComponent(target)
            try? fm.removeItem(at: b)
            try? fm.moveItem(at: a, to: b)
        }
    }
}

extension LibraryModel {
    /// 把这几篇标成某种设定（nil = 不当设定了）：列表右键「AI 设定」、AI 面板的「设定篇」、把文稿拖到面板那几行上。
    /// 标在各篇自己的附注里，同时是素材；顺手把旧版记在组上的搬过来。各窗口的 AI 面板跟着重读（refreshSheets）
    func setAIRole(_ role: AIRole?, for urls: [URL]) {
        let sheets = urls.filter { $0.pathExtension.lowercased() == "md" && isManaged($0) }
        guard !sheets.isEmpty, writable(sheets) else { return }
        perform {
            var migrated: Set<String> = []
            for url in sheets {
                guard let store = store(for: url) else { continue }
                let top = store.aiBoundary(for: url)
                if migrated.insert(top.standardizedFileURL.path).inserted { try store.migrateAIRoles(under: top) }
                try store.setAIRole(role?.rawValue, for: url)
            }
            // 当了设定的就不再当参考
            if role != nil { for w in core.allWindows { for url in sheets { w.ai.removeContext(url) } } }
            core.refreshSheets()
        }
    }

    /// 选中的几篇都当的那种设定（不一样或没标是 nil）
    func aiRole(of urls: Set<URL>) -> AIRole? {
        let roles = Set(urls.map { url in sheets.first { $0.url == url }?.meta.aiRole })
        guard roles.count == 1, let key = roles.first ?? nil else { return nil }
        return AIRole(rawValue: key)
    }

    /// 选中的里面有当了设定的
    func hasAIRole(_ urls: Set<URL>) -> Bool {
        urls.contains { url in sheets.first { $0.url == url }?.meta.aiRole != nil }
    }
}
