import Foundation

// MARK: - 组目标

/// 组 / 项目的写作目标（Ulysses §4.7）：总量或每日；总量目标可以有截止日期，跳过某几个星期几。
/// 存在组自己那份 .folio.json 的 "goal" 里。
public struct GroupGoal: Hashable, Sendable {
    public var target: Int
    public var metric: SheetGoal.Metric
    public var kind: SheetGoal.Kind
    /// 每日目标：每天零点重新算（看今天写了多少），不配截止日期。
    public var daily: Bool
    /// 截止那天（含）。
    public var deadline: Date?
    /// 不写的星期几，Calendar 的 weekday：1 周日 … 7 周六。
    public var skippedWeekdays: Set<Int>

    public init(target: Int, metric: SheetGoal.Metric, kind: SheetGoal.Kind, daily: Bool, deadline: Date?, skippedWeekdays: Set<Int>) {
        self.target = target
        self.metric = metric
        self.kind = kind
        self.daily = daily
        self.deadline = deadline
        self.skippedWeekdays = skippedWeekdays
    }

    public var sheetGoal: SheetGoal { SheetGoal(target: target, metric: metric, kind: kind) }

    public init?(_ dict: [String: Any], calendar: Calendar = .current) {
        guard let base = SheetGoal(dict) else { return nil }
        target = base.target
        metric = base.metric
        kind = base.kind
        daily = dict["daily"] as? Bool ?? false
        deadline = daily ? nil : (dict["deadline"] as? String).flatMap { Day.date($0, calendar: calendar) }
        skippedWeekdays = Set(dict["skippedWeekdays"] as? [Int] ?? [])
    }

    public func dictionary(calendar: Calendar = .current) -> [String: Any] {
        var d = sheetGoal.dictionary
        if daily { d["daily"] = true }
        if !daily, let deadline { d["deadline"] = Day.key(deadline, calendar: calendar) }
        if !skippedWeekdays.isEmpty { d["skippedWeekdays"] = skippedWeekdays.sorted() }
        return d
    }
}

/// 日子的键：「2026-10-08」，按给定日历（设备的时区）。
enum Day {
    static func formatter(_ calendar: Calendar) -> DateFormatter {
        let f = DateFormatter()
        f.calendar = calendar
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f
    }

    static func key(_ date: Date, calendar: Calendar) -> String { formatter(calendar).string(from: date) }
    static func date(_ key: String, calendar: Calendar) -> Date? { formatter(calendar).date(from: key) }
}

// MARK: - 统计相加 / 存取

extension TextStatistics {
    public init() {}

    public static func + (a: TextStatistics, b: TextStatistics) -> TextStatistics {
        var s = a
        s.characters += b.characters
        s.charactersWithoutSpaces += b.charactersWithoutSpaces
        s.words += b.words
        s.sentences += b.sentences
        s.paragraphs += b.paragraphs
        s.lines += b.lines
        return s
    }

    var dictionary: [String: Int] {
        ["c": characters, "cn": charactersWithoutSpaces, "w": words, "s": sentences, "p": paragraphs, "l": lines]
    }

    init(_ dict: [String: Any]) {
        characters = dict["c"] as? Int ?? 0
        charactersWithoutSpaces = dict["cn"] as? Int ?? 0
        words = dict["w"] as? Int ?? 0
        sentences = dict["s"] as? Int ?? 0
        paragraphs = dict["p"] as? Int ?? 0
        lines = dict["l"] as? Int ?? 0
    }
}

// MARK: - 写作历史

/// 每天记一份整组合计（那天最后一次看到的数），某天写了多少 = 那天的数 − 前一次有记录那天的数。
/// 只记「快照」不记「增量」：两台设备都在写、iCloud 只留下一份清单时，丢的只是中间的一次快照，数不会算错。
public struct WritingHistory: Equatable, Sendable {
    public private(set) var snapshots: [String: TextStatistics] = [:]
    /// 第一次记录：第一天没有「前一天」可比，就和它比（当天后面的记录会覆盖那天的快照，起点不能跟着挪）。
    public private(set) var start: Start?
    public static let keepDays = 90

    public struct Start: Equatable, Sendable {
        public var day: String
        public var stats: TextStatistics
    }

    public init() {}

    public init(_ dict: [String: Any]) {
        let days = dict["days"] as? [String: Any] ?? [:]
        for (day, value) in days {
            if let v = value as? [String: Any] { snapshots[day] = TextStatistics(v) }
        }
        if let s = dict["start"] as? [String: Any], let day = s["day"] as? String, let stats = s["stats"] as? [String: Any] {
            start = Start(day: day, stats: TextStatistics(stats))
        }
    }

    public var dictionary: [String: Any] {
        var d: [String: Any] = ["days": snapshots.mapValues { $0.dictionary }]
        if let start { d["start"] = ["day": start.day, "stats": start.stats.dictionary] }
        return d
    }

    /// 记下这一刻的合计；和今天已有的一样就不动，返回 false（不用写盘）。
    @discardableResult
    public mutating func record(_ stats: TextStatistics, at date: Date, calendar: Calendar = .current) -> Bool {
        let key = Day.key(date, calendar: calendar)
        guard snapshots[key] != stats else { return false }
        if snapshots.isEmpty && start == nil { start = Start(day: key, stats: stats) }
        snapshots[key] = stats
        return true
    }

    /// 这天开始时的数：前一次有记录那天的最后一份；这天就是第一天的话，是第一次记录。
    func base(for date: Date, calendar: Calendar) -> TextStatistics? {
        snapshot(before: date, calendar: calendar)
            ?? (start?.day == Day.key(date, calendar: calendar) ? start?.stats : nil)
    }

    public mutating func prune(today: Date, calendar: Calendar = .current) {
        guard let cutoff = calendar.date(byAdding: .day, value: -Self.keepDays, to: calendar.startOfDay(for: today)) else { return }
        let keep = Day.key(cutoff, calendar: calendar)
        snapshots = snapshots.filter { $0.key >= keep }
    }

    /// 某天之前（不含那天）最后一份。
    public func snapshot(before date: Date, calendar: Calendar = .current) -> TextStatistics? {
        let key = Day.key(date, calendar: calendar)
        return snapshots.filter { $0.key < key }.max { $0.key < $1.key }?.value
    }

    /// 截至某天（含）最后一份。
    func snapshot(through date: Date, calendar: Calendar) -> TextStatistics? {
        let key = Day.key(date, calendar: calendar)
        return snapshots.filter { $0.key <= key }.max { $0.key < $1.key }?.value
    }

    /// 那天写了多少（可以是负的：删了）。那天之前没有任何记录（没有底）就是 nil。
    public func written(on date: Date, metric: SheetGoal.Metric, calendar: Calendar = .current) -> Int? {
        guard let before = base(for: date, calendar: calendar),
              let through = snapshot(through: date, calendar: calendar) else { return nil }
        return through.value(of: metric) - before.value(of: metric)
    }

    /// 最近 n 天（含今天），从早到晚；没有底的日子算 0。
    public func recent(_ n: Int, metric: SheetGoal.Metric, today: Date, calendar: Calendar = .current) -> [(date: Date, written: Int)] {
        let start = calendar.startOfDay(for: today)
        return (0..<n).reversed().compactMap { back in
            calendar.date(byAdding: .day, value: -back, to: start).map { ($0, written(on: $0, metric: metric, calendar: calendar) ?? 0) }
        }
    }

    public func dailyAverage(_ n: Int, metric: SheetGoal.Metric, today: Date, calendar: Calendar = .current) -> Int {
        guard n > 0 else { return 0 }
        return recent(n, metric: metric, today: today, calendar: calendar).map(\.written).reduce(0, +) / n
    }
}

// MARK: - 进度

public struct GroupGoalProgress: Sendable {
    /// 和目标比的数：每日目标是今天写的，总量目标是现在一共的。
    public let value: Int
    public let target: Int
    public let state: TextStatistics.GoalState
    /// 今天写了多少（和昨天及以前最后一次记录比；之前没记录就和今天第一次记录比）。
    public let writtenToday: Int
    /// 有截止日期时：今天起到截止还剩几个要写的日子（含今天）。
    public let daysLeft: Int?
    /// 有截止日期时：为了按时写完，今天要写多少（按今天开始时的进度平摊）。过期了是 nil。
    public let neededToday: Int?

    public var fraction: Double { target == 0 ? 0 : Double(value) / Double(target) }

    public init(goal: GroupGoal, current: TextStatistics, history: WritingHistory, now: Date, calendar: Calendar = .current) {
        let metric = goal.metric
        let base = history.base(for: now, calendar: calendar) ?? current
        let startOfToday = base.value(of: metric)
        writtenToday = current.value(of: metric) - startOfToday
        value = goal.daily ? max(0, writtenToday) : current.value(of: metric)
        target = goal.target
        state = Self.state(value: value, target: target, kind: goal.kind)

        if let deadline = goal.deadline, !goal.daily {
            var days = 0
            var d = calendar.startOfDay(for: now)
            let end = calendar.startOfDay(for: deadline)
            while d <= end {
                if !goal.skippedWeekdays.contains(calendar.component(.weekday, from: d)) { days += 1 }
                guard let next = calendar.date(byAdding: .day, value: 1, to: d) else { break }
                d = next
            }
            daysLeft = days
            let remaining = max(0, goal.target - startOfToday)
            neededToday = days > 0 ? (remaining + days - 1) / days : nil
        } else {
            daysLeft = nil
            neededToday = nil
        }
    }

    static func state(value: Int, target: Int, kind: SheetGoal.Kind) -> TextStatistics.GoalState {
        let p = target == 0 ? 0 : Double(value) / Double(target)
        switch kind {
        case .atLeast: return p >= 1 ? .reached : .inProgress
        case .atMost: return p > 1 ? .exceeded : .inProgress
        case .about: return p > 1.1 ? .exceeded : p >= 0.9 ? .reached : .inProgress
        }
    }
}

// MARK: - 整组合计

public enum GroupStatistics {
    /// 组里（含子分组）所有文稿的合计；素材不算（和 Ulysses 一样）。stats 由调用方给（带缓存）。
    public static func total(under folder: URL, stats: (URL) -> TextStatistics?) -> (sheets: Int, stats: TextStatistics) {
        var sum = TextStatistics()
        var count = 0
        for entry in LibraryIndex.entries(in: folder) where !entry.meta.material {
            guard let s = stats(entry.url) else { continue }
            sum = sum + s
            count += 1
        }
        return (count, sum)
    }
}

// MARK: - 存在组自己的 .folio.json

extension LibraryStore {
    public func groupGoal(of folder: URL, calendar: Calendar = .current) -> GroupGoal? {
        (readManifest(folder)["goal"] as? [String: Any]).flatMap { GroupGoal($0, calendar: calendar) }
    }

    /// 新设目标（原来没有）时把旧历史清掉：没目标那段时间写的不该算成设目标那天写的。改目标不清。
    public func setGroupGoal(_ goal: GroupGoal?, for folder: URL, calendar: Calendar = .current) throws {
        try editManifest(folder) { m in
            let had = m["goal"] != nil
            m["goal"] = goal?.dictionary(calendar: calendar)
            if goal != nil && !had { m["history"] = nil }
        }
    }

    public func writingHistory(of folder: URL) -> WritingHistory {
        (readManifest(folder)["history"] as? [String: Any]).map(WritingHistory.init) ?? WritingHistory()
    }

    /// 记一份今天的合计；和今天已记的一样就不写盘，返回 false。
    @discardableResult
    public func recordHistory(_ stats: TextStatistics, for folder: URL, at date: Date = Date(), calendar: Calendar = .current) throws -> Bool {
        var history = writingHistory(of: folder)
        guard history.record(stats, at: date, calendar: calendar) else { return false }
        history.prune(today: date, calendar: calendar)
        try editManifest(folder) { $0["history"] = history.dictionary }
        return true
    }
}
