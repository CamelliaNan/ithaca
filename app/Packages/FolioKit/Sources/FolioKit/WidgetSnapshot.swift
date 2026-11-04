import Foundation

/// 小组件要显示的一小份（Ulysses §8.3：项目、收件箱、新建文稿）：App 打开文稿库、文稿库有变化、组目标进度变了时写一份，
/// 放进和分享扩展共用的钥匙串（SharedItems），小组件只读它，不自己去翻文稿库。点小组件走 folio:// 链接回到 App。
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public struct Sheet: Codable, Equatable, Sendable, Identifiable {
        /// 相对文稿库的路径（folio://open?id= 用）
        public var id: String
        public var title: String
        public var modified: Date

        public init(id: String, title: String, modified: Date) {
            self.id = id
            self.title = title
            self.modified = modified
        }
    }

    public struct Goal: Codable, Equatable, Sendable {
        /// 0…1 以上（写超了会大于 1）
        public var fraction: Double
        public var value: Int
        public var target: Int
        /// 每日目标（显示「今天」）还是总量目标
        public var daily: Bool
        /// 单位：字、字符、句……
        public var unit: String
        public var reached: Bool

        public init(fraction: Double, value: Int, target: Int, daily: Bool, unit: String, reached: Bool) {
            self.fraction = fraction
            self.value = value
            self.target = target
            self.daily = daily
            self.unit = unit
            self.reached = reached
        }
    }

    public struct Project: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        /// SF Symbols 的名字（ProjectInfo.icon）
        public var icon: String
        /// KeywordColor 的名字，没设是 nil
        public var color: String?
        /// 一共几篇（含子分组）
        public var sheets: Int
        public var goal: Goal?
        /// 今天写了多少（有组目标时才算得出）
        public var writtenToday: Int?

        public init(id: String, name: String, icon: String, color: String?, sheets: Int, goal: Goal?, writtenToday: Int?) {
            self.id = id
            self.name = name
            self.icon = icon
            self.color = color
            self.sheets = sheets
            self.goal = goal
            self.writtenToday = writtenToday
        }
    }

    public var inboxID: String
    public var inboxCount: Int
    /// 收件箱里最新的几篇
    public var inbox: [Sheet]
    /// 最近打开的几篇（新的在前）
    public var recent: [Sheet]
    public var projects: [Project]
    /// Folio 开着密码锁：小组件不显示文稿标题（只有篇数、项目进度）
    public var locked: Bool

    public init(inboxID: String = LibraryStore.inboxName, inboxCount: Int = 0, inbox: [Sheet] = [], recent: [Sheet] = [],
                projects: [Project] = [], locked: Bool = false) {
        self.inboxID = inboxID
        self.inboxCount = inboxCount
        self.inbox = inbox
        self.recent = recent
        self.projects = projects
        self.locked = locked
    }

    /// 旧版本写的（没有 locked）也读得出来
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        inboxID = try c.decode(String.self, forKey: .inboxID)
        inboxCount = try c.decode(Int.self, forKey: .inboxCount)
        inbox = try c.decode([Sheet].self, forKey: .inbox)
        recent = try c.decode([Sheet].self, forKey: .recent)
        projects = try c.decode([Project].self, forKey: .projects)
        locked = try c.decodeIfPresent(Bool.self, forKey: .locked) ?? false
    }

    static let key = "widgetSnapshot"

    /// 钥匙串里那份（没有就是空的：App 还没打开过文稿库）
    public static func load() -> WidgetSnapshot? {
        SharedItems.data(key).flatMap { try? JSONDecoder().decode(WidgetSnapshot.self, from: $0) }
    }

    /// 写进钥匙串；和上次一样就不写，返回 false（小组件不用刷新）。
    @discardableResult
    public func save() -> Bool {
        guard self != Self.load(), let data = try? JSONEncoder().encode(self) else { return false }
        return SharedItems.set(data, for: Self.key)
    }
}

extension SheetGoal.Metric {
    /// 小组件、进度上显示的单位
    public var unit: String {
        switch self {
        case .characters, .charactersWithoutSpaces: "字符"
        case .words: "字"
        case .sentences: "句"
        case .paragraphs: "段"
        case .lines: "行"
        case .pages: "页"
        case .readingTime: "秒"
        }
    }
}
