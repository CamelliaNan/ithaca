import Foundation
import Testing
@testable import FolioKit

@Suite("分享扩展")
struct SharingTests {
    let root: URL
    let store: LibraryStore

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("folio-share-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = LibraryStore(root: root)
    }

    func read(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    @Test func 拼正文_文字在前_网址带标题_不重复() {
        let url = URL(string: "https://example.com/a?b=1")!
        #expect(ShareComposer.compose(texts: ["她说的那段话", "https://example.com/a?b=1"], links: [(url, "一篇 [好] 文章")])
                == "她说的那段话\n\n[一篇 \\[好\\] 文章](https://example.com/a?b=1)")
        #expect(ShareComposer.compose(texts: [], links: [(url, nil)]) == "[example.com/a](https://example.com/a?b=1)")
        #expect(ShareComposer.compose(texts: ["  ", "一样", "一样"], links: []) == "一样")
        #expect(SheetPreview(text: "[一篇文章](https://example.com)").title == "一篇文章")
    }

    @Test func 没标题的网址_用网站名加路径当标题() {
        #expect(ShareComposer.fallbackTitle(for: URL(string: "https://www.apple.com/iphone-18-pro/")!) == "apple.com/iphone-18-pro")
        #expect(ShareComposer.fallbackTitle(for: URL(string: "https://example.com")!) == "example.com")
        #expect(ShareComposer.fallbackTitle(for: URL(string: "http://localhost:8765/news/a.html")!) == "localhost/news/a")
        #expect(ShareComposer.fallbackTitle(for: URL(string: "https://example.com/v1.2/readme.md")!) == "example.com/v1.2/readme.md")
        #expect(ShareComposer.fallbackTitle(for: URL(string: "https://zh.wikipedia.org/wiki/%E5%B0%8F%E8%AF%B4?x=1#a")!) == "zh.wikipedia.org/wiki/小说")
        let long = URL(string: "https://example.com/" + String(repeating: "a", count: 100))!
        #expect(ShareComposer.fallbackTitle(for: long).count == 81)
        // 标题和网址一样也当没标题
        let url = URL(string: "https://www.apple.com/iphone-18-pro/")!
        #expect(ShareComposer.compose(texts: [], links: [(url, url.absoluteString)]) == "[apple.com/iphone-18-pro](https://www.apple.com/iphone-18-pro/)")
        #expect(ShareComposer.cleanTitle("  iPhone 18 Pro\n  - Apple  ") == "iPhone 18 Pro - Apple")
        #expect(ShareComposer.cleanTitle(" \n ") == nil)
    }

    @Test func 网页上选中的字_接在网址后面写成引用() {
        let url = URL(string: "https://example.com/a")!
        #expect(ShareComposer.compose(texts: [], links: [(url, "一篇文章")], quotes: ["第一段\n\n第二段"])
                == "[一篇文章](https://example.com/a)\n\n> 第一段\n>\n> 第二段")
    }

    @Test func 列表摘要_尖括号网址只留网址() {
        #expect(SheetPreview(text: "<https://www.apple.com/iphone/>\n看看 <mailto:a@b.c> 和 <br>").title == "https://www.apple.com/iphone/")
        #expect(SheetPreview(text: "x\n看看 <mailto:a@b.c> 和 a<b").excerpt == "看看 mailto:a@b.c 和 a<b")
    }

    @Test func 存进指定的组_文件名跟第一行_图片接在后面() throws {
        let novel = try store.createFolder(in: root, name: "小说")
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let url = try store.saveShared(ShareDraft(text: "# 摘抄\n\n一段话", images: [.init(data: png, ext: "png")], group: "小说"))
        #expect(url.deletingLastPathComponent().lastPathComponent == novel.lastPathComponent)
        #expect(url.lastPathComponent == "摘抄.md")
        let text = try read(url)
        #expect(text.hasPrefix("# 摘抄\n\n一段话\n\n![](assets/图片-"))
        let path = String(text.split(separator: "(").last!.dropLast())
        #expect(try Data(contentsOf: novel.appendingPathComponent(path)) == png)
    }

    @Test func 组找不到或归档了_放进收件箱_只有图片也能存() throws {
        let p = try store.createProject(name: "收起来的", info: ProjectInfo(archived: true))
        let a = try store.saveShared(ShareDraft(text: "x", group: "没有这个组"))
        let b = try store.saveShared(ShareDraft(text: "y", group: p.lastPathComponent))
        #expect(a.deletingLastPathComponent().lastPathComponent == "收件箱")
        #expect(b.deletingLastPathComponent().lastPathComponent == "收件箱")
        let c = try store.saveShared(ShareDraft(text: "", images: [.init(data: Data([1, 2]), ext: "jpg")]))
        #expect(c.lastPathComponent == "分享的图片.md")
        #expect(try read(c).hasPrefix("![](assets/图片-"))
        #expect(ShareDraft(text: " \n").isEmpty)
    }

    @Test func 先排队_App打开时放进文稿库_放好的删掉() throws {
        let container = FileManager.default.temporaryDirectory.appendingPathComponent("folio-group-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: container) }
        _ = try store.createFolder(in: root, name: "摘抄")
        try ShareQueue.enqueue(ShareDraft(text: "第一份", group: "摘抄"), in: container, now: Date(timeIntervalSince1970: 1))
        try ShareQueue.enqueue(ShareDraft(text: "第二份", images: [.init(data: Data([7]), ext: "PNG")]), in: container, now: Date(timeIntervalSince1970: 2))
        #expect(ShareQueue.pending(in: container).count == 2)
        let created = ShareQueue.drain(into: store, from: container)
        #expect(created.map(\.lastPathComponent).sorted() == ["第一份.md", "第二份.md"])
        #expect(created.contains { $0.deletingLastPathComponent().lastPathComponent == "摘抄" })
        #expect(ShareQueue.pending(in: container).isEmpty)
        let second = created.first { $0.lastPathComponent == "第二份.md" }!
        #expect(try read(second).contains("![](assets/图片-"))
        #expect(try read(second).contains(".png)"))
    }
}
