#if os(macOS)
import Foundation
import Network

/// Mac 版给外部 AI 用的 MCP 服务器（AI 协作设计稿第四段）：App 里起一个 HTTP 服务（Streamable HTTP，POST /mcp 一问一答），
/// 只绑 127.0.0.1，带随机 token；Claude Code / Codex / Gemini CLI 直接填地址。App 退出就停。
/// 只做 HTTP 和 JSON-RPC 的壳；工具在 MCPTools。
@MainActor
final class MCPServer {
    static let shared = MCPServer()
    nonisolated static let protocolVersion = "2025-06-18"

    private enum Keys {
        static let enabled = "mcpEnabled"
        static let port = "mcpPort"
        static let token = "mcpToken"
    }

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "folio.mcp")
    private(set) var isRunning = false
    private(set) var lastError: String?

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: Keys.enabled) }
        set { UserDefaults.standard.set(newValue, forKey: Keys.enabled) }
    }

    /// 端口定一次就记住（换了 Claude Code 那边还要重填）；token 也是，设置里能换
    static var port: UInt16 {
        let saved = UserDefaults.standard.integer(forKey: Keys.port)
        if saved > 1024 && saved < 65535 { return UInt16(saved) }
        let p = UInt16.random(in: 20000...60000)
        UserDefaults.standard.set(Int(p), forKey: Keys.port)
        return p
    }

    static var token: String {
        if let t = UserDefaults.standard.string(forKey: Keys.token), t.count >= 16 { return t }
        return regenerateToken()
    }

    @discardableResult
    static func regenerateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let t = Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "a").replacingOccurrences(of: "/", with: "b").replacingOccurrences(of: "=", with: "")
        UserDefaults.standard.set(t, forKey: Keys.token)
        return t
    }

    static var url: String { "http://127.0.0.1:\(port)/mcp" }

    /// 给 Claude Code 的那一行
    static var claudeCodeCommand: String {
        "claude mcp add --transport http folio \(url) --header \"Authorization: Bearer \(token)\""
    }

    /// 只认 stdio 的客户端（Claude Desktop）：App 包里的 folio-mcp 做桥，这是填进它配置文件里的那段
    static var claudeDesktopSnippet: String {
        let bridge = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/folio-mcp").path
        return """
        "folio": {
          "command": "\(bridge)",
          "args": ["--url", "\(url)", "--token", "\(token)"]
        }
        """
    }

    func start() {
        guard !isRunning else { return }
        lastError = nil
        _ = Self.token   // 没有就先生成一个，不然谁都进不来
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
            let l = try NWListener(using: params)
            l.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    switch state {
                    case .ready:
                        self?.isRunning = true
                        DebugLog.write("mcp: listening on \(Self.url)")
                    case .failed(let e):
                        self?.isRunning = false
                        self?.lastError = e.localizedDescription
                        DebugLog.write("mcp: failed \(e)")
                    case .cancelled:
                        self?.isRunning = false
                    default: break
                    }
                }
            }
            l.newConnectionHandler = { [weak self] conn in self?.serve(conn) }
            l.start(queue: queue)
            listener = l
        } catch {
            lastError = error.localizedDescription
            DebugLog.write("mcp: can't start \(error)")
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
    }

    // MARK: HTTP（够用就好：一个连接上可以来好几个请求，按 Content-Length 切）

    nonisolated private func serve(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, buffer: Data())
    }

    nonisolated private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if error != nil || (isComplete && buffer.isEmpty) { conn.cancel(); return }
            // 可能一次收到不止一个请求，也可能半个
            while let (request, rest) = Self.parseRequest(buffer) {
                buffer = rest
                self.handle(request, on: conn)
            }
            if isComplete { return }
            self.receive(conn, buffer: buffer)
        }
    }

    struct Request {
        var method: String
        var path: String
        var headers: [String: String]
        var body: Data
    }

    nonisolated static func parseRequest(_ data: Data) -> (Request, Data)? {
        guard let headerEnd = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: data[data.startIndex..<headerEnd.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = headerEnd.upperBound
        guard data.count - (bodyStart - data.startIndex) >= length else { return nil }
        let body = data[bodyStart..<(bodyStart + length)]
        let rest = data[(bodyStart + length)...]
        return (Request(method: String(first[0]), path: String(first[1]), headers: headers, body: Data(body)), Data(rest))
    }

    nonisolated private func handle(_ req: Request, on conn: NWConnection) {
        let path = req.path.split(separator: "?").first.map(String.init) ?? req.path
        guard path == "/mcp" else { respond(conn, 404, text: "not found"); return }
        let auth = req.headers["authorization"] ?? ""
        let token = UserDefaults.standard.string(forKey: Keys.token) ?? ""
        guard !token.isEmpty, auth == "Bearer \(token)" else { respond(conn, 401, text: "bad token"); return }
        switch req.method {
        case "POST":
            let body = req.body
            Task { @MainActor in
                // 一批（数组）或一个；解析放主线程里做，字典不跨线程
                guard let obj = try? JSONSerialization.jsonObject(with: body) else { self.respond(conn, 400, text: "bad json"); return }
                let calls = (obj as? [[String: Any]]) ?? (obj as? [String: Any]).map { [$0] } ?? []
                var results: [[String: Any]] = []
                for call in calls {
                    if let r = await MCPTools.dispatch(call) { results.append(r) }
                }
                if results.isEmpty {
                    self.respond(conn, 202, text: "")
                } else {
                    let payload: Any = (obj is [Any]) ? results : results[0]
                    let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
                    self.respond(conn, 200, data: data, type: "application/json")
                }
            }
        case "GET":
            // 不开服务器主动推的流
            respond(conn, 405, text: "no server stream")
        case "DELETE":
            respond(conn, 200, text: "")
        default:
            respond(conn, 405, text: "")
        }
    }

    nonisolated private func respond(_ conn: NWConnection, _ status: Int, text: String) {
        respond(conn, status, data: Data(text.utf8), type: "text/plain; charset=utf-8")
    }

    nonisolated private func respond(_ conn: NWConnection, _ status: Int, data: Data, type: String) {
        let reason = [200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 404: "Not Found", 405: "Method Not Allowed"][status] ?? "OK"
        var head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(data.count)\r\nMCP-Protocol-Version: \(Self.protocolVersion)\r\n"
        if status == 401 { head += "WWW-Authenticate: Bearer\r\n" }
        head += "\r\n"
        var out = Data(head.utf8)
        out.append(data)
        conn.send(content: out, completion: .contentProcessed { _ in })
    }
}
#endif
