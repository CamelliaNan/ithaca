#if DEBUG
import FolioKit
import Foundation
#if os(macOS)
import AppKit
#endif
import SwiftUI

/// 调试：`-FolioAIScript <脚本.json>` 启动后按脚本自动跑 AI 面板（真模型自测用，用环境变量 FOLIO_AI_KEY 注入 key 启动）。
/// 脚本：`{"steps":[{"open":"组/篇.md"},{"select":"选中这段原文"},{"send":"和它说的话"},{"wait":3}],"quit":true}`
/// 每一步的结果记进调试日志；跑完把整个对话、每轮结果、改过的几篇的最终内容写到 `<脚本>.result.json`。
@MainActor
enum AIScriptRunner {
    static var providers: AIProviderStore?
    private static var started = false

    struct Step: Decodable {
        var open: String?
        var select: String?
        var send: String?
        var wait: Double?
        var mode: String?
        /// 切到选中那家的这个模型
        var model: String?
        /// 把窗口画成 PNG 存到脚本旁边（App 自己画自己的视图，不要屏幕录制权限）
        var snapshot: String?
        /// 发出去几秒后截一张（看流到一半的样子）
        var snapshotAfter: Double?
        /// 把一篇标成某种设定（as 空着 = 不当了），和列表右键「AI 设定」走同一条路
        var role: RoleStep?
    }
    struct RoleStep: Decodable {
        var sheet: String
        var `as`: String?
    }
    struct Script: Decodable {
        var steps: [Step]
        var quit: Bool?
    }
    struct Turn: Encodable {
        var sent: String
        var reply: String
        var outcome: String?
        var usage: AIUsage?
        var toolCalls: [AIToolCall]
        var error: String?
        var seconds: Double
    }
    struct Result: Encodable {
        var turns: [Turn] = []
        var messages: [AIMessage] = []
        var files: [String: String] = [:]
        var totalUsage: AIUsage?
    }

    static func startIfRequested(library: LibraryModel) {
        let args = ProcessInfo.processInfo.arguments
        guard !started, let i = args.firstIndex(of: "-FolioAIScript"), i + 1 < args.count else { return }
        started = true
        let url = URL(fileURLWithPath: args[i + 1])
        guard let data = try? Data(contentsOf: url), let script = try? JSONDecoder().decode(Script.self, from: data) else {
            DebugLog.write("ai script: can't read \(url.path)")
            return
        }
        Task { await run(script, at: url, library: library) }
    }

    /// 右栏是系统的 inspector，窗口自画画不出它：把 AI 面板单独用 ImageRenderer 画成图（控件是 SwiftUI 的，能画）
    private static func snapshot(to url: URL, note: String, library: LibraryModel) {
        #if os(macOS)
        guard let providers else { return }
        let panel = AIPanelView(editor: library.activeEditor, sheet: library.activeEditor?.currentURL)
            .environment(library).environment(providers).environment(library.core)
            .frame(width: 340, height: 760)
            .background(Color(nsColor: .windowBackgroundColor))
        let renderer = ImageRenderer(content: panel)
        renderer.scale = 2
        if let cg = renderer.cgImage {
            let rep = NSBitmapImageRep(cgImage: cg)
            if let png = rep.representation(using: NSBitmapImageRep.FileType.png, properties: [:]) {
                try? png.write(to: url)
                DebugLog.write("ai script \(note): snapshot \(url.lastPathComponent) \(cg.width)x\(cg.height)")
            }
        } else {
            DebugLog.write("ai script \(note): snapshot failed")
        }
        #endif
    }

    /// 手机上面板是弹出的：开关一开始就是 true 时系统不一定真弹，先关再开
    private static func showPanel(_ library: LibraryModel) async {
        UserDefaults.standard.set(false, forKey: "showDashboard")
        try? await Task.sleep(for: .milliseconds(400))
        library.showAIPanel()
        try? await Task.sleep(for: .seconds(1.2))
    }

    private static func run(_ script: Script, at scriptURL: URL, library: LibraryModel) async {
        guard let providers else { DebugLog.write("ai script: no providers"); return }
        var result = Result()
        let ai = library.ai
        try? await Task.sleep(for: .seconds(1.5))
        var panelShown = false
        for (n, step) in script.steps.enumerated() {
            // 手机上面板是弹出的，换页会收掉：开了文稿再弹（第一次要发 / 截图之前）
            if !panelShown, step.open == nil {
                await showPanel(library)
                panelShown = true
            }
            if let mode = step.mode, let m = AIPanelModel.Mode(rawValue: mode) {
                ai.mode = m
                DebugLog.write("ai script \(n): mode \(mode)")
            }
            if let model = step.model, let p = providers.selected {
                providers.select(provider: p.id, model: model)
                DebugLog.write("ai script \(n): model \(model)")
            }
            if let rel = step.open, let root = library.root {
                let url = root.appendingPathComponent(rel)
                library.reveal(url, jumpTo: nil)
                // 等编辑器开出来、面板跟上
                for _ in 0..<40 {
                    try? await Task.sleep(for: .milliseconds(250))
                    if library.activeEditor?.currentURL?.standardizedFileURL == url.standardizedFileURL, library.activeEditor?.currentText?() != nil { break }
                }
                if !panelShown {
                    await showPanel(library)
                    panelShown = true
                }
                try? await Task.sleep(for: .seconds(1))
                DebugLog.write("ai script \(n): opened \(rel) (editor: \(library.activeEditor?.currentURL?.lastPathComponent ?? "-"), panel sheet: \(ai.sheet?.lastPathComponent ?? "-"), settings: \(ai.settingSheets.map { "\($0.role.rawValue):\($0.label)" }), previous: \(ai.previousSheet?.lastPathComponent ?? "-"))")
            }
            if let r = step.role, let root = library.root {
                library.setAIRole(r.as.flatMap(AIRole.init(key:)), for: [root.appendingPathComponent(r.sheet)])
                try? await Task.sleep(for: .milliseconds(500))
                DebugLog.write("ai script \(n): role \(r.sheet) → \(r.as ?? "-"); settings now \(ai.settingSheets.map { "\($0.role.rawValue):\($0.label)" })")
            }
            if let needle = step.select, let editor = library.activeEditor, let text = editor.currentText?() {
                if let r = (text as NSString).range(of: needle) as NSRange?, r.location != NSNotFound {
                    editor.pendingSelect = r
                    try? await Task.sleep(for: .milliseconds(600))
                    DebugLog.write("ai script \(n): selected \(r) (editor.selection now \(editor.selection))")
                } else {
                    DebugLog.write("ai script \(n): select failed, not found: \(needle.prefix(30))")
                }
            }
            if let text = step.send {
                let before = ai.messages.count
                let started = Date()
                ai.send(providers: providers, library: library, instruction: text)
                // 等它说完（含自动追问那一轮）：连着 1.5 秒没在流才算完
                var idle = 0
                var midShot = step.snapshotAfter.map { Int($0 * 4) }
                for tick in 0..<2400 {
                    try? await Task.sleep(for: .milliseconds(250))
                    if let m = midShot, tick >= m {
                        midShot = nil
                        snapshot(to: scriptURL.deletingLastPathComponent().appendingPathComponent("\(scriptURL.deletingPathExtension().lastPathComponent)-mid\(n).png"), note: "\(n) mid (activity: \(ai.activity ?? "-"), text \(ai.streamingText.count))", library: library)
                    }
                    if ai.isStreaming { idle = 0 } else { idle += 1 }
                    if idle >= 6 { break }
                }
                let seconds = Date().timeIntervalSince(started)
                let new = Array(ai.messages.dropFirst(before))
                let replies = new.filter { $0.role == .assistant }
                let turn = Turn(sent: text,
                                reply: replies.map(\.text).joined(separator: "\n---\n"),
                                outcome: replies.compactMap(\.outcome).joined(separator: "；"),
                                usage: replies.compactMap(\.usage).reduce(nil as AIUsage?) { acc, u in acc.map { $0 + u } ?? u },
                                toolCalls: replies.flatMap(\.toolCalls),
                                error: ai.error, seconds: seconds)
                result.turns.append(turn)
                DebugLog.write("ai script \(n): sent「\(text.prefix(40))」→ \(replies.count) replies in \(Int(seconds))s; outcome: \(turn.outcome ?? "-"); usage: \(turn.usage?.summary ?? "-"); error: \(ai.error ?? "-")")
                for call in turn.toolCalls { DebugLog.write("ai script \(n):   tool \(call.name) \(call.arguments.prefix(300))") }
            }
            if let w = step.wait { try? await Task.sleep(for: .seconds(w)) }
            if let name = step.snapshot { snapshot(to: scriptURL.deletingLastPathComponent().appendingPathComponent(name), note: "\(n)", library: library) }
        }
        result.messages = ai.messages
        result.totalUsage = ai.totalUsage
        library.core.flushEditors()
        try? await Task.sleep(for: .seconds(1))
        var files: [URL] = ai.settingSheets.map(\.url)
        if let s = ai.sheet { files.append(s) }
        if let p = ai.previousSheet { files.append(p) }
        for f in files { result.files[f.lastPathComponent] = (try? String(contentsOf: f, encoding: .utf8)) ?? "" }
        let out = scriptURL.deletingPathExtension().appendingPathExtension("result.json")
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try? enc.encode(result).write(to: out)
        DebugLog.write("ai script: done, \(result.turns.count) turns, result at \(out.path)")
        if script.quit ?? false {
            try? await Task.sleep(for: .seconds(1))
            exit(0)
        }
    }
}
#endif
