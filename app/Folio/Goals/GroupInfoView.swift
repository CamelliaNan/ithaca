import Charts
import FolioKit
import SwiftUI

/// 一个组的「目标与统计」：整组合计、组目标（总量 / 每日 / 截止日期）、近 10 天写作历史。
struct GroupInfoView: View {
    let folder: URL
    @Environment(GoalModel.self) private var goals
    @Environment(\.dismiss) private var dismiss
    @State private var editingGoal = false
    @State private var loaded = false

    private var summary: GroupSummary? { goals.summary(for: folder) }

    var body: some View {
        Form {
            if let s = summary {
                statistics(s)
                goalSection(s)
                if let goal = s.goal { history(s, goal: goal) }
            } else {
                HStack { Spacer(); ProgressView("在算…"); Spacer() }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(folder.lastPathComponent)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("好") { dismiss() } }
        }
        .sheet(isPresented: $editingGoal) {
            GroupGoalEditor(goal: summary?.goal) { goals.setGoal($0, for: folder) }
        }
        .task {
            // 打开时重算；有目标就顺手记一份今天的（也给「今天写了多少」定个底）
            await goals.refresh(folder, record: true, force: true)
        }
    }

    // MARK: 统计

    private func statistics(_ s: GroupSummary) -> some View {
        Section("统计（素材不算）") {
            LabeledContent("文稿", value: "\(s.sheets) 篇")
            LabeledContent("字", value: s.stats.words.formatted())
            LabeledContent("字符", value: s.stats.characters.formatted())
            LabeledContent("字符（不含空格）", value: s.stats.charactersWithoutSpaces.formatted())
            LabeledContent("句", value: s.stats.sentences.formatted())
            LabeledContent("段落", value: s.stats.paragraphs.formatted())
            LabeledContent("页", value: s.stats.pages.formatted())
            LabeledContent("阅读时间", value: CounterMetric.duration(s.stats.readingTime(.medium)))
        }
    }

    // MARK: 目标

    private func goalSection(_ s: GroupSummary) -> some View {
        Section("目标") {
            if let goal = s.goal, let p = s.progress() {
                let color = Self.color(p.state)
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: min(max(p.fraction, 0), 1)).tint(color)
                    Text(goal.daily
                         ? "今天 \(p.value.formatted()) / \(goal.target.formatted()) \(GoalEditor.metricName(goal.metric))（\(GoalEditor.kindName(goal.kind))，每日）"
                         : "\(p.value.formatted()) / \(goal.target.formatted()) \(GoalEditor.metricName(goal.metric))（\(GoalEditor.kindName(goal.kind))）")
                        .font(.callout)
                        .foregroundStyle(color)
                }
                if let deadline = goal.deadline {
                    LabeledContent("截止", value: deadline.formatted(date: .long, time: .omitted))
                    if let needed = p.neededToday, let days = p.daysLeft {
                        LabeledContent("还有", value: "\(days) 个写作日")
                        LabeledContent("今天要写", value: "\(needed.formatted())（已写 \(max(0, p.writtenToday).formatted())）")
                            .foregroundStyle(p.writtenToday >= needed ? .green : .primary)
                    } else {
                        Text("已经过了截止日期").foregroundStyle(.secondary)
                    }
                } else if !goal.daily {
                    LabeledContent("今天写了", value: max(0, p.writtenToday).formatted())
                }
                Button("改目标…") { editingGoal = true }
            } else {
                Button("给这个组设一个目标…") { editingGoal = true }
            }
        }
    }

    // MARK: 写作历史

    private func history(_ s: GroupSummary, goal: GroupGoal) -> some View {
        let days = s.history.recent(10, metric: goal.metric, today: Date())
        let average = s.history.dailyAverage(10, metric: goal.metric, today: Date())
        return Section {
            Chart(days, id: \.date) { day in
                BarMark(x: .value("日期", day.date, unit: .day), y: .value("写了", max(0, day.written)))
                    .foregroundStyle(goal.daily && day.written >= goal.target ? Color.green : Color.accentColor)
                if goal.daily {
                    RuleMark(y: .value("每日目标", goal.target))
                        .foregroundStyle(.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day)) { _ in
                    AxisValueLabel(format: .dateTime.day(), centered: true)
                }
            }
            .frame(height: 140)
            LabeledContent("近 10 天每日平均", value: "\(average.formatted()) \(GoalEditor.metricName(goal.metric))")
            if let csv = Self.historyCSV(s.history, goal: goal, name: folder.lastPathComponent) {
                ShareLink(item: csv) { Label("导出写作历史（CSV）", systemImage: "square.and.arrow.up") }
            }
        } header: {
            Text("写作历史")
        } footer: {
            Text("每天记一次整组的合计，某天写了多少 = 那天的数减去前一次记录的数（删掉的会抵掉）。设目标之前没有记录。")
        }
    }

    /// 最近 90 天每天写了多少、当天合计，存成临时 CSV 给分享 / 存到文件。
    static func historyCSV(_ history: WritingHistory, goal: GroupGoal, name: String) -> URL? {
        let days = history.recent(WritingHistory.keepDays, metric: goal.metric, today: Date())
            .filter { history.snapshots[Self.dayKey($0.date)] != nil }
        guard !days.isEmpty else { return nil }
        var lines = ["日期,写了（\(GoalEditor.metricName(goal.metric))）,当天合计"]
        for d in days {
            let total = history.snapshots[Self.dayKey(d.date)]?.value(of: goal.metric) ?? 0
            lines.append("\(Self.dayKey(d.date)),\(d.written),\(total)")
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name) 写作历史.csv")
        // 加 BOM，Excel / Numbers 打开中文不乱码
        guard (try? ("\u{FEFF}" + lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)) != nil else { return nil }
        return url
    }

    static func dayKey(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    static func color(_ state: TextStatistics.GoalState) -> Color {
        switch state {
        case .reached: .green
        case .exceeded: .red
        case .inProgress: .blue
        }
    }
}

/// 设 / 改组目标：方式、数量、单位，每日或总量；总量可以有截止日期、跳过某几天。
struct GroupGoalEditor: View {
    @Environment(\.dismiss) private var dismiss
    let goal: GroupGoal?
    let onSave: (GroupGoal?) -> Void
    @State private var target = 2000
    @State private var metric = SheetGoal.Metric.words
    @State private var kind = SheetGoal.Kind.atLeast
    @State private var daily = false
    @State private var hasDeadline = false
    @State private var deadline = Calendar.current.date(byAdding: .month, value: 1, to: Date()) ?? Date()
    @State private var skipped: Set<Int> = []

    /// 一 … 日（Calendar 的 weekday：2 … 7, 1）
    private static let weekdays: [(Int, String)] = [(2, "一"), (3, "二"), (4, "三"), (5, "四"), (6, "五"), (7, "六"), (1, "日")]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("方式", selection: $kind) {
                        ForEach(SheetGoal.Kind.allCases, id: \.self) { Text(GoalEditor.kindName($0)).tag($0) }
                    }
                    LabeledContent("数量") {
                        TextField("数量", value: $target, format: .number)
                            .labelsHidden()   // Mac 上不藏的话「数量」会在左边标签之外再显示一遍
                            .multilineTextAlignment(.trailing)
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                    }
                    Picker("单位", selection: $metric) {
                        ForEach(SheetGoal.Metric.allCases, id: \.self) { Text(GoalEditor.metricName($0)).tag($0) }
                    }
                }
                Section {
                    Picker("算法", selection: $daily) {
                        Text("整组一共").tag(false)
                        Text("每天写多少").tag(true)
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text(daily ? "每天零点重新算，看当天写了多少。" : "整组现在一共有多少；可以定一个截止日期，自动算出每天要写多少。")
                }
                if !daily {
                    Section {
                        Toggle("截止日期", isOn: $hasDeadline)
                        if hasDeadline {
                            DatePicker("截止那天", selection: $deadline, in: Date()..., displayedComponents: .date)
                            VStack(alignment: .leading, spacing: 8) {
                                Text("不写的日子")
                                HStack(spacing: 6) {
                                    ForEach(Self.weekdays, id: \.0) { day, name in
                                        let on = skipped.contains(day)
                                        Button(name) {
                                            if on { skipped.remove(day) } else if skipped.count < 6 { skipped.insert(day) }
                                        }
                                        .buttonStyle(.bordered)
                                        .tint(on ? .orange : .secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                if goal != nil {
                    Section {
                        Button("去掉目标", role: .destructive) { onSave(nil); dismiss() }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("组目标")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("好") {
                        onSave(GroupGoal(target: max(1, target), metric: metric, kind: kind, daily: daily,
                                         deadline: !daily && hasDeadline ? deadline : nil,
                                         skippedWeekdays: !daily && hasDeadline ? skipped : []))
                        dismiss()
                    }
                }
            }
        }
        .frame(minWidth: 380, minHeight: 420)
        .onAppear {
            guard let goal else { return }
            target = goal.target
            metric = goal.metric
            kind = goal.kind
            daily = goal.daily
            if let d = goal.deadline { hasDeadline = true; deadline = d }
            skipped = goal.skippedWeekdays
        }
    }
}

/// 侧栏里组名后面的小进度环。
struct GoalRing: View {
    let fraction: Double
    let state: TextStatistics.GoalState
    var help = ""

    init(progress: GroupGoalProgress) {
        fraction = progress.fraction
        state = progress.state
        help = "\(progress.value.formatted()) / \(progress.target.formatted())"
    }

    /// 单篇目标（文稿列表里）
    init(fraction: Double, state: TextStatistics.GoalState) {
        self.fraction = fraction
        self.state = state
        help = "目标完成了 \(Int((fraction * 100).rounded()))%"
    }

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: min(max(fraction, 0), 1))
                .stroke(GroupInfoView.color(state), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 13, height: 13)
        .help(help)
    }
}
