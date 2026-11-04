#if os(macOS)
import FolioKit
import Foundation

/// MCP 的工具（都走 ExternalActions / LibraryStore，和 folio:// 一个口径）：读当前篇、读某篇、列文稿、搜索、改法、续写、新建。
/// 不开：删除、搬家、改 .folio.json（那些作者自己做）。
@MainActor
enum MCPTools {
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"

    /// 一次 JSON-RPC 调用 → 回复（通知没有回复）
    static func dispatch(_ call: [String: Any]) async -> [String: Any]? {
        let id = call["id"]
        let method = call["method"] as? String ?? ""
        let params = call["params"] as? [String: Any] ?? [:]
        func reply(_ result: Any) -> [String: Any] { ["jsonrpc": "2.0", "id": id ?? NSNull(), "result": result] }
        func fail(_ code: Int, _ message: String) -> [String: Any] { ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]] }
        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? MCPServer.protocolVersion
            return reply(["protocolVersion": requested,
                          "capabilities": ["tools": ["listChanged": false]],
                          "serverInfo": ["name": "Ithaca", "version": version],
                          "instructions": "这是作者的写作 App Ithaca。改文稿用 folio_propose_edits：每条 original 必须逐字抄自那篇；续写用 folio_append。文稿是纯 Markdown，别加私有标记。"])
        case "notifications/initialized", "notifications/cancelled":
            return nil
        case "ping":
            return reply([String: Any]())
        case "tools/list":
            return reply(["tools": tools])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            do {
                let text = try run(name, args)
                return reply(["content": [["type": "text", "text": text]], "isError": false])
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                DebugLog.write("mcp: \(name) failed: \(message)")
                return reply(["content": [["type": "text", "text": message]], "isError": true])
            }
        default:
            if id == nil { return nil }
            return fail(-32601, "不认识的方法：\(method)")
        }
    }

    // MARK: 工具清单

    static let tools: [[String: Any]] = [
        tool("folio_current", "作者现在正在写的那篇（前面窗口的活动编辑器）：相对路径、标题、全文，还有作者选中的一段（有的话）。",
             ["type": "object", "properties": [:]]),
        tool("folio_read", "读文稿库里某一篇的全文。path 是相对文稿库的路径（如「小说/卷一/第一章」，.md 可省）。",
             ["type": "object", "properties": ["path": ["type": "string"]], "required": ["path"]]),
        tool("folio_list", "列出某个组（文件夹）里的文稿和子组，按作者排的顺序。group 空着是文稿库最外层。",
             ["type": "object", "properties": ["group": ["type": "string", "description": "相对文稿库的路径"]]]),
        tool("folio_search", "全库搜标题和正文（每个词都要命中）。返回路径、标题、命中处前后一小段。",
             ["type": "object", "properties": ["query": ["type": "string"], "limit": ["type": "integer"]], "required": ["query"]]),
        tool("folio_propose_edits", "改某一篇：一组「原文 → 新文」。每条 original 必须逐字抄自那篇（含标点、空格、换行），只抄要换掉的那一段；replacement 是换成的文字（删掉就给空串）。原文出现不止一处时多抄一点让它唯一。这篇开着的话改动会带淡色底、作者一步能撤销；没开着就直接改文件。返回每条对没对上。",
             ["type": "object",
              "properties": ["path": ["type": "string"],
                             "edits": ["type": "array", "items": ["type": "object",
                                                                   "properties": ["original": ["type": "string"], "replacement": ["type": "string"], "note": ["type": "string"]],
                                                                   "required": ["original", "replacement"]]],
                             "note": ["type": "string", "description": "一句话说这次改了什么（显示给作者）"]],
              "required": ["path", "edits"]]),
        tool("folio_append", "把 text 接在某一篇末尾（另起一段）。续写用它。",
             ["type": "object", "properties": ["path": ["type": "string"], "text": ["type": "string"]], "required": ["path", "text"]]),
        tool("folio_new", "新建一篇文稿：text 是全文（第一行当标题），group 是放进哪个组（空着进收件箱）。返回新文稿的路径。",
             ["type": "object", "properties": ["text": ["type": "string"], "group": ["type": "string"]], "required": ["text"]]),
    ]

    private static func tool(_ name: String, _ description: String, _ schema: [String: Any]) -> [String: Any] {
        ["name": name, "description": description, "inputSchema": schema]
    }

    // MARK: 执行

    private static func run(_ name: String, _ args: [String: Any]) throws -> String {
        guard let core = LibraryCore.shared else { throw FolioActionError.noLibrary }
        let lock = AppLock.shared
        switch name {
        case "folio_current":
            guard let editor = (core.activeWindow ?? core.allWindows.first)?.activeEditor, let url = editor.currentURL, let text = editor.currentText?() else {
                return "作者现在没有开着的文稿。"
            }
            if let lock, lock.enabled && lock.isLocked { throw FolioActionError.locked }
            var out = "path: \(core.identifier(of: url))\ntitle: \(SheetPreview(text: text).title)\n"
            let sel = editor.selection
            if sel.length > 0, NSMaxRange(sel) <= (text as NSString).length {
                out += "selection: \((text as NSString).substring(with: sel))\n"
            }
            return out + "\n" + text
        case "folio_read":
            let url = try core.sheet(string(args, "path"))
            return try core.readSheet(url, lock: lock)
        case "folio_list":
            let folder = try core.folder(args["group"] as? String)
            try core.checkNotHidden(folder)
            let c = try LibraryScanner.contents(of: folder)
            var lines: [String] = []
            for f in c.folders where !core.isHidden(f) { lines.append("[组] \(core.identifier(of: f))/") }
            for s in c.sheets {
                let text = ContentCache.shared.text(of: s) ?? ""
                lines.append("\(core.identifier(of: s))  —  \(SheetPreview(text: text).title)（\(text.count) 字）")
            }
            return lines.isEmpty ? "（空）" : lines.joined(separator: "\n")
        case "folio_search":
            let query = try string(args, "query")
            let limit = args["limit"] as? Int ?? 20
            let scope = LibraryModel.searchScope(root: core.root, externals: core.places.folders, files: core.places.files)
            let hits = LibrarySearch.search(query, in: scope, limit: limit) { ContentCache.shared.text(of: $0) }
            return hits.isEmpty ? "没搜到。" : hits.map { "\(core.identifier(of: $0.url))  —  \($0.title)\n    …\($0.snippet)…" }.joined(separator: "\n")
        case "folio_propose_edits":
            let url = try core.sheet(string(args, "path"))
            let edits = (args["edits"] as? [[String: Any]] ?? []).compactMap { e -> EditProposal? in
                guard let o = e["original"] as? String, let r = e["replacement"] as? String else { return nil }
                return EditProposal(original: o, replacement: r, note: e["note"] as? String)
            }
            guard !edits.isEmpty else { throw FolioActionError.badRequest("edits 是空的") }
            try core.checkNotHidden(url)
            return try apply(edits, to: url, note: args["note"] as? String, core: core)
        case "folio_append":
            let url = try core.sheet(string(args, "path"))
            let text = try string(args, "text")
            try core.insert(text, into: url, at: .end)
            note(core, url: url, outcome: "末尾加了 \(text.count) 字")
            return "接在「\(core.identifier(of: url))」末尾了，\(text.count) 字。"
        case "folio_new":
            let text = try string(args, "text")
            let folder = try core.folder(args["group"] as? String)
            let url = try core.createSheet(text: text, in: folder == core.root ? nil : folder)
            return "新建了「\(core.identifier(of: url))」。"
        default:
            throw FolioActionError.badRequest("不认识的工具：\(name)")
        }
    }

    private static func string(_ args: [String: Any], _ key: String) throws -> String {
        guard let s = args[key] as? String, !s.isEmpty else { throw FolioActionError.badRequest("缺 \(key)") }
        return s
    }

    /// 改法落地：这篇开着就进那个编辑器（淡底、一步撤销），没开着直接改文件
    private static func apply(_ proposals: [EditProposal], to url: URL, note: String?, core: LibraryCore) throws -> String {
        if let editor = core.editor(showing: url), let current = editor.currentText?() {
            // 几篇连着显示时 currentText 是整段：只在这篇那一段里找
            var scope: NSRange?
            if editor.urls.count > 1, let i = editor.urls.firstIndex(where: { $0.standardizedFileURL == url.standardizedFileURL }) {
                let starts = editor.segmentStarts
                let length = (current as NSString).length
                let start = starts.indices.contains(i) ? starts[i] : 0
                let end = starts.indices.contains(i + 1) ? starts[i + 1] : length
                if start < end, end <= length { scope = NSRange(location: start, length: end - start) }
            }
            let r = EditProposals.resolve(proposals, in: current, selection: scope)
            if !r.isEmpty { editor.pendingBatch = AIEditBatch(r, in: current) }
            let outcome = "改了 \(r.matches.count) 处" + (r.rejections.isEmpty ? "" : "，" + r.rejections.map { "第 \($0.index + 1) 条\($0.reason.description)" }.joined(separator: "、"))
            self.note(core, url: url, outcome: outcome + (note.map { "：\($0)" } ?? ""))
            return outcome + "（开着的编辑器里带淡底，作者可撤销）"
        }
        try core.checkWritableForMCP(url)
        core.flushEditors()
        let old = try CoordinatedText.read(url)
        let r = EditProposals.resolve(proposals, in: old)
        if !r.isEmpty {
            try CoordinatedText.write(EditProposals.apply(r, to: old).text, to: url)
            core.wroteFiles([url])
        }
        let outcome = "改了 \(r.matches.count) 处" + (r.rejections.isEmpty ? "" : "，" + r.rejections.map { "第 \($0.index + 1) 条\($0.reason.description)" }.joined(separator: "、"))
        return outcome + "（直接改了文件）"
    }

    /// 在那篇的 AI 对话流里记一条「Claude Code 改了 2 处」（设计稿第四段）
    private static func note(_ core: LibraryCore, url: URL, outcome: String) {
        for w in core.allWindows where w.ai.sheet?.standardizedFileURL == url.standardizedFileURL {
            w.ai.noteExternal(outcome, from: "外部 AI（MCP）")
        }
    }
}
#endif
