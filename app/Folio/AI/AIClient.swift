import FolioKit
import Foundation

enum AIClientError: LocalizedError {
    case noProvider
    case noKey(String)
    case badURL(String)
    case http(Int, String?)

    var errorDescription: String? {
        switch self {
        case .noProvider: "还没设置模型：设置 → AI"
        case .noKey(let name): "「\(name)」还没填 key：设置 → AI"
        case .badURL(let s): "地址不对：\(s)"
        case .http(let code, let message):
            switch code {
            case 401, 403: "key 不对或没权限（\(code)）\(message.map { "：\($0)" } ?? "")"
            case 429: "超限了，等一会儿再试（429）\(message.map { "：\($0)" } ?? "")"
            default: "服务返回 \(code)\(message.map { "：\($0)" } ?? "")"
            }
        }
    }
}

/// 联网：按供应商拼请求，流式收 SSE，交给 FolioKit 的解析器。只在用户按发送时调。
enum AIClient {
    static func stream(_ request: AIRequest, provider: AIProviderConfig, key: String?) -> AsyncThrowingStream<AIStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    switch provider.kind {
                    case .mock:
                        try await mock(request, continuation)
                    case .anthropic, .openAI:
                        guard let key, !key.isEmpty else { throw AIClientError.noKey(provider.name) }
                        try await run(request, provider: provider, key: key, continuation)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func run(_ r: AIRequest, provider: AIProviderConfig, key: String,
                            _ out: AsyncThrowingStream<AIStreamEvent, Error>.Continuation) async throws {
        let base = provider.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let path = provider.kind == .anthropic ? "/v1/messages" : "/chat/completions"
        guard let url = URL(string: base + path) else { throw AIClientError.badURL(base + path) }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 120
        let body: [String: Any]
        switch provider.kind {
        case .anthropic:
            req.setValue(key, forHTTPHeaderField: "x-api-key")
            req.setValue(AnthropicAPI.version, forHTTPHeaderField: "anthropic-version")
            body = AnthropicAPI.body(r)
        default:
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            body = OpenAIAPI.body(r)
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        DebugLog.write("ai: \(provider.kind.rawValue) \(r.model) \(r.messages.count) messages, \(req.httpBody?.count ?? 0) bytes")

        let started = Date()
        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, response) = try await URLSession.shared.bytes(for: req)
        } catch {
            DebugLog.write("ai: connect failed after \(Int(Date().timeIntervalSince(started)))s: \(error.localizedDescription)")
            throw error
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        DebugLog.write("ai: response \(status) after \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        guard (200..<300).contains(status) else {
            var data = Data()
            for try await b in bytes { data.append(b); if data.count > 64_000 { break } }
            let message = provider.kind == .anthropic ? AnthropicAPI.errorMessage(from: data) : OpenAIAPI.errorMessage(from: data)
            DebugLog.write("ai: error body: \(String(data: data.prefix(300), encoding: .utf8) ?? "")")
            throw AIClientError.http(status, message ?? String(data: data.prefix(300), encoding: .utf8))
        }

        var sse = SSEParser()
        var anthropic = AnthropicAPI.StreamParser()
        var openAI = OpenAIAPI.StreamParser()
        var finished = false
        var lineCount = 0, eventCount = 0
        // 自己按字节切行：系统的 bytes.lines 会吞掉空行，而 SSE 靠空行分事件（实测 88 行 0 事件）
        var buffer: [UInt8] = []
        for try await byte in bytes {
            if byte != 10 { buffer.append(byte); continue }
            if buffer.last == 13 { buffer.removeLast() }
            let line = String(decoding: buffer, as: UTF8.self)
            buffer.removeAll(keepingCapacity: true)
            try Task.checkCancellation()
            lineCount += 1
            #if DEBUG
            if lineCount <= 6 { DebugLog.write("ai: line \(lineCount): \(line.prefix(120))") }
            #endif
            guard let event = sse.feed(line: line) else { continue }
            eventCount += 1
            #if DEBUG
            if eventCount <= 4 { DebugLog.write("ai: event \(event.name ?? "-"): \(event.data.prefix(160))") }
            #endif
            let events = provider.kind == .anthropic ? anthropic.feed(event) : openAI.feed(event)
            for e in events {
                if case .done = e { finished = true }
                out.yield(e)
            }
            if finished { break }
        }
        if !finished {
            if provider.kind != .anthropic { for e in openAI.flush() { out.yield(e) } }
            out.yield(.done)
        }
        DebugLog.write("ai: stream ended (\(finished ? "done" : "no done event")) after \(Int(Date().timeIntervalSince(started) * 1000)) ms, \(lineCount) lines, \(eventCount) events")
    }

    /// 设置里「拉取模型列表」：GET /v1/models（Anthropic）或 GET /models（OpenAI 兼容）。只在用户按那个按钮时联网
    static func listModels(provider: AIProviderConfig, key: String) async throws -> [String] {
        let base = provider.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let path = provider.kind == .anthropic ? "/v1/models?limit=100" : "/models"
        guard let url = URL(string: base + path) else { throw AIClientError.badURL(base + path) }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        if provider.kind == .anthropic {
            req.setValue(key, forHTTPHeaderField: "x-api-key")
            req.setValue(AnthropicAPI.version, forHTTPHeaderField: "anthropic-version")
        } else {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let message = provider.kind == .anthropic ? AnthropicAPI.errorMessage(from: data) : OpenAIAPI.errorMessage(from: data)
            throw AIClientError.http(status, message)
        }
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let list = (obj?["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        // Anthropic 按新到旧给；OpenAI 兼容的什么都有，按名字排
        return provider.kind == .anthropic ? list : list.sorted()
    }

    /// 假模型：回一句话；用户的话里有「原文=>新文」就当改法交出来（分号隔开几条）；
    /// 开头写 `@设定篇标题`（或 characters / background / storyline）就改那篇；`+文字` 当接在末尾写
    private static func mock(_ r: AIRequest, _ out: AsyncThrowingStream<AIStreamEvent, Error>.Continuation) async throws {
        var last = r.messages.last { $0.role == .user }?.text ?? ""
        var sheet = "current"
        if last.hasPrefix("@"), let space = last.firstIndex(of: " ") {
            sheet = String(last[last.index(after: last.startIndex)..<space])
            last = String(last[last.index(after: space)...])
        }
        let appendText = last.hasPrefix("+") ? String(last.dropFirst()).trimmingCharacters(in: .whitespaces) : nil
        let pairs = last.split(separator: ";").compactMap { pair -> [String: String]? in
            let parts = pair.components(separatedBy: "=>")
            return parts.count == 2 ? ["original": parts[0].trimmingCharacters(in: .whitespaces), "replacement": parts[1].trimmingCharacters(in: .whitespaces)] : nil
        }
        for piece in ["（假模型）", "收到：", String(last.prefix(30)), "；上下文 \(r.context.count) 块"] {
            try await Task.sleep(for: .milliseconds(150))
            out.yield(.text(piece))
        }
        if let appendText {
            let json = try JSONSerialization.data(withJSONObject: ["sheet": sheet, "text": appendText])
            out.yield(.toolCall(AIToolCall(id: "mock-\(UUID().uuidString.prefix(6))", name: "append_text", arguments: String(decoding: json, as: UTF8.self))))
        } else if !pairs.isEmpty {
            let json = try JSONSerialization.data(withJSONObject: ["sheet": sheet, "edits": pairs])
            out.yield(.toolCall(AIToolCall(id: "mock-\(UUID().uuidString.prefix(6))", name: "propose_edits", arguments: String(decoding: json, as: UTF8.self))))
        }
        out.yield(.usage(AIUsage(input: r.messages.reduce(0) { $0 + ($1.promptText ?? $1.text).count / 2 }, output: 12)))
        out.yield(.done)
    }
}
