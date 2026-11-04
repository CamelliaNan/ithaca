import FolioKit
import SwiftUI
import WidgetKit

/// 收件箱：有几篇、最新的几篇（中号点哪篇开哪篇），右上角新建一篇。
struct InboxWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.ethanys.folio.widget.inbox", provider: SnapshotProvider()) { entry in
            InboxWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("收件箱")
        .description("收件箱里有几篇、最新的几篇。")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

struct InboxWidgetView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if let s = entry.snapshot {
            content(s)
                .widgetURL(Links.open(s.inboxID))
        } else {
            NoLibraryView()
        }
    }

    @ViewBuilder
    private func content(_ s: WidgetSnapshot) -> some View {
        switch family {
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Label("收件箱 · \(s.inboxCount) 篇", systemImage: "tray")
                    .font(.headline)
                    .widgetAccentable()
                if s.locked {
                    Label("Ithaca 已上锁", systemImage: "lock").font(.caption)
                }
                ForEach(s.inbox.prefix(2)) { sheet in
                    Text(sheet.title).font(.caption).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .systemMedium:
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading) {
                    header(s)
                    Spacer()
                    Text("\(s.inboxCount)")
                        .font(.system(size: 40, weight: .semibold, design: .rounded))
                        .contentTransition(.numericText())
                    Text("篇").font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Spacer()
                        Link(destination: Links.newSheet) {
                            Image(systemName: "square.and.pencil")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    if s.locked {
                        Label("Ithaca 已上锁", systemImage: "lock").font(.subheadline).foregroundStyle(.secondary)
                    } else if s.inbox.isEmpty {
                        Text("收件箱是空的").font(.subheadline).foregroundStyle(.secondary)
                    }
                    ForEach(s.inbox.prefix(3)) { sheet in
                        Link(destination: Links.open(sheet.id)) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(sheet.title).font(.subheadline.weight(.medium)).lineLimit(1)
                                Text(sheet.modified, format: .relative(presentation: .named))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        default:
            VStack(alignment: .leading) {
                header(s)
                Spacer()
                Text("\(s.inboxCount)")
                    .font(.system(size: 40, weight: .semibold, design: .rounded))
                if s.locked {
                    Label("已上锁", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
                } else if let first = s.inbox.first {
                    Text(first.title).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                } else {
                    Text("收件箱是空的").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func header(_ s: WidgetSnapshot) -> some View {
        Label("收件箱", systemImage: "tray")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.accentColor)
    }
}
