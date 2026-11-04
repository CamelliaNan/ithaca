import Foundation

// folio-mcp：stdio ↔ HTTP 的桥（AI 协作设计稿第四段）。只认 stdio 的 MCP 客户端（Claude Desktop 旧版）起它，
// 它把 stdin 里一行一个的 JSON-RPC 转发到 Folio 里的 HTTP 口，回复原样写到 stdout（通知没有回复）。
// 用法：folio-mcp --url http://127.0.0.1:端口/mcp --token xxx（设置里「复制给 Claude Desktop 的配置」已经填好）

var url = ""
var token = ""
var args = CommandLine.arguments.dropFirst().makeIterator()
while let a = args.next() {
    switch a {
    case "--url": url = args.next() ?? ""
    case "--token": token = args.next() ?? ""
    default: break
    }
}
if url.isEmpty { url = ProcessInfo.processInfo.environment["FOLIO_MCP_URL"] ?? "" }
if token.isEmpty { token = ProcessInfo.processInfo.environment["FOLIO_MCP_TOKEN"] ?? "" }
guard let endpoint = URL(string: url), !token.isEmpty else {
    FileHandle.standardError.write(Data("folio-mcp: 要 --url 和 --token（在 Ithaca 设置 → 给外部 AI 用（MCP）里复制）\n".utf8))
    exit(2)
}

let bearer = token
let session = URLSession(configuration: .ephemeral)

@MainActor
func forward(_ line: String) {
    guard let body = line.data(using: .utf8), !line.trimmingCharacters(in: .whitespaces).isEmpty else { return }
    var req = URLRequest(url: endpoint)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
    req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
    req.httpBody = body
    req.timeoutInterval = 600
    let done = DispatchSemaphore(value: 0)
    session.dataTask(with: req) { data, response, error in
        defer { done.signal() }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if let error {
            FileHandle.standardError.write(Data("folio-mcp: 连不上 Ithaca（\(error.localizedDescription)）——Ithaca 开着、设置里 MCP 打开了吗？\n".utf8))
            return
        }
        guard status == 200, let data, !data.isEmpty else {
            if status == 401 { FileHandle.standardError.write(Data("folio-mcp: token 不对（Ithaca 里换过 token 要重新复制配置）\n".utf8)) }
            return
        }
        var line = data
        line.append(10)
        FileHandle.standardOutput.write(line)
    }.resume()
    done.wait()
}

// 一行一个请求；stdin 关了就退
while let line = readLine(strippingNewline: true) {
    forward(line)
}
