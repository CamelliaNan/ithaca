import AppIntents
import FolioKit
import SwiftUI
import WidgetKit

/// 项目：选一个项目，显示组目标进度（有目标时）或篇数，点了打开它。主屏小号 / 中号，锁屏圆形 / 长条。
struct ProjectWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "com.ethanys.folio.widget.project", intent: SelectProjectIntent.self, provider: ProjectProvider()) { entry in
            ProjectWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("项目")
        .description("一个项目的写作目标进度和篇数。")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

/// 小组件上可以选的项目（从 App 写的那一份里来）
struct ProjectChoice: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "项目")
    static let defaultQuery = ProjectChoiceQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct ProjectChoiceQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [ProjectChoice] {
        all().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [ProjectChoice] { all() }

    func defaultResult() async -> ProjectChoice? { all().first }

    private func all() -> [ProjectChoice] {
        (WidgetSnapshot.load()?.projects ?? []).map { ProjectChoice(id: $0.id, name: $0.name) }
    }
}

struct SelectProjectIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "选项目"
    static let description = IntentDescription("显示哪个项目。")

    @Parameter(title: "项目")
    var project: ProjectChoice?
}

struct ProjectProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry { .preview }

    func snapshot(for configuration: SelectProjectIntent, in context: Context) async -> SnapshotEntry {
        context.isPreview ? .preview : entry(configuration)
    }

    func timeline(for configuration: SelectProjectIntent, in context: Context) async -> Timeline<SnapshotEntry> {
        let e = entry(configuration)
        return Timeline(entries: [e], policy: .after(nextMidnight(after: e.date)))
    }

    private func entry(_ configuration: SelectProjectIntent) -> SnapshotEntry {
        SnapshotEntry(date: .now, snapshot: WidgetSnapshot.load(), projectID: configuration.project?.id)
    }
}

struct ProjectWidgetView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if let p = entry.project {
            content(p)
                .widgetURL(Links.open(p.id))
        } else if entry.snapshot == nil {
            NoLibraryView()
        } else {
            VStack(spacing: 6) {
                Image(systemName: "books.vertical").font(.title2).foregroundStyle(.secondary)
                Text("还没有项目").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func content(_ p: WidgetSnapshot.Project) -> some View {
        switch family {
        case .accessoryCircular:
            if let g = p.goal {
                Gauge(value: min(g.fraction, 1)) {
                    Image(systemName: p.icon)
                } currentValueLabel: {
                    Text("\(Int((g.fraction * 100).rounded()))%")
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .widgetLabel(p.name)
            } else {
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: 0) {
                        Image(systemName: p.icon).font(.caption)
                        Text("\(p.sheets)").font(.headline)
                    }
                }
                .widgetLabel(p.name)
            }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Label(p.name, systemImage: p.icon)
                    .font(.headline)
                    .widgetAccentable()
                    .lineLimit(1)
                if let g = p.goal {
                    ProgressView(value: min(g.fraction, 1))
                    Text(g.label).font(.caption).lineLimit(1)
                } else {
                    Text("\(p.sheets) 篇").font(.caption)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .systemMedium:
            HStack(spacing: 16) {
                ring(p, size: 92)
                VStack(alignment: .leading, spacing: 4) {
                    Label(p.name, systemImage: p.icon)
                        .font(.headline)
                        .foregroundStyle(p.tint)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let g = p.goal {
                        Text(g.label).font(.subheadline.weight(.medium))
                        if !g.daily, let today = p.writtenToday, today > 0 {
                            Text("今天写了 \(today.formatted()) \(g.unit)").font(.caption).foregroundStyle(.secondary)
                        }
                        if g.reached {
                            Label("达到目标了", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                        }
                    } else {
                        Text("还没设目标").font(.caption).foregroundStyle(.secondary)
                    }
                    Text("\(p.sheets) 篇").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        default:
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Image(systemName: p.icon).foregroundStyle(p.tint)
                    Spacer()
                    if p.goal != nil { ring(p, size: 44) }
                }
                Spacer(minLength: 0)
                Text(p.name).font(.headline).lineLimit(2)
                if let g = p.goal {
                    Text(g.label).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                } else {
                    Text("\(p.sheets) 篇").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 组目标的进度环（和侧栏的一样：写够了变绿，超了的 至多 目标变红）
    @ViewBuilder
    private func ring(_ p: WidgetSnapshot.Project, size: CGFloat) -> some View {
        let fraction = p.goal?.fraction ?? 0
        let color: Color = p.goal?.reached == true ? (fraction > 1.1 ? .red : .green) : p.tint
        ZStack {
            Circle().stroke(color.opacity(0.2), lineWidth: size / 9)
            Circle()
                .trim(from: 0, to: min(fraction, 1))
                .stroke(color, style: StrokeStyle(lineWidth: size / 9, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if size > 60 {
                if p.goal != nil {
                    Text("\(Int((fraction * 100).rounded()))%")
                        .font(.system(size: size / 4.5, weight: .semibold, design: .rounded))
                } else {
                    Image(systemName: p.icon).font(.system(size: size / 3)).foregroundStyle(p.tint)
                }
            }
        }
        .frame(width: size, height: size)
    }
}
