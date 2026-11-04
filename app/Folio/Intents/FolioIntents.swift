import AppIntents
import FolioKit
import Foundation

// 快捷指令动作（Ulysses §8.2）：新建文稿、追加到文稿、新建分组、读取文稿、查找文稿、打开文稿 / 分组、在 Folio 里搜索。
// 文稿、分组在快捷指令里是可以选的东西（AppEntity），id 是相对文稿库的路径，和 folio:// 的 targetId 一样。
// 执行用和 folio:// 共用的那几个（ExternalActions）：写完开着的编辑器跟着换，归档了的项目里不能写，锁着时不往外读正文。

/// App 里那份文稿库（FolioApp 启动时放进 LibraryCore.shared；快捷指令在后台把 Folio 叫起来时也先走 FolioApp 的 init）。
@MainActor
func folioLibrary() throws -> LibraryCore {
    guard let core = LibraryCore.shared else { throw FolioActionError.noLibrary }
    return core
}

// MARK: - 文稿

struct SheetEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "文稿")
    static let defaultQuery = SheetQuery()

    let id: String
    @Property(title: "标题") var title: String
    @Property(title: "所在分组") var group: String
    @Property(title: "关键词") var keywords: [String]
    @Property(title: "修改日期") var modified: Date

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(group)")
    }

    init(id: String, title: String, group: String, keywords: [String], modified: Date) {
        self.id = id
        self.title = title
        self.group = group
        self.keywords = keywords
        self.modified = modified
    }

    @MainActor
    init(url: URL, core: LibraryCore) {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        self.init(url: url, meta: core.meta(for: url), modified: modified, core: core)
    }

    @MainActor
    init(url: URL, meta: SheetMeta, modified: Date, core: LibraryCore) {
        let title = SheetPreview(text: LibraryModel.readPrefix(url)).title
        self.init(id: core.identifier(of: url), title: title.isEmpty ? url.deletingPathExtension().lastPathComponent : title,
                  group: core.relativeFolder(of: url), keywords: meta.keywords, modified: modified)
    }
}

struct SheetQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [SheetEntity.ID]) async throws -> [SheetEntity] {
        let core = try folioLibrary()
        return identifiers.compactMap { id in (try? core.sheet(id)).map { SheetEntity(url: $0, core: core) } }
    }

    /// 选文稿时先列最近改过的（归档了的项目、模板不算）。
    @MainActor
    func suggestedEntities() async throws -> [SheetEntity] {
        let core = try folioLibrary()
        guard let root = core.root else { return [] }
        return LibraryModel.activeEntries(root).prefix(30).map { SheetEntity(url: $0.url, meta: $0.meta, modified: $0.modified, core: core) }
    }

    /// 按文件名找（文件名跟着第一行走，就是标题）。
    @MainActor
    func entities(matching string: String) async throws -> [SheetEntity] {
        let core = try folioLibrary()
        guard let root = core.root else { return [] }
        let terms = LibrarySearch.terms(string)
        guard !terms.isEmpty else { return try await suggestedEntities() }
        return LibraryModel.activeEntries(root)
            .filter { e in
                let name = e.url.deletingPathExtension().lastPathComponent
                return terms.allSatisfy { name.localizedCaseInsensitiveContains($0) }
            }
            .prefix(50)
            .map { SheetEntity(url: $0.url, meta: $0.meta, modified: $0.modified, core: core) }
    }
}

// MARK: - 分组

struct GroupEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "分组")
    static let defaultQuery = GroupQuery()

    let id: String
    @Property(title: "名字") var name: String
    /// 上一级（显示用，「小说 › 卷一」）
    var parent: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(parent)")
    }

    init(id: String, name: String, parent: String) {
        self.id = id
        self.parent = parent
        self.name = name
    }

    @MainActor
    init(url: URL, core: LibraryCore) {
        self.init(id: core.identifier(of: url), name: url.lastPathComponent, parent: core.relativeFolder(of: url))
    }
}

struct GroupQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [GroupEntity.ID]) async throws -> [GroupEntity] {
        let core = try folioLibrary()
        return identifiers.compactMap { id in (try? core.folder(id)).map { GroupEntity(url: $0, core: core) } }
    }

    @MainActor
    func suggestedEntities() async throws -> [GroupEntity] {
        let core = try folioLibrary()
        return allGroups(core).map { GroupEntity(url: $0, core: core) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [GroupEntity] {
        let core = try folioLibrary()
        let terms = LibrarySearch.terms(string)
        return allGroups(core)
            .filter { url in terms.allSatisfy { url.lastPathComponent.localizedCaseInsensitiveContains($0) } }
            .map { GroupEntity(url: $0, core: core) }
    }

    /// 文稿库里所有的组，按侧栏的顺序；归档了的项目不列（里面不能写）。
    @MainActor
    private func allGroups(_ core: LibraryCore) -> [URL] {
        guard let root = core.root else { return [] }
        let archived = Set(LibraryStore(root: root).archivedProjects().map(\.standardizedFileURL))
        func walk(_ folder: URL) -> [URL] {
            let subs = (try? LibraryScanner.contents(of: folder).folders) ?? []
            return subs.filter { !archived.contains($0.standardizedFileURL) }.flatMap { [$0] + walk($0) }
        }
        return walk(root)
    }
}

enum InsertPosition: String, AppEnum {
    case begin, end

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "位置")
    static let caseDisplayRepresentations: [InsertPosition: DisplayRepresentation] = [.begin: "开头", .end: "末尾"]

    var folio: FolioURL.Position { self == .begin ? .begin : .end }
}

// MARK: - 动作

struct NewSheetIntent: AppIntent {
    static let title: LocalizedStringResource = "新建文稿"
    static let description = IntentDescription("在 Ithaca 里新建一篇文稿，文件名跟着第一行走。不选分组就放进收件箱。")

    @Parameter(title: "内容", inputOptions: String.IntentInputOptions(multiline: true), requestValueDialog: "要写什么？")
    var text: String
    @Parameter(title: "分组", description: "不选就放进收件箱")
    var group: GroupEntity?
    @Parameter(title: "关键词")
    var keywords: [String]?
    @Parameter(title: "标成素材", default: false)
    var material: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("新建文稿「\(\.$text)」，放进\(\.$group)") {
            \.$keywords
            \.$material
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<SheetEntity> {
        let core = try folioLibrary()
        let folder = try group.map { try core.folder($0.id) }
        let url = try core.createSheet(text: text, in: folder, keywords: keywords ?? [], material: material)
        DebugLog.write("intent new sheet: \(core.identifier(of: url))")
        return .result(value: SheetEntity(url: url, core: core))
    }
}

struct AppendToSheetIntent: AppIntent {
    static let title: LocalizedStringResource = "追加到文稿"
    static let description = IntentDescription("把一段字加到一篇文稿的开头或末尾，另起一行。那篇正开着的话，编辑器里马上看得到。")

    @Parameter(title: "文稿")
    var sheet: SheetEntity
    @Parameter(title: "内容", inputOptions: String.IntentInputOptions(multiline: true), requestValueDialog: "要加什么？")
    var text: String
    @Parameter(title: "位置", default: .end)
    var position: InsertPosition

    static var parameterSummary: some ParameterSummary {
        Summary("把「\(\.$text)」加到\(\.$sheet)的\(\.$position)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<SheetEntity> {
        let core = try folioLibrary()
        let url = try core.sheet(sheet.id)
        try core.insert(text, into: url, at: position.folio)
        DebugLog.write("intent append: \(sheet.id)")
        return .result(value: SheetEntity(url: url, core: core))
    }
}

struct NewGroupIntent: AppIntent {
    static let title: LocalizedStringResource = "新建分组"
    static let description = IntentDescription("在 Ithaca 里新建一个分组。不选放在哪就放在文稿库最外层。")

    @Parameter(title: "名字", requestValueDialog: "分组叫什么？")
    var name: String
    @Parameter(title: "放在", description: "不选就放在文稿库最外层")
    var parent: GroupEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("新建分组「\(\.$name)」，放在\(\.$parent)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<GroupEntity> {
        let core = try folioLibrary()
        let url = try core.createGroup(name: name, in: try parent.map { try core.folder($0.id) })
        return .result(value: GroupEntity(url: url, core: core))
    }
}

struct ReadSheetIntent: AppIntent {
    static let title: LocalizedStringResource = "读取文稿"
    static let description = IntentDescription("取出一篇文稿的全文（Markdown）。Ithaca 开着密码锁、现在锁着时读不了，先打开 Ithaca 解锁。")

    @Parameter(title: "文稿")
    var sheet: SheetEntity

    static var parameterSummary: some ParameterSummary {
        Summary("读取\(\.$sheet)")
    }


    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let core = try folioLibrary()
        return .result(value: try core.readSheet(core.sheet(sheet.id), lock: AppLock.shared))
    }
}

struct FindSheetsIntent: AppIntent {
    static let title: LocalizedStringResource = "查找文稿"
    static let description = IntentDescription("在整个文稿库里找含有这些字的文稿（标题里有的排前面）。几个词用空格隔开，每个都要有。")

    @Parameter(title: "要找的字", requestValueDialog: "找什么？")
    var query: String
    @Parameter(title: "最多几篇", default: 20, inclusiveRange: (1, 200))
    var limit: Int

    static var parameterSummary: some ParameterSummary {
        Summary("查找含有「\(\.$query)」的文稿") {
            \.$limit
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[SheetEntity]> {
        let core = try folioLibrary()
        let root = try core.libraryRoot()
        let (query, limit) = (query, limit)
        let hits = await Task.detached(priority: .userInitiated) {
            LibrarySearch.search(query, in: LibraryModel.activeEntries(root).map(\.url), limit: limit) { ContentCache.shared.text(of: $0) }
        }.value
        return .result(value: hits.map { SheetEntity(url: $0.url, core: core) })
    }
}

struct ImportFileIntent: AppIntent {
    static let title: LocalizedStringResource = "导入文件"
    static let description = IntentDescription("把一个文件导进 Ithaca：Word（.docx）、网页、RTF、TextPack、Markdown、纯文本。不选分组就放进收件箱。原文件不动。")

    @Parameter(title: "文件", supportedContentTypes: [.plainText, .html, .rtf, .data])
    var file: IntentFile
    @Parameter(title: "分组", description: "不选就放进收件箱")
    var group: GroupEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("把\(\.$file)导进\(\.$group)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<SheetEntity> {
        let core = try folioLibrary()
        let folder = try group.map { try core.folder($0.id) }
        // 交过来的是一份数据：按原文件名放进临时文件夹再读（读法看后缀）
        let name = file.filename.isEmpty ? "导入的文稿.txt" : file.filename
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let local = temp.appendingPathComponent(name)
        try file.data.write(to: local)
        guard Importer.kind(of: local) != nil else {
            throw FolioActionError.badRequest("Ithaca 导入不了「\(name)」。认得的是 Word（.docx）、网页、RTF、TextPack、Markdown 和纯文本。")
        }
        let sheet = try await Importer.read(local)
        let url = try core.importSheet(sheet, into: folder, name: local.deletingPathExtension().lastPathComponent)
        DebugLog.write("intent import: \(core.identifier(of: url))")
        return .result(value: SheetEntity(url: url, core: core))
    }
}

struct OpenSheetIntent: OpenIntent {
    static let title: LocalizedStringResource = "打开文稿"
    static let description = IntentDescription("在 Ithaca 里打开一篇文稿。")

    @Parameter(title: "文稿")
    var target: SheetEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        let core = try folioLibrary()
        core.show(.sheet(try core.sheet(target.id)))
        return .result()
    }
}

struct OpenGroupIntent: OpenIntent {
    static let title: LocalizedStringResource = "打开分组"
    static let description = IntentDescription("在 Ithaca 里打开一个分组。")

    @Parameter(title: "分组")
    var target: GroupEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        let core = try folioLibrary()
        core.show(.folder(try core.folder(target.id)))
        return .result()
    }
}

/// 系统搜索（Spotlight）里「在 App 中搜索 → 搜索"Folio"」那一行就是它（ShowInAppSearchResultsIntent + 下面的 AppShortcut）：
/// 手机上系统搜索自己不搜正文（iOS 的 bug，见 SpotlightIndex），点这一行把搜索词交给快速打开搜正文。快捷指令、Siri 里也是这条。
struct SearchInFolioIntent: ShowInAppSearchResultsIntent {
    static let title: LocalizedStringResource = "在 Ithaca 里搜索"
    static let description = IntentDescription("打开 Ithaca 的快速打开，填好要找的字（标题、正文都搜）。")
    static let searchScopes: [StringSearchScope] = [.general]
    static let openAppWhenRun = true

    @Parameter(title: "要找的字", requestValueDialog: "找什么？")
    var criteria: StringSearchCriteria

    static var parameterSummary: some ParameterSummary {
        Summary("在 Ithaca 里搜索「\(\.$criteria)」")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let core = try folioLibrary()
        core.show(.search(criteria.term))
        return .result()
    }
}

// MARK: - Siri 和「快捷指令」里现成的几条

struct FolioShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NewSheetIntent(), phrases: ["用\(.applicationName)新建文稿", "在\(.applicationName)里新建文稿"],
                    shortTitle: "新建文稿", systemImageName: "square.and.pencil")
        AppShortcut(intent: SearchInFolioIntent(), phrases: ["在\(.applicationName)里搜索"],
                    shortTitle: "搜索", systemImageName: "magnifyingglass")
        AppShortcut(intent: OpenSheetIntent(), phrases: ["用\(.applicationName)打开文稿"],
                    shortTitle: "打开文稿", systemImageName: "doc.text")
    }
}
