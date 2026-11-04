import FolioKit
import SwiftUI
import WidgetKit

struct SnapshotEntry: TimelineEntry {
    let date: Date
    /// nil：Folio 还没打开过文稿库
    let snapshot: WidgetSnapshot?
    /// 项目小组件选的那个（没选就是第一个）
    var projectID: String?

    var project: WidgetSnapshot.Project? {
        guard let projects = snapshot?.projects else { return nil }
        return projects.first { $0.id == projectID } ?? projects.first
    }

    static let preview = SnapshotEntry(date: .now, snapshot: WidgetSnapshot(
        inboxCount: 3,
        inbox: [.init(id: "收件箱/摘抄.md", title: "摘抄", modified: .now),
                .init(id: "收件箱/想法.md", title: "一个想法", modified: .now)],
        recent: [.init(id: "小说/第一章.md", title: "第一章", modified: .now)],
        projects: [.init(id: "小说", name: "小说", icon: "book.closed", color: "blue", sheets: 24,
                         goal: .init(fraction: 0.62, value: 620, target: 1000, daily: true, unit: "字", reached: false), writtenToday: 620)]))
}

/// 过了半夜「今天写了多少」要归零：时间线到第二天零点再取一次；App 那边有变化会叫小组件马上刷新。
func nextMidnight(after date: Date) -> Date {
    Calendar.current.nextDate(after: date, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime) ?? date.addingTimeInterval(3600)
}

struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry { .preview }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        completion(context.isPreview ? .preview : SnapshotEntry(date: .now, snapshot: WidgetSnapshot.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let now = Date()
        completion(Timeline(entries: [SnapshotEntry(date: now, snapshot: WidgetSnapshot.load())], policy: .after(nextMidnight(after: now))))
    }
}

enum Links {
    static let newSheet = FolioTarget.newSheet.link
    static func open(_ id: String) -> URL { FolioURL.link("open", ["id": id]) }
}

extension WidgetSnapshot.Project {
    var tint: Color {
        switch color.flatMap(KeywordColor.init(rawValue:)) {
        case .red: .red
        case .orange: .orange
        case .yellow: .yellow
        case .green: .green
        case .teal: .teal
        case .blue: .blue
        case .purple: .purple
        case .pink: .pink
        case .gray: .gray
        case nil: .accentColor
        }
    }
}

extension WidgetSnapshot.Goal {
    /// 「今天 620 / 1,000 字」「12,400 / 80,000 字」
    var label: String {
        "\(daily ? "今天 " : "")\(value.formatted()) / \(target.formatted()) \(unit)"
    }
}

/// Folio 还没打开过文稿库时
struct NoLibraryView: View {
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "doc.text")
                .font(.title2)
                .foregroundStyle(.secondary)
            Text("打开 Ithaca 选好文稿库")
                .font(.caption)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
    }
}

/// 和 App 图标一样的颜色：墨蓝底、稿纸色、琥珀色光标（tools/app-icon/render.swift）
enum Brand {
    static let ink = LinearGradient(colors: [Color(red: 0x2E / 255, green: 0x3D / 255, blue: 0x61 / 255),
                                             Color(red: 0x14 / 255, green: 0x1B / 255, blue: 0x2E / 255)],
                                    startPoint: .top, endPoint: .bottom)
    static let paper = Color(red: 0xF7 / 255, green: 0xF1 / 255, blue: 0xE3 / 255)
    static let amber = Color(red: 0xE0 / 255, green: 0x89 / 255, blue: 0x2F / 255)
}
