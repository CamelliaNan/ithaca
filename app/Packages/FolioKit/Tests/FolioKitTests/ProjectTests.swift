import Foundation
import Testing
@testable import FolioKit

@Suite("项目")
struct ProjectTests {
    let root: URL
    let store: LibraryStore

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("folio-project-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = LibraryStore(root: root)
    }

    func write(_ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func read(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func order(_ folder: URL) throws -> [String] {
        let c = try LibraryScanner.contents(of: folder)
        return c.folders.map { $0.lastPathComponent + "/" } + c.sheets.map(\.lastPathComponent)
    }

    @Test func 侧栏拖动排序_分组排到目标前面_项目栏按名字记_改名跟着改() throws {
        let a = try store.createFolder(in: root, name: "甲")
        let b = try store.createFolder(in: root, name: "乙")
        let c = try store.createFolder(in: root, name: "丙")
        #expect(try order(root) == ["甲/", "乙/", "丙/"])
        try store.moveFolder(c, before: a)
        #expect(try order(root) == ["丙/", "甲/", "乙/"])
        try store.moveFolder(a, before: b)   // 已经在前面：位置不变
        #expect(try order(root) == ["丙/", "甲/", "乙/"])
        // 不同层的不管
        let sub = try store.createFolder(in: a, name: "子")
        try store.moveFolder(sub, before: b)
        #expect(try order(root) == ["丙/", "甲/", "乙/"])

        #expect(store.projectOrder().isEmpty)
        try store.setProjectOrder(["公司项目", "乙", "甲"])
        #expect(store.projectOrder() == ["公司项目", "乙", "甲"])
        let renamed = try store.renameFolder(b, to: "乙二")
        #expect(renamed.lastPathComponent == "乙二")
        #expect(store.projectOrder() == ["公司项目", "乙二", "甲"])
        try store.setProjectOrder([])
        #expect(store.projectOrder().isEmpty)
    }

    @Test func 分组放进别的组_插到指定位置_链接跟着改_不能放进自己() throws {
        let a = try store.createFolder(in: root, name: "甲")
        let b = try store.createFolder(in: root, name: "乙")
        let b1 = try store.createFolder(in: b, name: "乙一")
        try write("甲/稿.md", "# 稿\n\n看[乙一那篇](../乙/乙一/那篇.md)")
        try write("乙/乙一/那篇.md", "# 那篇\n\n回[稿](../../甲/稿.md)")
        // 甲放进乙，排在乙一前面
        let moved = try store.moveFolder(a, into: b, at: 0)
        #expect(moved.standardizedFileURL == b.appendingPathComponent("甲", isDirectory: true).standardizedFileURL)
        #expect(try order(b) == ["甲/", "乙一/"])
        #expect(try order(root) == ["乙/"])
        #expect(try read("乙/甲/稿.md").contains("(../乙一/那篇.md)"))
        #expect(try read("乙/乙一/那篇.md").contains("(../甲/稿.md)"))
        // 同一个父组里换位置
        try store.moveFolder(moved, into: b, at: nil)
        #expect(try order(b) == ["乙一/", "甲/"])
        // 不能放进自己 / 自己的子组
        #expect(try store.moveFolder(b, into: b1, at: nil).standardizedFileURL == b.standardizedFileURL)
        #expect(FileManager.default.fileExists(atPath: b1.path))
    }

    @Test func 外部文件夹整个搬进文稿库的组_外面不留folio_json() throws {
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("folio-outside-\(UUID().uuidString)", isDirectory: true)
        let mount = outside.appendingPathComponent("工作", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        try "# 周报".write(to: mount.appendingPathComponent("周报.md"), atomically: true, encoding: .utf8)
        let target = try store.createFolder(in: root, name: "笔记")
        let moved = try LibraryStore(root: mount).moveFolder(mount, into: target, at: 0)
        #expect(moved.standardizedFileURL == target.appendingPathComponent("工作", isDirectory: true).standardizedFileURL)
        #expect(FileManager.default.fileExists(atPath: moved.appendingPathComponent("周报.md").path))
        #expect(!FileManager.default.fileExists(atPath: mount.path))
        #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent(".folio.json").path))
        #expect(try order(target) == ["工作/"])
        try? FileManager.default.removeItem(at: outside)
    }

    @Test func 外部文件夹挂进来的根自己是项目() throws {
        // 把外部文件夹拖进「项目」，文件夹不动，项目信息记在它自己的 .folio.json
        try write("第一章.md", "# 第一章")
        let sub = try store.createFolder(in: root, name: "资料")
        #expect(store.projectFolder(containing: root.appendingPathComponent("第一章.md")) == nil)
        try store.setProject(ProjectInfo(icon: "briefcase"), for: root)
        #expect(store.projectFolder(containing: root.appendingPathComponent("第一章.md"))?.standardizedFileURL == root.standardizedFileURL)
        #expect(store.projectFolder(containing: sub)?.standardizedFileURL == root.standardizedFileURL)
        #expect(store.projectFolder(containing: root)?.standardizedFileURL == root.standardizedFileURL)
        try store.setProject(ProjectInfo(archived: true), for: root)
        #expect(store.isArchived(sub))
    }

    @Test func 设为项目_记在组自己那里_别的设置不丢() throws {
        let novel = try store.createFolder(in: root, name: "长篇")
        try store.setGroupGoal(GroupGoal(target: 100_000, metric: .words, kind: .atLeast, daily: false, deadline: nil, skippedWeekdays: []), for: novel)
        #expect(store.project(of: novel) == nil)
        try store.setProject(ProjectInfo(icon: "moon.stars", color: .purple), for: novel)
        #expect(store.project(of: novel) == ProjectInfo(icon: "moon.stars", color: .purple))
        #expect(store.groupGoal(of: novel)?.target == 100_000)
        try store.setProject(nil, for: novel)
        #expect(store.project(of: novel) == nil)
        #expect(store.groupGoal(of: novel)?.target == 100_000)
    }

    @Test func 在哪个项目里_归档只读() throws {
        let novel = try store.createFolder(in: root, name: "长篇")
        let notes = try store.createFolder(in: root, name: "笔记")
        try write("长篇/第一卷/第一章.md", "# 第一章")
        try write("笔记/随手.md", "x")
        try write("根上的.md", "x")
        try store.setProject(ProjectInfo(), for: novel)
        let chapter = root.appendingPathComponent("长篇/第一卷/第一章.md")
        #expect(store.projectFolder(containing: chapter)?.lastPathComponent == "长篇")
        #expect(store.projectFolder(containing: novel)?.lastPathComponent == "长篇")
        #expect(store.projectFolder(containing: root.appendingPathComponent("笔记/随手.md")) == nil)
        #expect(store.projectFolder(containing: notes) == nil)
        #expect(store.projectFolder(containing: root.appendingPathComponent("根上的.md")) == nil)
        #expect(!store.isArchived(chapter))
        try store.setProject(ProjectInfo(archived: true), for: novel)
        #expect(store.isArchived(chapter))
        #expect(store.archivedProjects().map(\.lastPathComponent) == ["长篇"])
        #expect(store.foldersOutsideGlobalLists().map(\.lastPathComponent) == ["长篇"])
        // 都在这台设备上：没有在等 iCloud 的
        #expect(store.foldersAwaitingSettings().isEmpty)
    }

    @Test func 私密组_标在组上_全局列表不算它() throws {
        let novel = try store.createFolder(in: root, name: "小说")
        let secret = try store.createFolder(in: novel, name: "假期写的")
        _ = try store.createSheet(in: secret, text: "# 秘密\n\n")
        #expect(store.isPrivate(secret) == false)
        try store.setPrivate(true, for: secret)
        #expect(store.isPrivate(secret))
        #expect(store.privateFolders().map { $0.resolvingSymlinksInPath().path } == [secret.resolvingSymlinksInPath().path])
        #expect(store.isInPrivate(secret.appendingPathComponent("秘密.md")))
        #expect(!store.isInPrivate(novel))
        #expect(store.foldersOutsideGlobalLists().map { $0.resolvingSymlinksInPath().path } == [secret.resolvingSymlinksInPath().path])
        try store.setPrivate(false, for: secret)
        #expect(store.privateFolders().isEmpty)
        #expect(store.readManifest(secret)["private"] == nil)
    }

    @Test func 全局列表不算模板组() throws {
        let p = try store.createProject(name: "长篇", info: ProjectInfo(), template: .novel)
        _ = try store.createProject(name: "空的", info: ProjectInfo())
        _ = try store.createFolder(in: root, name: "模板")   // 笔记区里叫「模板」的普通组不算
        #expect(store.foldersOutsideGlobalLists() == [p.appendingPathComponent("模板", isDirectory: true)])
    }

    @Test func 按模板新建_分组文稿和顺序都对() throws {
        _ = try store.createFolder(in: root, name: "笔记")
        let p = try store.createProject(name: "我的小说", info: ProjectInfo(icon: "book.closed", color: .blue), template: .novel)
        #expect(store.project(of: p)?.color == .blue)
        #expect(try order(root) == ["笔记/", "我的小说/"])
        #expect(try order(p) == ["正文/", "人物/", "设定/", "模板/", "简介.md", "大纲.md"])
        #expect(try order(p.appendingPathComponent("模板")) == ["章节.md", "人物卡.md"])
        #expect(try read("我的小说/正文/第一卷/第一章.md") == "# 第一章\n\n")
        #expect(store.templateGroup(of: p)?.lastPathComponent == "模板")
        // 长篇四层：设定里三篇建好就标成背景设定 / 剧情线 / 角色设定与状态（标在各篇自己身上），同时是素材
        #expect(store.aiRoles(of: p).isEmpty)
        let chapter = p.appendingPathComponent("正文/第一卷/第一章.md")
        #expect(store.aiRoleSheets(for: chapter).mapValues { $0.map(\.lastPathComponent) }
                == ["background": ["背景设定.md"], "storyline": ["剧情线.md"], "characters": ["角色设定与状态.md"]])
        #expect(try order(p.appendingPathComponent("设定")) == ["背景设定.md", "剧情线.md", "角色设定与状态.md"])
        #expect(store.sheetMeta(p.appendingPathComponent("设定/剧情线.md"))["material"] as? Bool == true)
        #expect(store.sheetMeta(p.appendingPathComponent("简介.md"))["material"] == nil)
        #expect(store.isTemplate(p.appendingPathComponent("模板/章节.md")))
        #expect(!store.isTemplate(p.appendingPathComponent("正文/第一卷/第一章.md")))

        let blank = try store.createProject(name: "空的", info: ProjectInfo())
        #expect(try order(blank).isEmpty)
        #expect(store.templateGroup(of: blank) == nil)
    }

    @Test func 短篇模板_平铺四篇_三篇是设定篇() throws {
        let p = try store.createProject(name: "短篇-新篇", info: ProjectInfo(), template: .short)
        #expect(try order(p) == ["正文.md", "大纲.md", "人物.md", "设定.md"])
        #expect(store.templateGroup(of: p) == nil)
        #expect(try read("短篇-新篇/正文.md") == "# 标题\n\n")
        #expect(store.aiRoleSheets(for: p.appendingPathComponent("正文.md")).mapValues { $0.map(\.lastPathComponent) }
                == ["background": ["设定.md"], "storyline": ["大纲.md"], "characters": ["人物.md"]])
        #expect(store.sheetMeta(p.appendingPathComponent("大纲.md"))["material"] as? Bool == true)
        #expect(store.sheetMeta(p.appendingPathComponent("正文.md"))["material"] == nil)
        #expect(try read("短篇-新篇/大纲.md").hasSuffix("## 已写到\n\n"))
    }

    @Test func 设定篇_每种可以几篇_离正文近的优先_跟着改名走() throws {
        let p = try store.createProject(name: "小说", info: ProjectInfo())
        // 一个项目里两个故事：琉璃有自己的设定，司凤没有
        try write("小说/琉璃/1/第一章.md", "# 第一章\n")
        try write("小说/琉璃/1/剧情线.md", "# 剧情线\n")
        try write("小说/琉璃/1/角色设定.md", "# 角色设定\n")
        try write("小说/琉璃/1/身体状态.md", "# 身体状态\n")
        try write("小说/琉璃/2/第二章.md", "# 第二章\n")
        try write("小说/司凤/开头.md", "# 开头\n")
        let dir = p.appendingPathComponent("琉璃/1")
        try store.setAIRole("storyline", for: dir.appendingPathComponent("剧情线.md"))
        try store.setAIRole("characters", for: dir.appendingPathComponent("角色设定.md"))
        try store.setAIRole("characters", for: dir.appendingPathComponent("身体状态.md"))
        #expect(store.sheetMeta(dir.appendingPathComponent("身体状态.md"))["material"] as? Bool == true)
        #expect(LibraryIndex.entries(in: root).first { $0.url.lastPathComponent == "剧情线.md" }?.meta.aiRole == "storyline")

        // 每种里的先后跟组里的顺序走，这里只比有哪几篇
        let names = { (sheet: URL) in store.aiRoleSheets(for: sheet).mapValues { Set($0.map(\.lastPathComponent)) } }
        let mine: [String: Set<String>] = ["storyline": ["剧情线.md"], "characters": ["角色设定.md", "身体状态.md"]]
        #expect(names(dir.appendingPathComponent("第一章.md")) == mine)
        // 同一个故事的下一组：往上一层（琉璃）找到
        #expect(names(p.appendingPathComponent("琉璃/2/第二章.md")) == mine)
        // 司凤自己有了设定，就不用琉璃的
        try write("小说/司凤/设定.md", "# 设定\n")
        try store.setAIRole("background", for: p.appendingPathComponent("司凤/设定.md"))
        #expect(names(p.appendingPathComponent("司凤/开头.md")) == ["background": ["设定.md"]])

        // 改名：标记跟着走
        let renamed = try store.renameSheetToTitle(dir.appendingPathComponent("身体状态.md"), title: "此刻状态")
        #expect(store.sheetMeta(renamed)["aiRole"] as? String == "characters")
        #expect(names(dir.appendingPathComponent("第一章.md"))["characters"] == ["角色设定.md", "此刻状态.md"] as Set)

        // 不当了：素材也去掉
        try store.setAIRole(nil, for: dir.appendingPathComponent("剧情线.md"))
        #expect(store.sheetMeta(dir.appendingPathComponent("剧情线.md")).isEmpty)
        #expect(names(dir.appendingPathComponent("第一章.md"))["storyline"] == nil)
    }

    @Test func 旧版组上的设定_照样认_改设定时搬到各篇身上() throws {
        let p = try store.createProject(name: "长篇", info: ProjectInfo())
        try write("长篇/正文/第一章.md", "# 第一章\n")
        try write("长篇/设定/故事线.md", "# 故事线\n")
        try write("长篇/设定/角色状态.md", "# 角色状态\n")
        try store.editManifest(p) { $0["aiRoles"] = ["storyline": "设定/故事线.md", "characters": "设定/角色状态.md", "background": "设定/没了.md"] }
        let chapter = p.appendingPathComponent("正文/第一章.md")
        #expect(store.aiRoleSheets(for: chapter).mapValues { $0.map(\.lastPathComponent) } == ["storyline": ["故事线.md"], "characters": ["角色状态.md"]])
        try store.migrateAIRoles(under: p)
        #expect(store.aiRoles(of: p).isEmpty)
        #expect(store.sheetMeta(p.appendingPathComponent("设定/故事线.md"))["aiRole"] as? String == "storyline")
        #expect(store.aiRoleSheets(for: chapter).mapValues { $0.map(\.lastPathComponent) } == ["storyline": ["故事线.md"], "characters": ["角色状态.md"]])
    }

    @Test func 复制项目_排在后面_不带历史和归档_链接指向副本() throws {
        let p = try store.createProject(name: "长篇", info: ProjectInfo(archived: true), template: .novel)
        _ = try store.createFolder(in: root, name: "笔记")
        try write("长篇/正文/第一卷/第一章.md", "# 第一章\n\n见[人物](../../人物/主角.md)\n\n![图](assets/a.png)")
        try write("长篇/正文/第一卷/assets/a.png", "png")
        try store.editManifest(p) { $0["history"] = ["2026-10-08": ["words": 3]] }
        let copy = try store.duplicateProject(p)
        #expect(copy.lastPathComponent == "长篇 副本")
        #expect(try order(root) == ["长篇/", "长篇 副本/", "笔记/"])
        #expect(store.project(of: copy)?.archived == false)
        #expect(store.project(of: p)?.archived == true)
        #expect(store.readManifest(copy)["history"] == nil)
        #expect(store.readManifest(p)["history"] != nil)
        #expect(try read("长篇 副本/正文/第一卷/第一章.md").contains("](../../人物/主角.md)"))
        #expect(FileManager.default.fileExists(atPath: copy.appendingPathComponent("正文/第一卷/assets/a.png").path))
        // assets 里不多出一个 .folio.json
        #expect(!FileManager.default.fileExists(atPath: copy.appendingPathComponent("正文/第一卷/assets/.folio.json").path))
    }

    @Test func 从模板新建_拷到最前面_图片还指向模板那份() throws {
        let p = try store.createProject(name: "长篇", info: ProjectInfo(), template: .novel)
        try write("长篇/模板/人物卡.md", "# 人物名\n\n![头像](assets/face.png)")
        try write("长篇/模板/assets/face.png", "png")
        try store.updateSheetMeta(p.appendingPathComponent("模板/人物卡.md")) { $0["keywords"] = ["人物"] }
        let people = p.appendingPathComponent("人物", isDirectory: true)
        let copy = try store.copySheet(p.appendingPathComponent("模板/人物卡.md"), to: people)
        #expect(copy.lastPathComponent == "人物卡.md")
        #expect(try order(people) == ["人物卡.md", "主角.md"])
        #expect(try read("长篇/人物/人物卡.md") == "# 人物名\n\n![头像](../模板/assets/face.png)")
        #expect(SheetMeta(store.sheetMeta(copy)).keywords == ["人物"])
        // 模板本身不动
        #expect(try read("长篇/模板/人物卡.md") == "# 人物名\n\n![头像](assets/face.png)")
        let again = try store.copySheet(p.appendingPathComponent("模板/人物卡.md"), to: people)
        #expect(again.lastPathComponent == "人物卡 (2).md")
    }

    @Test func 打包再导入_一模一样_重名编号() throws {
        let p = try store.createProject(name: "长篇", info: ProjectInfo(icon: "leaf", color: .green), template: .novel)
        try write("长篇/正文/第一卷/assets/a.png", "png-bytes")
        let zip = try store.zipFolder(p)

        let other = FileManager.default.temporaryDirectory.appendingPathComponent("folio-project-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: other) }
        let otherStore = LibraryStore(root: other)
        let imported = try otherStore.importProject(zip: zip)
        #expect(imported.lastPathComponent == "长篇")
        #expect(otherStore.project(of: imported) == ProjectInfo(icon: "leaf", color: .green))
        #expect(try order(imported) == ["正文/", "人物/", "设定/", "模板/", "简介.md", "大纲.md"])
        #expect(try String(contentsOf: imported.appendingPathComponent("正文/第一卷/第一章.md"), encoding: .utf8) == "# 第一章\n\n")
        #expect(try Data(contentsOf: imported.appendingPathComponent("正文/第一卷/assets/a.png")) == Data("png-bytes".utf8))
        // 再导一次：重名编号，排在后面
        let second = try otherStore.importProject(zip: zip)
        #expect(second.lastPathComponent == "长篇 (2)")
        #expect(try order(other) == ["长篇/", "长篇 (2)/"])
    }

    @Test func 访达压缩的包也认_没设过的设成项目() throws {
        let src = FileManager.default.temporaryDirectory.appendingPathComponent("folio-src-\(UUID().uuidString)", isDirectory: true)
        let folder = src.appendingPathComponent("散文集", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("春"), withIntermediateDirectories: true)
        try "# 春天\n\n她说：花开了。".write(to: folder.appendingPathComponent("春/春天.md"), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: src) }
        let zipURL = src.appendingPathComponent("散文集.zip")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", folder.path, zipURL.path]
        try p.run()
        p.waitUntilExit()

        let imported = try store.importProject(zip: Data(contentsOf: zipURL))
        #expect(imported.lastPathComponent == "散文集")
        #expect(store.project(of: imported) == ProjectInfo())
        #expect(try read("散文集/春/春天.md") == "# 春天\n\n她说：花开了。")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("散文集/__MACOSX").path))
    }

    @Test func 包里有跑出去的路径_整个不收() throws {
        var zip = ZipWriter()
        zip.add("坏/正常.md", "x")
        zip.add("坏/../../逃出去.md", "x")
        #expect(throws: ZipReader.Failure.self) { try store.importProject(zip: zip.archive()) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).filter { !$0.hasPrefix(".") }.isEmpty)
        #expect(throws: ZipReader.Failure.notZip) { try ZipReader.entries(Data("不是 zip".utf8)) }
    }
}
