import Foundation
import Testing
@testable import FolioKit

@Suite("folio:// 链接")
struct FolioURLTests {
    func cmd(_ s: String) -> FolioURL.Command? {
        try? FolioURL.parse(URL(string: s)!).get().command
    }

    @Test func 新建文稿_两种写法都认() {
        #expect(cmd("folio://x-callback-url/new-sheet?text=%E4%BD%A0%E5%A5%BD&group=%E5%B0%8F%E8%AF%B4&open=yes")
                == .newSheet(text: "你好", group: "小说", open: true))
        #expect(cmd("folio://new-sheet?text=hi") == .newSheet(text: "hi", group: nil, open: false))
        #expect(cmd("folio://x-callback-url/open-recent") == .openList(.recent))
        #expect(cmd("folio://open-all") == .openList(.all))
        #expect(cmd("folio://x-callback-url/open-favorites") == .openList(.favorites))
        #expect(cmd("folio://x-callback-url/open-last") == .openLast)
        #expect(cmd(FolioURL.link("new-sheet", ["open": "yes"]).absoluteString) == .newSheet(text: "", group: nil, open: true))
        #expect(cmd(FolioURL.link("open", ["id": "小说/卷 一"]).absoluteString) == .open(id: "小说/卷 一"))
    }

    @Test func 追加_默认末尾_缺参数报错() {
        #expect(cmd("folio://x-callback-url/insert?id=a/b&text=x") == .insert(id: "a/b", text: "x", position: .end))
        #expect(cmd("folio://insert?id=a&text=x&position=begin") == .insert(id: "a", text: "x", position: .begin))
        #expect((try? FolioURL.parse(URL(string: "folio://insert?text=x")!).get()) == nil)
        if case .failure(let e) = FolioURL.parse(URL(string: "folio://insert?text=x")!) { #expect(e == .missing("id")) }
        if case .failure(let e) = FolioURL.parse(URL(string: "folio://delete-everything")!) { #expect(e == .unknownAction("delete-everything")) }
    }

    @Test func 回调地址() throws {
        let r = try FolioURL.parse(URL(string: "folio://x-callback-url/open?id=a&x-success=shortcuts%3A%2F%2Fdone")!).get()
        #expect(r.success?.absoluteString == "shortcuts://done")
        #expect(FolioURL.callback(URL(string: "app://cb?x=1")!, ["targetId": "小说/第一章.md"]).absoluteString
                == "app://cb?x=1&targetId=%E5%B0%8F%E8%AF%B4/%E7%AC%AC%E4%B8%80%E7%AB%A0.md")
    }

    @Test func 路径_补md_不许跑出文稿库() {
        let root = URL(fileURLWithPath: "/库", isDirectory: true)
        #expect(FolioURL.resolve("小说/第一章", in: root, sheet: true)?.path == "/库/小说/第一章.md")
        #expect(FolioURL.resolve("/小说/第一章.md", in: root, sheet: true)?.path == "/库/小说/第一章.md")
        #expect(FolioURL.resolve("../别处/x", in: root, sheet: true) == nil)
        #expect(FolioURL.resolve(".folio-trash/x", in: root, sheet: true) == nil)
        #expect(FolioURL.resolve("小说/.folio.json", in: root, sheet: true) == nil)
        #expect(FolioURL.resolve("小说", in: root, sheet: false)?.path == "/库/小说")
        #expect(FolioURL.identifier(of: URL(fileURLWithPath: "/库/小说/第一章.md"), in: root) == "小说/第一章.md")
    }

    @Test func 解析不了的链接也拿得到x_error() {
        let url = URL(string: "folio://x-callback-url/insert?text=x&x-error=app%3A%2F%2Ffail")!
        #expect((try? FolioURL.parse(url).get()) == nil)
        #expect(FolioURL.callbacks(of: url).error?.absoluteString == "app://fail")
        #expect(FolioURL.callbacks(of: url).success == nil)
    }

    @Test func 追加的字另起一行() {
        #expect(FolioURL.inserting("新的", into: "原来", at: .end) == "原来\n新的")
        #expect(FolioURL.inserting("新的", into: "原来\n", at: .end) == "原来\n新的")
        #expect(FolioURL.inserting("新的", into: "原来", at: .begin) == "新的\n原来")
        #expect(FolioURL.inserting("新的", into: "", at: .end) == "新的")
    }
}
