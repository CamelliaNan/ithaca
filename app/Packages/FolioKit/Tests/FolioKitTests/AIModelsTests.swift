import Foundation
import Testing
@testable import FolioKit

@Suite("AI 接口：请求体和流解析")
struct AIModelsTests {
    private func events(_ raw: String) -> [SSEParser.Event] {
        var p = SSEParser()
        var out: [SSEParser.Event] = []
        for line in raw.components(separatedBy: "\n") { if let e = p.feed(line: line) { out.append(e) } }
        return out
    }

    @Test func SSE按空行切事件_多行data拼起来() {
        let e = events("event: a\ndata: 1\ndata: 2\n\n: comment\ndata: x\n\n")
        #expect(e == [.init(name: "a", data: "1\n2"), .init(name: nil, data: "x")])
    }

    @Test func Anthropic流_文字和工具调用() {
        let raw = """
        event: message_start
        data: {"type":"message_start","message":{"usage":{"input_tokens":120,"output_tokens":1}}}

        event: content_block_start
        data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"改两处"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"。"}}

        event: content_block_stop
        data: {"type":"content_block_stop","index":0}

        event: content_block_start
        data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_1","name":"propose_edits","input":{}}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\\"edits\\":[{\\"original\\":\\"今天\\","}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"\\"replacement\\":\\"今日\\"}]}"}}

        event: content_block_stop
        data: {"type":"content_block_stop","index":1}

        event: message_delta
        data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":57}}

        event: message_stop
        data: {"type":"message_stop"}

        """
        var p = AnthropicAPI.StreamParser()
        let out = events(raw).flatMap { p.feed($0) }
        #expect(out.count == 6)
        #expect(out[0] == .text("改两处"))
        #expect(out[1] == .text("。"))
        // 工具块一开始就报「正在改…」（sheet 还没流到）
        #expect(out[2] == .activity(.tool(name: "propose_edits", sheet: nil)))
        guard case .toolCall(let call) = out[3] else { Issue.record("没有工具调用"); return }
        #expect(call.id == "toolu_1")
        #expect(AITool.proposals(from: call.arguments) == [EditProposal(original: "今天", replacement: "今日")])
        #expect(out[4] == .usage(AIUsage(input: 120, output: 57)))
        #expect(out[5] == .done)
    }

    @Test func Anthropic流_思考块带签名_工具参数流到sheet就报改哪篇() {
        let raw = """
        event: content_block_start
        data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":""}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"abc"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"def"}}

        event: content_block_stop
        data: {"type":"content_block_stop","index":0}

        event: content_block_start
        data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_2","name":"append_text","input":{}}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\\"sheet\\": \\"chara"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"cters\\", \\"text\\": \\"x\\"}"}}

        event: content_block_stop
        data: {"type":"content_block_stop","index":1}

        """
        var p = AnthropicAPI.StreamParser()
        let out = events(raw).flatMap { p.feed($0) }
        #expect(out == [
            .activity(.thinking),
            .thinking(AIThinkingBlock(text: "", signature: "abcdef")),
            .activity(.tool(name: "append_text", sheet: nil)),
            .activity(.tool(name: "append_text", sheet: "characters")),
            .toolCall(AIToolCall(id: "toolu_2", name: "append_text", arguments: #"{"sheet": "characters", "text": "x"}"#)),
        ])
        // 思考块原样回传；没签名的不回传
        let m = AIMessage(role: .assistant, text: "好", thinking: [AIThinkingBlock(text: "", signature: "abcdef"), AIThinkingBlock(text: "x", signature: "")])
        let body = AnthropicAPI.body(AIRequest(model: "m", system: "", messages: [AIMessage(role: .user, text: "问"), m, AIMessage(role: .user, text: "再")], tools: []))
        let content = (body["messages"] as! [[String: Any]])[1]["content"] as! [[String: Any]]
        #expect(content.map { $0["type"] as? String } == ["thinking", "text"])
        #expect(content[0]["signature"] as? String == "abcdef")
    }

    @Test func OpenAI流_工具参数按index拼_DONE收尾() {
        let raw = """
        data: {"choices":[{"delta":{"role":"assistant","content":"好的"}}]}

        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"propose_edits","arguments":"{\\"edits\\":[{\\"orig"}}]}}]}

        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"inal\\":\\"a\\",\\"replacement\\":\\"b\\"}]}"}}]}}]}

        data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

        data: {"choices":[],"usage":{"prompt_tokens":10,"completion_tokens":5}}

        data: [DONE]

        """
        var p = OpenAIAPI.StreamParser()
        let out = events(raw).flatMap { p.feed($0) }
        #expect(out.first == .text("好的"))
        let calls = out.compactMap { e -> AIToolCall? in if case .toolCall(let c) = e { return c } else { return nil } }
        #expect(calls.count == 1)
        #expect(calls[0].id == "call_1")
        #expect(AITool.proposals(from: calls[0].arguments) == [EditProposal(original: "a", replacement: "b")])
        #expect(out.contains(.usage(AIUsage(input: 10, output: 5))))
        #expect(out.last == .done)
    }

    @Test func 请求体_工具结果跟在工具调用后面() {
        let messages = [
            AIMessage(role: .user, text: "改一下", promptText: "【当前文稿】……\n改一下"),
            AIMessage(role: .assistant, text: "好", toolCalls: [AIToolCall(id: "t1", name: "propose_edits", arguments: #"{"edits":[]}"#)]),
            AIMessage(role: .user, text: "", toolResults: [AIToolResult(toolCallID: "t1", content: "改了 0 处")]),
            AIMessage(role: .user, text: "再来"),
        ]
        let context = (1...5).map { AIContextBlock(title: "块\($0)", text: "内容\($0)", cacheBreakpoint: $0 == 1 || $0 == 3 || $0 == 5) }
        let r = AIRequest(model: "m", system: "sys", context: context, messages: messages, tools: [.proposeEdits])
        let a = AnthropicAPI.body(r)
        let am = a["messages"] as! [[String: Any]]
        #expect(am.count == 4)
        #expect((am[0]["content"] as! [[String: Any]])[0]["text"] as? String == "【当前文稿】……\n改一下")
        #expect((am[1]["content"] as! [[String: Any]])[1]["type"] as? String == "tool_use")
        #expect((am[2]["content"] as! [[String: Any]])[0]["type"] as? String == "tool_result")
        // system：提示 + 5 块；缓存断点按 App 标的打；对话最后一条的最后一块也打一个
        let sys = a["system"] as! [[String: Any]]
        #expect(sys.count == 6)
        #expect(sys[0]["text"] as? String == "sys")
        #expect(sys[1]["text"] as? String == "【块1】\n内容1")
        #expect(sys.map { $0["cache_control"] != nil } == [false, true, false, true, false, true])
        #expect((am[3]["content"] as! [[String: Any]]).last?["cache_control"] != nil)
        #expect((am[0]["content"] as! [[String: Any]]).last?["cache_control"] == nil)
        #expect((a["tools"] as! [[String: Any]])[0]["name"] as? String == "propose_edits")

        let o = OpenAIAPI.body(r)
        let om = o["messages"] as! [[String: Any]]
        #expect(om.map { $0["role"] as! String } == ["system", "user", "assistant", "tool", "user"])
        #expect((om[0]["content"] as! String).hasPrefix("sys\n\n【块1】\n内容1"))
        #expect((om[2]["tool_calls"] as! [[String: Any]]).count == 1)
        #expect(om[3]["tool_call_id"] as? String == "t1")
    }

    @Test func 工具参数_改哪篇和接着写() {
        #expect(AITool.sheet(from: #"{"sheet":"characters","edits":[]}"#) == "characters")
        #expect(AITool.sheet(from: #"{"edits":[]}"#) == "current")
        // 设定篇填标题：引号书名号去掉；「正文」也当当前篇
        #expect(AITool.sheet(from: #"{"sheet":"「剧情线」"}"#) == "剧情线")
        #expect(AITool.sheet(from: #"{"sheet":" 角色设定 "}"#) == "角色设定")
        #expect(AITool.sheet(from: #"{"sheet":"正文"}"#) == "current")
        #expect(AITool.appendedText(from: #"{"sheet":"current","text":"新的一段"}"#) == "新的一段")
    }

    @Test func 工具参数解析_缺字段的跳过() {
        let p = AITool.proposals(from: #"{"edits":[{"original":"a","replacement":"b","note":"n"},{"original":"x"}]}"#)
        #expect(p == [EditProposal(original: "a", replacement: "b", note: "n")])
        #expect(AITool.proposals(from: "not json").isEmpty)
    }
}
