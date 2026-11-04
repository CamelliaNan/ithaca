#if os(macOS)
import SwiftUI

/// 设置 → 「给外部 AI 用（MCP）」：开关、地址、token、给 Claude Code 的那一行（一键复制）。
struct MCPSettingsSection: View {
    @AppStorage("mcpEnabled") private var enabled = false
    @State private var tokenVersion = 0
    @State private var copied = false

    var body: some View {
        Section {
            Toggle("让这台 Mac 上的 Claude Code / Codex 等直接读写文稿", isOn: $enabled)
                .onChange(of: enabled) { _, on in on ? MCPServer.shared.start() : MCPServer.shared.stop() }
            if enabled {
                let _ = tokenVersion
                LabeledContent("地址") { Text(MCPServer.url).textSelection(.enabled).font(.callout.monospaced()) }
                LabeledContent("状态") {
                    if let e = MCPServer.shared.lastError { Text(e).foregroundStyle(.orange) }
                    else { Text(MCPServer.shared.isRunning ? "在听着" : "没起来") }
                }
                HStack {
                    Button(copied ? "已复制" : "复制给 Claude Code 的命令") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(MCPServer.claudeCodeCommand, forType: .string)
                        copied = true
                        Task { try? await Task.sleep(for: .seconds(2)); copied = false }
                    }
                    Button("复制给 Claude Desktop 的配置") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(MCPServer.claudeDesktopSnippet, forType: .string)
                        copied = true
                        Task { try? await Task.sleep(for: .seconds(2)); copied = false }
                    }
                    Button("换一个 token") {
                        MCPServer.regenerateToken()
                        tokenVersion += 1
                    }
                }
                Text("只在这台 Mac 上听（127.0.0.1），带 token；Ithaca 退出就停。Claude Code：终端里跑那条命令。Claude Desktop：把那段贴进它配置文件的 mcpServers 里（它只认 stdio，App 包里的 folio-mcp 做桥）。之后就有 folio_current / folio_read / folio_list / folio_search / folio_propose_edits / folio_append / folio_new 几个工具。换了 token 要重新复制。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("给外部 AI 用（MCP）")
        }
    }
}
#endif
