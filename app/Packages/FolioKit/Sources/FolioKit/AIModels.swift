import Foundation

// AI 协作设计稿第二、三段：对话里的消息、工具调用、流式事件，以及 Anthropic / OpenAI 兼容两种接口的请求体和流解析。
// 纯数据和解析，不联网（联网在 App 的 AIClient），所以能测。

/// 对话里的一条。工具调用（改法）挂在 assistant 那条上；工具结果挂在紧跟着的 user 那条上（模型要求 tool_use 后面必须有 tool_result）。
public struct AIMessage: Codable, Equatable, Sendable, Identifiable {
    public enum Role: String, Codable, Sendable { case user, assistant }
    public var id: UUID
    public var role: Role
    /// 显示给用户看的文字（user 是用户打的话，assistant 是回话）
    public var text: String
    /// 真正发给模型的 user 内容（带上当前篇、参考篇、选区）；nil 就发 text。不显示、但要存（下一轮还要发）
    public var promptText: String?
    public var toolCalls: [AIToolCall]
    public var toolResults: [AIToolResult]
    /// 这条回话用了多少（输入 / 输出 token）
    public var usage: AIUsage?
    /// 对话流里显示的处理结果（「改了 3 处，第 2 条没对上」）
    public var outcome: String?
    /// 模型的思考块（Anthropic：内容多半是空的，签名要原样回传——同一个对话里后面几轮才接得上）
    public var thinking: [AIThinkingBlock]?
    /// 不是这个对话的模型说的（MCP 来的「Claude Code 改了 2 处」）：只显示，不发给模型
    public var source: String?

    public init(id: UUID = UUID(), role: Role, text: String, promptText: String? = nil,
                toolCalls: [AIToolCall] = [], toolResults: [AIToolResult] = [], usage: AIUsage? = nil, outcome: String? = nil,
                thinking: [AIThinkingBlock]? = nil, source: String? = nil) {
        self.id = id
        self.role = role
        self.text = text
        self.promptText = promptText
        self.toolCalls = toolCalls
        self.toolResults = toolResults
        self.usage = usage
        self.outcome = outcome
        self.thinking = thinking
        self.source = source
    }
}

/// 一块思考（Anthropic）：text 多半为空（display 默认 omitted），signature 原样回传
public struct AIThinkingBlock: Codable, Equatable, Sendable {
    public var text: String
    public var signature: String
    public init(text: String, signature: String) {
        self.text = text
        self.signature = signature
    }
}

/// 模型正在干什么（流里还没出字的时候面板上显示）
public enum AIActivity: Equatable, Sendable {
    case thinking
    /// 正在写工具参数：哪个工具、改哪篇（参数流到 sheet 字段才知道）
    case tool(name: String, sheet: String?)
}

public struct AIToolCall: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    /// 参数（JSON 文本）
    public var arguments: String
    public init(id: String, name: String, arguments: String) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

public struct AIToolResult: Codable, Equatable, Sendable {
    public var toolCallID: String
    public var content: String
    public init(toolCallID: String, content: String) {
        self.toolCallID = toolCallID
        self.content = content
    }
}

public struct AIUsage: Codable, Equatable, Sendable {
    public var input: Int
    public var output: Int
    /// 提示缓存：这次命中了多少、新写入了多少（Anthropic 给；OpenAI 的 cached_tokens 也记进 cacheRead）
    public var cacheRead: Int = 0
    public var cacheWrite: Int = 0
    public init(input: Int, output: Int, cacheRead: Int = 0, cacheWrite: Int = 0) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
    }
    public static func + (a: AIUsage, b: AIUsage) -> AIUsage {
        AIUsage(input: a.input + b.input, output: a.output + b.output, cacheRead: a.cacheRead + b.cacheRead, cacheWrite: a.cacheWrite + b.cacheWrite)
    }
    /// 「输入 9.2k · 输出 1.6k · 缓存命中 3.8k」：输入是全部（含缓存的），命中的另说；写入不单列（和没缓存差不多价）
    public var summary: String {
        var s = "输入 \(Self.short(input + cacheRead + cacheWrite)) · 输出 \(Self.short(output))"
        if cacheRead > 0 { s += " · 缓存命中 \(Self.short(cacheRead))" }
        return s
    }

    static func short(_ n: Int) -> String {
        n < 1000 ? "\(n)" : n < 10_000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n / 1000)k"
    }
}

/// 给模型的工具（只有一个：propose_edits）。
public struct AITool: Equatable, Sendable {
    public var name: String
    public var description: String
    /// 参数的 JSON Schema（JSON 文本）
    public var schema: String
    public init(name: String, description: String, schema: String) {
        self.name = name
        self.description = description
        self.schema = schema
    }

    /// 改哪篇：current = 当前篇；设定篇（长篇四层：背景设定 / 剧情线 / 角色设定与状态，每种可以几篇）填它在上下文里的标题。
    /// 旧写法 background / storyline / characters 也认（那种只有一篇时就是它），由 App 去对
    public static let legacySheetChoices = ["background", "storyline", "characters"]

    /// 改法工具：一组「原文 → 新文」对（EditProposal），可以指定改哪篇
    public static let proposeEdits = AITool(
        name: "propose_edits",
        description: "修改某一篇。sheet 是改哪篇：current = 当前文稿；要改设定篇（背景设定 / 剧情线 / 角色设定与状态）时，填那篇在上下文里「」中的标题，比如 剧情线。每条 original 必须逐字抄自那篇（含标点、空格、换行），只抄要换掉的那一段，不要多抄；replacement 是换成的文字（删掉就给空串）；note 是一句理由（可选）。整篇重写时 original 就是全文。原文出现不止一处时多抄一点让它唯一。",
        schema: #"{"type":"object","properties":{"sheet":{"type":"string","description":"current，或设定篇的标题"},"edits":{"type":"array","items":{"type":"object","properties":{"original":{"type":"string","description":"逐字抄自那篇的原文"},"replacement":{"type":"string","description":"换成什么"},"note":{"type":"string","description":"一句理由"}},"required":["original","replacement"]}}},"required":["sheet","edits"]}"#)

    /// 接着写：把文字接在某篇末尾（续写正文、往剧情线 / 角色设定与状态里加一条），不用引用原文
    public static let appendText = AITool(
        name: "append_text",
        description: "把 text 接在某篇末尾（另起一段）。续写正文、往剧情线或角色设定与状态末尾加内容用它。sheet 同 propose_edits。",
        schema: #"{"type":"object","properties":{"sheet":{"type":"string","description":"current，或设定篇的标题"},"text":{"type":"string"}},"required":["sheet","text"]}"#)

    public static let all = [proposeEdits, appendText]

    /// 从工具参数里解析改法
    public static func proposals(from arguments: String) -> [EditProposal] {
        guard let obj = object(arguments), let edits = obj["edits"] as? [[String: Any]] else { return [] }
        return edits.compactMap { e in
            guard let o = e["original"] as? String, let r = e["replacement"] as? String else { return nil }
            return EditProposal(original: o, replacement: r, note: e["note"] as? String)
        }
    }

    /// 改哪篇（没说就是当前篇）
    public static func sheet(from arguments: String) -> String {
        normalizedSheet(object(arguments)?["sheet"] as? String ?? "")
    }

    /// 去掉两头的空白和引号书名号；空的、「正文」「当前文稿」都当 current
    public static func normalizedSheet(_ s: String) -> String {
        let raw = s.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "「」『』《》\"“”'")))
        return raw.isEmpty || ["正文", "当前文稿", "当前篇"].contains(raw) ? "current" : raw
    }

    /// append_text 的文字
    public static func appendedText(from arguments: String) -> String {
        object(arguments)?["text"] as? String ?? ""
    }

    private static func object(_ arguments: String) -> [String: Any]? {
        arguments.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}

/// 发给模型的一块上下文（背景设定、剧情线、角色设定与状态、参考篇、当前章……），按变动频率从稳到快排；每块一个缓存断点
public struct AIContextBlock: Equatable, Sendable {
    public var title: String
    public var text: String
    /// 这块后面打一个缓存断点（Anthropic 最多 4 个：背景设定、设定篇的最后一块、正文，加上对话最后一条，App 来定）
    public var cacheBreakpoint: Bool
    public init(title: String, text: String, cacheBreakpoint: Bool = false) {
        self.title = title
        self.text = text
        self.cacheBreakpoint = cacheBreakpoint
    }
    public var rendered: String { "【\(title)】\n\(text)" }
}

/// 流里来的事件
public enum AIStreamEvent: Equatable, Sendable {
    /// 一段回话文字（接着上一段）
    case text(String)
    /// 一次完整的工具调用（参数拼完了）
    case toolCall(AIToolCall)
    case usage(AIUsage)
    /// 一块思考（拼完了）
    case thinking(AIThinkingBlock)
    /// 模型在干什么（还没出字时给面板看）
    case activity(AIActivity)
    case done
}

/// 一次请求：固定的系统提示 + 上下文块（稳的在前、变的在后，每块一个缓存断点）+ 对话 + 工具
public struct AIRequest: Equatable, Sendable {
    public var model: String
    public var system: String
    public var context: [AIContextBlock]
    public var messages: [AIMessage]
    public var tools: [AITool]
    public var maxTokens: Int
    public init(model: String, system: String, context: [AIContextBlock] = [], messages: [AIMessage], tools: [AITool], maxTokens: Int = 32768) {
        self.model = model
        self.system = system
        self.context = context
        self.messages = messages
        self.tools = tools
        self.maxTokens = maxTokens
    }
}

// MARK: - SSE

/// 把一行行文字拼成 SSE 事件（event / data），空行一个事件。
public struct SSEParser: Sendable {
    public struct Event: Equatable, Sendable {
        public var name: String?
        public var data: String
    }
    private var name: String?
    private var data: [String] = []

    public init() {}

    /// 喂一行（不带换行）；凑成一个事件就返回它
    public mutating func feed(line: String) -> Event? {
        if line.isEmpty {
            guard !data.isEmpty else { name = nil; return nil }
            let e = Event(name: name, data: data.joined(separator: "\n"))
            name = nil
            data = []
            return e
        }
        if line.hasPrefix(":") { return nil }
        let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let field = String(parts[0])
        var value = parts.count > 1 ? String(parts[1]) : ""
        if value.hasPrefix(" ") { value.removeFirst() }
        switch field {
        case "event": name = value
        case "data": data.append(value)
        default: break
        }
        return nil
    }
}

// MARK: - Anthropic Messages API

public enum AnthropicAPI {
    public static let version = "2023-06-01"

    /// 请求体（stream: true）
    public static func body(_ r: AIRequest) -> [String: Any] {
        var messages: [[String: Any]] = []
        for m in r.messages where m.source == nil {
            var content: [[String: Any]] = []
            if m.role == .assistant {
                // 思考块原样回传（有签名的才算数）；同一个对话里后面几轮要靠它接上
                for th in m.thinking ?? [] where !th.signature.isEmpty {
                    content.append(["type": "thinking", "thinking": th.text, "signature": th.signature])
                }
                let t = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { content.append(["type": "text", "text": t]) }
                for c in m.toolCalls {
                    let input = (c.arguments.data(using: .utf8)).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? [:]
                    content.append(["type": "tool_use", "id": c.id, "name": c.name, "input": input])
                }
            } else {
                for t in m.toolResults {
                    content.append(["type": "tool_result", "tool_use_id": t.toolCallID, "content": t.content])
                }
                let t = m.promptText ?? m.text
                if !t.isEmpty { content.append(["type": "text", "text": t]) }
            }
            guard !content.isEmpty else { continue }
            messages.append(["role": m.role.rawValue, "content": content])
        }
        // 对话最后一条也打一个断点：历史不再每轮全价（上下文块最多 3 个断点，加这个正好 4 个）
        let contextBreakpoints = r.context.filter(\.cacheBreakpoint).count
        if contextBreakpoints < 4, let last = messages.indices.last, var content = messages[last]["content"] as? [[String: Any]], !content.isEmpty {
            content[content.count - 1]["cache_control"] = ["type": "ephemeral"]
            messages[last]["content"] = content
        }
        var body: [String: Any] = ["model": r.model, "max_tokens": r.maxTokens, "messages": messages, "stream": true]
        // system 是一串块：系统提示不打断点，上下文块按 App 标的打（没标的并进后面那个断点的前缀里）
        var system: [[String: Any]] = []
        if !r.system.isEmpty { system.append(["type": "text", "text": r.system]) }
        var used = 0
        for block in r.context {
            var b: [String: Any] = ["type": "text", "text": block.rendered]
            if block.cacheBreakpoint, used < 4 { b["cache_control"] = ["type": "ephemeral"]; used += 1 }
            system.append(b)
        }
        if !system.isEmpty { body["system"] = system }
        if !r.tools.isEmpty {
            body["tools"] = r.tools.map { t -> [String: Any] in
                let schema = (t.schema.data(using: .utf8)).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? [:]
                return ["name": t.name, "description": t.description, "input_schema": schema]
            }
        }
        return body
    }

    /// 流解析：content_block_start / delta / stop，message_delta 里有输出 token
    public struct StreamParser: Sendable {
        private var toolID = ""
        private var toolName = ""
        private var toolJSON = ""
        private var toolSheetReported = false
        private var inTool = false
        private var inThinking = false
        private var thinkingText = ""
        private var thinkingSignature = ""
        private var usage = AIUsage(input: 0, output: 0)

        public init() {}

        /// 工具参数流到一半，看 sheet 字段出来没（面板上显示「正在改剧情线」）
        static func sheet(inPartial json: String) -> String? {
            guard let r = json.range(of: #""sheet"\s*:\s*""#, options: .regularExpression) else { return nil }
            let rest = json[r.upperBound...]
            guard let end = rest.firstIndex(of: "\"") else { return nil }
            return String(rest[..<end])
        }

        public mutating func feed(_ event: SSEParser.Event) -> [AIStreamEvent] {
            guard let data = event.data.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
            let type = (obj["type"] as? String) ?? event.name ?? ""
            switch type {
            case "message_start":
                if let u = (obj["message"] as? [String: Any])?["usage"] as? [String: Any] {
                    usage.input = u["input_tokens"] as? Int ?? 0
                    usage.output = u["output_tokens"] as? Int ?? 0
                    usage.cacheRead = u["cache_read_input_tokens"] as? Int ?? 0
                    usage.cacheWrite = u["cache_creation_input_tokens"] as? Int ?? 0
                }
                return []
            case "content_block_start":
                guard let block = obj["content_block"] as? [String: Any] else { return [] }
                switch block["type"] as? String {
                case "tool_use":
                    inTool = true
                    toolID = block["id"] as? String ?? ""
                    toolName = block["name"] as? String ?? ""
                    toolJSON = ""
                    toolSheetReported = false
                    return [.activity(.tool(name: toolName, sheet: nil))]
                case "thinking":
                    inThinking = true
                    thinkingText = block["thinking"] as? String ?? ""
                    thinkingSignature = block["signature"] as? String ?? ""
                    return [.activity(.thinking)]
                default:
                    return []
                }
            case "content_block_delta":
                guard let delta = obj["delta"] as? [String: Any] else { return [] }
                switch delta["type"] as? String {
                case "text_delta":
                    if let t = delta["text"] as? String { return [.text(t)] }
                case "input_json_delta":
                    if let j = delta["partial_json"] as? String { toolJSON += j }
                    if !toolSheetReported, let sheet = Self.sheet(inPartial: toolJSON) {
                        toolSheetReported = true
                        return [.activity(.tool(name: toolName, sheet: sheet))]
                    }
                case "thinking_delta":
                    if let t = delta["thinking"] as? String { thinkingText += t }
                case "signature_delta":
                    if let sig = delta["signature"] as? String { thinkingSignature += sig }
                default:
                    break
                }
                return []
            case "content_block_stop":
                if inThinking {
                    inThinking = false
                    return [.thinking(AIThinkingBlock(text: thinkingText, signature: thinkingSignature))]
                }
                guard inTool else { return [] }
                inTool = false
                return [.toolCall(AIToolCall(id: toolID, name: toolName, arguments: toolJSON.isEmpty ? "{}" : toolJSON))]
            case "message_delta":
                if let u = obj["usage"] as? [String: Any], let o = u["output_tokens"] as? Int { usage.output = o }
                switch (obj["delta"] as? [String: Any])?["stop_reason"] as? String {
                case "refusal": return [.text("（它拒绝了这一条，换个说法试试）")]
                case "max_tokens": return [.text("（到长度上限了，没写完）")]
                default: return []
                }
            case "message_stop":
                return [.usage(usage), .done]
            case "error":
                return []
            default:
                return []
            }
        }
    }

    /// 出错时的说明（HTTP 非 200 的正文）
    public static func errorMessage(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let e = obj["error"] as? [String: Any] else { return nil }
        return e["message"] as? String
    }
}

// MARK: - OpenAI 兼容（chat completions）

public enum OpenAIAPI {
    public static func body(_ r: AIRequest) -> [String: Any] {
        var messages: [[String: Any]] = []
        // 同样的顺序：系统提示 + 上下文块；OpenAI 自动按前缀缓存，不用标
        let system = ([r.system] + r.context.map(\.rendered)).filter { !$0.isEmpty }.joined(separator: "\n\n")
        if !system.isEmpty { messages.append(["role": "system", "content": system]) }
        for m in r.messages where m.source == nil {
            if m.role == .assistant {
                var msg: [String: Any] = ["role": "assistant", "content": m.text]
                if !m.toolCalls.isEmpty {
                    msg["tool_calls"] = m.toolCalls.map { c in
                        ["id": c.id, "type": "function", "function": ["name": c.name, "arguments": c.arguments]] as [String: Any]
                    }
                }
                messages.append(msg)
            } else {
                for t in m.toolResults {
                    messages.append(["role": "tool", "tool_call_id": t.toolCallID, "content": t.content])
                }
                let t = m.promptText ?? m.text
                if !t.isEmpty { messages.append(["role": "user", "content": t]) }
            }
        }
        var body: [String: Any] = ["model": r.model, "messages": messages, "stream": true,
                                   "stream_options": ["include_usage": true]]
        if !r.tools.isEmpty {
            body["tools"] = r.tools.map { t -> [String: Any] in
                let schema = (t.schema.data(using: .utf8)).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? [:]
                return ["type": "function", "function": ["name": t.name, "description": t.description, "parameters": schema]]
            }
        }
        return body
    }

    /// 流解析：delta.content / delta.tool_calls（按 index 拼参数），[DONE] 收尾
    public struct StreamParser: Sendable {
        private var tools: [Int: AIToolCall] = [:]
        private var usage: AIUsage?

        public init() {}

        public mutating func feed(_ event: SSEParser.Event) -> [AIStreamEvent] {
            if event.data == "[DONE]" {
                var out: [AIStreamEvent] = tools.keys.sorted().map { .toolCall(tools[$0]!) }
                tools = [:]
                if let usage { out.append(.usage(usage)) }
                out.append(.done)
                return out
            }
            guard let data = event.data.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
            var out: [AIStreamEvent] = []
            if let u = obj["usage"] as? [String: Any], let i = u["prompt_tokens"] as? Int, let o = u["completion_tokens"] as? Int {
                let cached = (u["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? 0
                usage = AIUsage(input: i, output: o, cacheRead: cached)
            }
            guard let choice = (obj["choices"] as? [[String: Any]])?.first else { return out }
            if let delta = choice["delta"] as? [String: Any] {
                if let t = delta["content"] as? String, !t.isEmpty { out.append(.text(t)) }
                for call in delta["tool_calls"] as? [[String: Any]] ?? [] {
                    let index = call["index"] as? Int ?? 0
                    var current = tools[index] ?? AIToolCall(id: "", name: "", arguments: "")
                    if let id = call["id"] as? String { current.id = id }
                    if let f = call["function"] as? [String: Any] {
                        if let n = f["name"] as? String { current.name += n; out.append(.activity(.tool(name: current.name, sheet: nil))) }
                        if let a = f["arguments"] as? String { current.arguments += a }
                    }
                    tools[index] = current
                }
            }
            if let finish = choice["finish_reason"] as? String, !finish.isEmpty {
                // 有的第三方不发 [DONE]：finish 了就把工具调用交出去
                out += tools.keys.sorted().map { .toolCall(tools[$0]!) }
                tools = [:]
            }
            return out
        }

        /// 流断了没等到 [DONE]：把攒下的工具调用交出去
        public mutating func flush() -> [AIStreamEvent] {
            var out: [AIStreamEvent] = tools.keys.sorted().map { .toolCall(tools[$0]!) }
            tools = [:]
            if let usage { out.append(.usage(usage)) }
            return out
        }
    }

    public static func errorMessage(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let e = obj["error"] as? [String: Any] { return e["message"] as? String }
        return obj["message"] as? String
    }
}
