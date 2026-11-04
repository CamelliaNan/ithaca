#if DEBUG
import AppIntents
import FolioKit
import Foundation

/// 调试：启动参数 -FolioIntentSelfTest 时把每个快捷指令动作在 App 里跑一遍（用 -FolioLibraryPath 指的测试文库），
/// 结果写进调试日志，跑完退出。系统那一半（快捷指令里看不看得到）另外在「快捷指令」App 里看。
@MainActor
enum IntentSelfTest {
    static func run(core: LibraryCore, lock: AppLock) async {
        func log(_ s: String) { DebugLog.write("selftest: \(s)") }
        func expectError(_ name: String, _ body: () async throws -> Void) async {
            do {
                try await body()
                log("✘ \(name)：应该出错却没出错")
            } catch {
                log("✔ \(name)：\(error.localizedDescription)")
            }
        }
        do {
            let groups = try await GroupQuery().suggestedEntities()
            log("分组 \(groups.count) 个，前几个：\(groups.prefix(4).map(\.id))")
            guard let inbox = groups.first(where: { $0.id == "收件箱" }) else { log("✘ 没有收件箱"); exit(1) }

            var new = NewSheetIntent()
            new.text = "# 快捷指令测试\n\n第一段。"
            new.group = inbox
            new.keywords = ["测试", " 快捷指令 "]
            new.material = true
            let created = try await new.perform().value!
            log("新建：\(created.id) 标题「\(created.title)」关键词 \(created.keywords) 分组「\(created.group)」")

            var append = AppendToSheetIntent()
            append.sheet = created
            append.text = "末尾加的。"
            append.position = .end
            _ = try await append.perform()
            append.text = "开头加的。"
            append.position = .begin
            _ = try await append.perform()

            var read = ReadSheetIntent()
            read.sheet = created
            let text = try await read.perform().value!
            log("读取：\(text.debugDescription)")

            var find = FindSheetsIntent()
            find.query = "快捷指令测试"
            find.limit = 5
            log("查找：\(try await find.perform().value!.map(\.id))")
            log("按名字选：\(try await SheetQuery().entities(matching: "快捷指令").map(\.id))")
            log("按 id 取回：\(try await SheetQuery().entities(for: [created.id, "没有这篇"]).map(\.title))")
            log("最近改的：\(try await SheetQuery().suggestedEntities().prefix(3).map(\.id))")

            var group = NewGroupIntent()
            group.name = "快捷指令测试组"
            group.parent = inbox
            let g = try await group.perform().value!
            log("新建分组：\(g.id)（在「\(g.parent)」里）")

            // 导入文件：Word 转过来；认不得的报错
            var imp = ImportFileIntent()
            imp.file = IntentFile(data: DocxWriter(style: .plain, title: "t").data(markdown: "# 导入文件测试\n\n**粗体**的一段。"), filename: "导入文件测试.docx")
            imp.group = inbox
            let imported = try await imp.perform().value!
            var readImported = ReadSheetIntent()
            readImported.sheet = imported
            log("导入文件：\(imported.id) 正文 \(try await readImported.perform().value!.debugDescription)")
            imp.file = IntentFile(data: Data("x".utf8), filename: "a.pdf")
            await expectError("导入认不得的文件") { _ = try await imp.perform() }

            // 归档了的项目里写不了
            let root = try core.libraryRoot()
            let store = LibraryStore(root: root)
            let p = try store.createProject(name: "快捷指令归档测试", info: ProjectInfo(archived: true), template: .novel)
            let archivedGroup = GroupEntity(url: p.appendingPathComponent("人物", isDirectory: true), core: core)
            new.group = archivedGroup
            await expectError("往归档的项目里新建") { _ = try await new.perform() }
            append.sheet = SheetEntity(url: p.appendingPathComponent("简介.md"), core: core)
            await expectError("往归档的项目里追加") { _ = try await append.perform() }
            log("分组里列不列归档的：\(try await GroupQuery().suggestedEntities().contains { $0.id.hasPrefix("快捷指令归档测试") })")

            // 锁着时读不了
            let wasEnabled = lock.enabled
            lock.enabled = true
            lock.lock()
            await expectError("锁着时读取") { _ = try await read.perform() }
            lock.enabled = wasEnabled

            // 找不到的
            append.sheet = SheetEntity(id: "没有这篇", title: "", group: "", keywords: [], modified: .now)
            await expectError("追加到不存在的") { _ = try await append.perform() }
            log("完")
        } catch {
            log("✘ 出错：\(error.localizedDescription)")
        }
        exit(0)
    }
}
#endif
