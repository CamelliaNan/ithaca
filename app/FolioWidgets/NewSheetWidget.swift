import SwiftUI
import WidgetKit

/// 新建文稿：点一下在收件箱里新建一篇并打开。主屏小号、锁屏圆形。
struct NewSheetWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.ethanys.folio.widget.new-sheet", provider: SnapshotProvider()) { _ in
            NewSheetWidgetView()
                .widgetURL(Links.newSheet)
                .containerBackground(for: .widget) { Brand.ink }
        }
        .configurationDisplayName("新建文稿")
        .description("点一下，在收件箱里新建一篇。")
        .supportedFamilies([.systemSmall, .accessoryCircular])
    }
}

struct NewSheetWidgetView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if family == .accessoryCircular {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "square.and.pencil")
                    .font(.title2)
            }
            .widgetLabel("新建文稿")
        } else {
            VStack(alignment: .leading) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(Brand.amber)
                Spacer()
                Text("新建文稿")
                    .font(.headline)
                Text("放进收件箱")
                    .font(.caption)
                    .opacity(0.75)
            }
            .foregroundStyle(Brand.paper)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}
