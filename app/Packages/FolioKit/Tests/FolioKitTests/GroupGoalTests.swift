import Foundation
import Testing
@testable import FolioKit

private let cal: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    c.locale = Locale(identifier: "en_US_POSIX")
    return c
}()

private func at(_ s: String) -> Date {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = cal.timeZone
    f.dateFormat = s.count > 10 ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd"
    return f.date(from: s)!
}

private func words(_ n: Int) -> TextStatistics {
    var s = TextStatistics()
    s.words = n
    s.characters = n
    return s
}

@Suite("组目标")
struct GroupGoalTests {
    @Test func 存进清单再读回来() {
        let g = GroupGoal(target: 80000, metric: .words, kind: .atLeast, daily: false,
                          deadline: at("2026-10-31"), skippedWeekdays: [1, 7])
        let back = GroupGoal(g.dictionary(calendar: cal), calendar: cal)
        #expect(back == g)
    }

    @Test func 每日目标没有截止日期() {
        let g = GroupGoal(target: 2000, metric: .words, kind: .atLeast, daily: true, deadline: at("2026-10-31"), skippedWeekdays: [])
        #expect(GroupGoal(g.dictionary(calendar: cal), calendar: cal)?.deadline == nil)
    }

    @Test func 统计可以相加() {
        let s = TextStatistics(markdown: "甲乙丙。\n\n丁戊。") + TextStatistics(markdown: "己庚。")
        #expect(s.words == 7)
        #expect(s.paragraphs == 3)
        #expect(s.sentences == 3)
    }
}

@Suite("写作历史")
struct WritingHistoryTests {
    @Test func 同一天只留最后一次() {
        var h = WritingHistory()
        let first = h.record(words(100), at: at("2026-10-08 09:00"), calendar: cal)
        let later = h.record(words(150), at: at("2026-10-08 21:00"), calendar: cal)
        let same = h.record(words(150), at: at("2026-10-08 22:00"), calendar: cal)
        #expect(first && later && !same)
        #expect(h.snapshots.count == 1)
        #expect(h.snapshots["2026-10-08"]?.words == 150)
    }

    @Test func 存进清单再读回来() {
        var h = WritingHistory()
        _ = h.record(TextStatistics(markdown: "甲乙。\n丙。"), at: at("2026-10-08"), calendar: cal)
        #expect(WritingHistory(h.dictionary) == h)
    }

    @Test func 每天写了多少_和前一次有记录的那天比() {
        var h = WritingHistory()
        _ = h.record(words(1000), at: at("2026-10-01 22:00"), calendar: cal)
        _ = h.record(words(1500), at: at("2026-10-03 22:00"), calendar: cal)   // 10-02 没开
        _ = h.record(words(1400), at: at("2026-10-04 22:00"), calendar: cal)   // 删了一些
        #expect(h.written(on: at("2026-10-01"), metric: .words, calendar: cal) == 0)     // 第一天和第一次记录比
        #expect(h.written(on: at("2026-09-30"), metric: .words, calendar: cal) == nil)   // 更早没有记录
        #expect(h.written(on: at("2026-10-02"), metric: .words, calendar: cal) == 0)
        #expect(h.written(on: at("2026-10-03"), metric: .words, calendar: cal) == 500)
        #expect(h.written(on: at("2026-10-04"), metric: .words, calendar: cal) == -100)
    }

    @Test func 第一天_和当天第一次记录比() {
        var h = WritingHistory()
        _ = h.record(words(3000), at: at("2026-10-08 08:00"), calendar: cal)
        _ = h.record(words(3300), at: at("2026-10-08 10:00"), calendar: cal)
        #expect(h.written(on: at("2026-10-08"), metric: .words, calendar: cal) == 300)
        #expect(h.written(on: at("2026-10-07"), metric: .words, calendar: cal) == nil)
        #expect(WritingHistory(h.dictionary) == h)
    }

    @Test func 近几天和每日平均() {
        var h = WritingHistory()
        _ = h.record(words(1000), at: at("2026-10-05"), calendar: cal)
        _ = h.record(words(1600), at: at("2026-10-06"), calendar: cal)
        _ = h.record(words(1600), at: at("2026-10-07"), calendar: cal)
        _ = h.record(words(2500), at: at("2026-10-08"), calendar: cal)
        let days = h.recent(3, metric: .words, today: at("2026-10-08 20:00"), calendar: cal)
        #expect(days.map(\.written) == [600, 0, 900])
        #expect(h.dailyAverage(3, metric: .words, today: at("2026-10-08 20:00"), calendar: cal) == 500)
    }

    @Test func 只留最近九十天() {
        var h = WritingHistory()
        _ = h.record(words(1), at: at("2026-06-01"), calendar: cal)
        _ = h.record(words(2), at: at("2026-07-15"), calendar: cal)
        _ = h.record(words(3), at: at("2026-10-08"), calendar: cal)
        h.prune(today: at("2026-10-08"), calendar: cal)
        #expect(h.snapshots.keys.sorted() == ["2026-07-15", "2026-10-08"])
    }
}

@Suite("组目标进度")
struct GroupGoalProgressTests {
    func history(_ pairs: [(String, Int)]) -> WritingHistory {
        var h = WritingHistory()
        for (d, n) in pairs { _ = h.record(words(n), at: at(d), calendar: cal) }
        return h
    }

    @Test func 总量目标看现在一共多少() {
        let g = GroupGoal(target: 10000, metric: .words, kind: .atLeast, daily: false, deadline: nil, skippedWeekdays: [])
        let p = GroupGoalProgress(goal: g, current: words(4000), history: history([("2026-10-07", 3000)]),
                                  now: at("2026-10-08 10:00"), calendar: cal)
        #expect(p.value == 4000)
        #expect(p.target == 10000)
        #expect(p.writtenToday == 1000)
        #expect(p.state == .inProgress)
        #expect(p.neededToday == nil)
    }

    @Test func 每日目标看今天写了多少() {
        let g = GroupGoal(target: 1000, metric: .words, kind: .atLeast, daily: true, deadline: nil, skippedWeekdays: [])
        let p = GroupGoalProgress(goal: g, current: words(4200), history: history([("2026-10-07", 3000), ("2026-10-08 08:00", 3500)]),
                                  now: at("2026-10-08 10:00"), calendar: cal)
        #expect(p.value == 1200)
        #expect(p.state == .reached)
    }

    @Test func 今天设的每日目标_从设的时候算起() {
        let g = GroupGoal(target: 1000, metric: .words, kind: .atLeast, daily: true, deadline: nil, skippedWeekdays: [])
        let p = GroupGoalProgress(goal: g, current: words(3300), history: history([("2026-10-08 08:00", 3000)]),
                                  now: at("2026-10-08 10:00"), calendar: cal)
        #expect(p.value == 300)   // 之前没有记录：今天第一次记的就是底（设目标时记下）
    }

    @Test func 第一天记过几次_起点不跟着挪() {
        let g = GroupGoal(target: 1000, metric: .words, kind: .atLeast, daily: true, deadline: nil, skippedWeekdays: [])
        let p = GroupGoalProgress(goal: g, current: words(3500), history: history([("2026-10-08 08:00", 3000), ("2026-10-08 10:00", 3300)]),
                                  now: at("2026-10-08 11:00"), calendar: cal)
        #expect(p.value == 500)
    }

    @Test func 截止日期_跳过周末算每天要写多少() {
        // 10-08 周四，截止 10-14 周三；跳过周六周日 → 剩 08 09 12 13 14 五天
        let g = GroupGoal(target: 10000, metric: .words, kind: .atLeast, daily: false,
                          deadline: at("2026-10-14"), skippedWeekdays: [1, 7])
        let p = GroupGoalProgress(goal: g, current: words(5600), history: history([("2026-10-07", 5000)]),
                                  now: at("2026-10-08 10:00"), calendar: cal)
        #expect(p.daysLeft == 5)
        #expect(p.neededToday == 1000)          // (10000 - 5000) / 5
        #expect(p.writtenToday == 600)
    }

    @Test func 过了截止日期() {
        let g = GroupGoal(target: 10000, metric: .words, kind: .atLeast, daily: false,
                          deadline: at("2026-10-07"), skippedWeekdays: [])
        let p = GroupGoalProgress(goal: g, current: words(5000), history: WritingHistory(), now: at("2026-10-08 10:00"), calendar: cal)
        #expect(p.daysLeft == 0)
        #expect(p.neededToday == nil)
    }
}

@Suite("组统计")
struct GroupStatisticsTests {
    @Test func 整组合计含子分组_素材不算() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("folio-group-\(UUID().uuidString)")
        let sub = root.appendingPathComponent("第一卷")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try "甲乙丙".write(to: root.appendingPathComponent("一.md"), atomically: true, encoding: .utf8)
        try "丁戊".write(to: sub.appendingPathComponent("二.md"), atomically: true, encoding: .utf8)
        try "素材素材素材".write(to: sub.appendingPathComponent("资料.md"), atomically: true, encoding: .utf8)
        try #"{"sheets":{"资料.md":{"material":true}}}"#.write(to: sub.appendingPathComponent(".folio.json"), atomically: true, encoding: .utf8)
        let total = GroupStatistics.total(under: root) { url in
            (try? String(contentsOf: url, encoding: .utf8)).map(TextStatistics.init(markdown:))
        }
        #expect(total.sheets == 2)
        #expect(total.stats.words == 5)
    }

    @Test func 目标和历史存在组自己的清单里() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("folio-group-\(UUID().uuidString)")
        let group = root.appendingPathComponent("小说", isDirectory: true)
        try FileManager.default.createDirectory(at: group, withIntermediateDirectories: true)
        let store = LibraryStore(root: root)
        let g = GroupGoal(target: 2000, metric: .words, kind: .atLeast, daily: true, deadline: nil, skippedWeekdays: [])
        try store.setGroupGoal(g, for: group)
        #expect(store.groupGoal(of: group) == g)
        #expect(try store.recordHistory(words(10), for: group, at: at("2026-10-08 10:00"), calendar: cal))
        #expect(!(try store.recordHistory(words(10), for: group, at: at("2026-10-08 11:00"), calendar: cal)))
        #expect(store.writingHistory(of: group).snapshots["2026-10-08"]?.words == 10)
        try store.setGroupGoal(nil, for: group)
        #expect(store.groupGoal(of: group) == nil)
    }

    @Test func 重新设目标时旧历史清掉_不把没目标那段算成一天写的() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("folio-group-\(UUID().uuidString)")
        let group = root.appendingPathComponent("小说", isDirectory: true)
        try FileManager.default.createDirectory(at: group, withIntermediateDirectories: true)
        let store = LibraryStore(root: root)
        let g = GroupGoal(target: 2000, metric: .words, kind: .atLeast, daily: true, deadline: nil, skippedWeekdays: [])
        try store.setGroupGoal(g, for: group)
        try store.recordHistory(words(10), for: group, at: at("2026-09-01 10:00"), calendar: cal)
        try store.setGroupGoal(nil, for: group)
        try store.setGroupGoal(g, for: group)
        #expect(store.writingHistory(of: group).snapshots.isEmpty)
        // 改目标（原来就有）不清
        try store.recordHistory(words(20), for: group, at: at("2026-10-08 10:00"), calendar: cal)
        var g2 = g
        g2.target = 3000
        try store.setGroupGoal(g2, for: group)
        #expect(store.writingHistory(of: group).snapshots.count == 1)
    }
}
