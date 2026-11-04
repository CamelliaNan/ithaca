import Foundation
import Testing
@testable import FolioKit

@Suite("网页源码") struct HTMLSourceTests {
    private func text(_ s: String, _ r: NSRange) -> String { (s as NSString).substring(with: r) }

    @Test func 标签注释代码变淡_字不算() {
        let s = #"<!doctype html><p class="a">字 &amp; 词</p><!-- 注 --><style>b{x:1}</style>尾"#
        let spans = HTMLSource.spans(in: s)
        #expect(spans.map { text(s, $0.range) } == ["<!doctype html>", #"<p class="a">"#, "</p>", "<!-- 注 -->", "<style>", "b{x:1}", "</style>"])
        #expect(spans.map(\.kind) == [.tag, .tag, .tag, .comment, .tag, .code, .tag])
    }

    @Test func 引号里的大于号不算标签结束() {
        let s = #"<a title="1 > 0" href='x'>链接</a>"#
        #expect(HTMLSource.spans(in: s).map { text(s, $0.range) } == [#"<a title="1 > 0" href='x'>"#, "</a>"])
    }

    @Test func 脚本里的标签不算() {
        let s = #"<script>var a = "<p>不算</p>";</script><p>算</p>"#
        let spans = HTMLSource.spans(in: s)
        #expect(spans.map { text(s, $0.range) } == ["<script>", #"var a = "<p>不算</p>";"#, "</script>", "<p>", "</p>"])
    }

    @Test func 长样式折成一格_短的不折() {
        let css = (1...12).map { ".c\($0){color:red;margin:0 auto;padding:4px}" }.joined(separator: "\n")
        let s = "<head><style>\n\(css)\n</style><style>p{}</style></head>"
        let folds = HTMLSource.folds(in: s)
        #expect(folds.count == 1)
        #expect(folds[0].kind == .style)
        #expect(folds[0].label == "样式 · 12 行")
        #expect(text(s, folds[0].range) == "\n\(css)\n")
    }

    @Test func 压成一行的脚本按大小标() {
        let js = String(repeating: "a=1;", count: 600)
        let folds = HTMLSource.folds(in: "<script>\(js)</script>")
        #expect(folds.map(\.label) == ["脚本 · 2.3 KB"])
    }

    @Test func 塞在文件里的图片折成一格() {
        let payload = String(repeating: "QUJD", count: 2000)  // 8000 个字 → 6000 字节
        let s = #"<p>前</p><img src="data:image/png;base64,\#(payload)" alt="图"><p>后</p>"#
        let folds = HTMLSource.folds(in: s)
        #expect(folds.count == 1)
        #expect(folds[0].kind == .data)
        #expect(folds[0].mime == "image/png")
        #expect(folds[0].label == "图片 · 5.9 KB")
        #expect(text(s, folds[0].range) == "data:image/png;base64,\(payload)")
    }

    @Test func 样式里的图片跟着样式一起折_不另折() {
        let payload = String(repeating: "QUJD", count: 600)
        let s = "<style>.x{background:url(data:image/png;base64,\(payload))}</style>"
        #expect(HTMLSource.folds(in: s).map(\.kind) == [.style])
    }

    @Test func 内嵌图形整段折_小图标不折() {
        let path = String(repeating: "M6.9 0.58q-0.64 0.02-1.18 0.38 ", count: 20)
        let s = #"<p>前</p><svg viewBox="0 0 24 24"><g><path d="\#(path)"/></g></svg><svg><path d="M1 1"/></svg><p>后</p>"#
        let folds = HTMLSource.folds(in: s)
        #expect(folds.map(\.kind) == [.svg])
        #expect(text(s, folds[0].range) == #"<g><path d="\#(path)"/></g>"#)
        #expect(folds[0].label.hasPrefix("图形 · "))
    }

    @Test func 源码位置换算成折后位置() {
        // 源码 0..<5 是字，5..<105 折成一格（折后在 5），105 往后是字
        let folds = [(display: 5, length: 100)]
        #expect(HTMLSource.displayOffset(forSource: 3, folds: folds) == 3)
        #expect(HTMLSource.displayOffset(forSource: 50, folds: folds) == 5)
        #expect(HTMLSource.displayOffset(forSource: 105, folds: folds) == 6)
        #expect(HTMLSource.displayOffset(forSource: 110, folds: folds) == 11)
    }

    @Test func 点网页上一句_对回源码() throws {
        let s = #"<h1>标题</h1><p class="lead">22 号汇报定了方向：<strong>甲方 &amp; 乙方</strong>。</p>"#
        let at = try #require(HTMLSource.locate(.init(text: "甲方 & 乙方", offset: 3, occurrence: 0), in: s)).offset
        // 网页里的第 3 个字是「&」，源码里是 &amp; 的开头
        #expect((s as NSString).substring(from: at).hasPrefix("&amp; 乙方"))
        let lead = try #require(HTMLSource.locate(.init(text: "22 号汇报定了方向：", offset: 0, occurrence: 0), in: s)).offset
        #expect((s as NSString).substring(from: lead).hasPrefix("22 号"))
        let seg = try #require(HTMLSource.locate(.init(text: "甲方 & 乙方", offset: 0, occurrence: 0), in: s)).segment
        #expect(text(s, seg) == "甲方 &amp; 乙方")
    }

    @Test func 一样的字按第几段找() throws {
        let s = "<div>做什么</div><p>中间</p><div>做什么</div>"
        let second = try #require(HTMLSource.locate(.init(text: "做什么", offset: 1, occurrence: 1), in: s)).offset
        #expect(second == (s as NSString).range(of: "做什么", options: .backwards).location + 1)
    }

    @Test func 换行和不换行空格_对得上() throws {
        let s = "<p>第一行\r\n第二&nbsp;行</p>"
        let at = try #require(HTMLSource.locate(.init(text: "第一行\n第二\u{00A0}行", offset: 4, occurrence: 0), in: s)).offset
        #expect((s as NSString).substring(from: at).hasPrefix("第二"))
        let after = try #require(HTMLSource.locate(.init(text: "第一行\n第二\u{00A0}行", offset: 7, occurrence: 0), in: s)).offset
        #expect((s as NSString).substring(from: after).hasPrefix("行</p>"))
    }

    @Test func pre后面第一个换行网页里没有_也对得上() throws {
        let s = "<pre>\n代码一行</pre>"
        let at = try #require(HTMLSource.locate(.init(text: "代码一行", offset: 2, occurrence: 0), in: s)).offset
        #expect((s as NSString).substring(from: at).hasPrefix("一行"))
    }

    @Test func 脚本里的字对不上就不跳() {
        let s = "<script>document.write('脚本写的')</script><p>正文</p>"
        #expect(HTMLSource.locate(.init(text: "脚本写的", offset: 0, occurrence: 0), in: s) == nil)
    }

    /// 拿一批真网页压一遍：`FOLIO_HTML_CORPUS=<文件夹> swift test --filter HTMLSourceTests`（只读）
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FOLIO_HTML_CORPUS"] != nil))
    func 真网页一批() throws {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FOLIO_HTML_CORPUS"]!)
        let files = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { HTMLPages.isPage($0) && !$0.path.contains("node_modules") }
        for url in files {
            guard let s = try? String(contentsOf: url, encoding: .utf8) else { print("不是 UTF-8：\(url.lastPathComponent)"); continue }
            let t0 = Date()
            let folds = HTMLSource.folds(in: s)
            let spans = HTMLSource.spans(in: s)
            let segments = HTMLSource.textSegments(Array(s.utf16)).filter { !String(decoding: $0.decoded, as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            // 每一段字都能从它自己的内容找回来（同样内容的按第几段）
            var seen: [[UInt16]: Int] = [:]
            var missed = 0
            for seg in segments {
                let k = seen[seg.decoded, default: 0]
                seen[seg.decoded] = k + 1
                let pick = HTMLSource.Pick(text: String(decoding: seg.decoded, as: UTF16.self), offset: 0, occurrence: k)
                if HTMLSource.locate(pick, in: s)?.offset != seg.offsets[0] { missed += 1 }
                if segments.count > 400 && k == 0 && seen.count > 400 { break }
            }
            let folded = folds.reduce(0) { $0 + $1.range.length }
            print("\(ms) ms  \(s.utf16.count / 1024) K → 折掉 \(folded / 1024) K  \(folds.count) 格 \(spans.count) 段标签 \(segments.count) 段字 对不上 \(missed)  \(url.lastPathComponent)  \(folds.map(\.label).prefix(4).joined(separator: " / "))")
            #expect(missed == 0)
        }
    }

    @Test func 真网页从头扫到尾不丢字() {
        // 扫出来的标签、注释、代码、字首尾相接，拼回去就是原文
        let s = """
        <!DOCTYPE html>
        <html lang="zh-CN"><head><meta charset="utf-8"><title>计划 &amp; 汇报</title>
        <style>body{margin:0}</style></head>
        <body><!-- 顶栏 --><nav class="toc"><a href="#map"><b>00</b>路线图</a></nav>
        <img src="data:image/png;base64,AAAA" alt="x"><textarea><p>不是标签</p></textarea></body></html>
        """
        let u = Array(s.utf16)
        var cursor = 0
        var ok = true
        HTMLSource.scan(u) { token in
            let r: NSRange
            switch token {
            case let .tag(x, _, _), let .comment(x), let .raw(x, _), let .text(x): r = x
            }
            if r.location != cursor { ok = false }
            cursor = NSMaxRange(r)
        }
        #expect(ok)
        #expect(cursor == u.count)
    }
}
