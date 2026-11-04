import FolioKit
import SwiftUI
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#endif

/// 设置：编辑器外观 + 打字机（Ulysses 的「自定义编辑器」）。
struct SettingsView: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(AppLock.self) private var appLock
    @Environment(\.dismiss) private var dismiss
    @AppStorage("previewLines") private var previewLines = 2
    @State private var showingAI = false
    @AppStorage("aiPreviousTail") private var previousTail = 2000

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section("文字") {
                Picker("字体", selection: $settings.editor.font) {
                    Text("系统（苹方）").tag(EditorSettings.FontChoice.system)
                    Text("衬线（New York / 宋体）").tag(EditorSettings.FontChoice.serif)
                    Text("圆体").tag(EditorSettings.FontChoice.rounded)
                    Text("等宽").tag(EditorSettings.FontChoice.mono)
                }
                LabeledContent("字号") {
                    Stepper(value: Binding(get: { settings.editor.fontSize ?? Double(EditorTheme.standard.fontSize) },
                                           set: { settings.editor.fontSize = $0 }), in: 11...32) {
                        Text("\(Int(settings.editor.fontSize ?? Double(EditorTheme.standard.fontSize)))")
                            .monospacedDigit()
                    }
                }
                slider("行高", value: $settings.editor.lineHeight, in: 1.0...2.4, step: 0.05) { String(format: "%.2f", $0) }
                slider("段距", value: $settings.editor.paragraphSpacing, in: 0...1.5, step: 0.1) { String(format: "%.1f 字", $0) }
                Picker("首行缩进", selection: $settings.editor.firstLineIndent) {
                    Text("不缩进").tag(0.0)
                    Text("一个字").tag(1.0)
                    Text("两个字").tag(2.0)
                }
                slider("行宽", value: $settings.editor.lineWidth, in: 420...1100, step: 20) { "\(Int($0)) 点" }
            }
            Section("外观") {
                LabeledContent("配色") {
                    PaletteChooser(selection: $settings.editor.palette)
                }
                Picker("外观", selection: $settings.editor.appearance) {
                    Text("跟随系统").tag(EditorSettings.Appearance.system)
                    Text("浅色").tag(EditorSettings.Appearance.light)
                    Text("深色").tag(EditorSettings.Appearance.dark)
                }
                LabeledContent("缩放") {
                    HStack {
                        Button("−") { settings.zoomOut() }
                        Text("\(Int((settings.editor.clampedZoom * 100).rounded()))%").monospacedDigit().frame(minWidth: 44)
                        Button("+") { settings.zoomIn() }
                        Button("复原") { settings.resetZoom() }
                    }
                    .buttonStyle(.bordered)
                }
            }
            #if os(iOS)
            if UIApplication.shared.supportsAlternateIcons {
                Section("App 图标") {
                    AppIconChooser()
                }
            }
            #endif
            Section("文稿列表") {
                Stepper(value: $previewLines, in: 0...6) {
                    LabeledContent("摘要行数", value: previewLines == 0 ? "不显示" : "\(previewLines) 行")
                }
            }
            #if os(iOS)
            Section {
                NavigationLink {
                    BackupsView()
                } label: {
                    Label("备份", systemImage: "clock.arrow.circlepath")
                }
            }
            #endif
            Section {
                @Bindable var appLock = appLock
                Toggle("密码锁", isOn: $appLock.enabled)
                    .disabled(!appLock.isAvailable && !appLock.enabled)
                if appLock.enabled {
                    Picker("离开多久后锁", selection: $appLock.delay) {
                        ForEach(AppLock.delays, id: \.seconds) { Text($0.title).tag($0.seconds) }
                    }
                }
            } header: {
                Text("隐私")
            } footer: {
                Text(appLock.isAvailable
                     ? "用\(appLock.methodName)解开。只是把界面锁住，文稿文件本身不加密。\(lockNote)"
                     : "这台设备没设密码，用不了密码锁。")
            }
            Section("AI") {
                Button("模型和 key…") { showingAI = true }
                LabeledContent("续写时带前一章结尾") {
                    Stepper(value: $previousTail, in: 0...10000, step: 500) {
                        Text(previousTail == 0 ? "不带" : "\(previousTail) 字").monospacedDigit()
                    }
                }
                Text("接 Anthropic、OpenAI 或兼容它的第三方。只在你按发送时联网，发的是当前篇、标了角色的设定篇和你勾的几篇。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            #if os(macOS)
            DefaultAppSection()
            MCPSettingsSection()
            #endif
            Section("打字机") {
                Toggle("当前行底纹", isOn: $settings.editor.lineMarker)
                Picker("固定滚动位置", selection: $settings.editor.fixedScrolling) {
                    Text("关").tag(EditorSettings.FixedScrolling.off)
                    Text("上").tag(EditorSettings.FixedScrolling.top)
                    Text("中").tag(EditorSettings.FixedScrolling.middle)
                    Text("下").tag(EditorSettings.FixedScrolling.bottom)
                }
                Picker("聚焦高亮", selection: $settings.editor.highlight) {
                    Text("关").tag(EditorSettings.Highlight.off)
                    Text("当前行").tag(EditorSettings.Highlight.line)
                    Text("当前句").tag(EditorSettings.Highlight.sentence)
                    Text("当前段").tag(EditorSettings.Highlight.paragraph)
                }
            }
        }
        .sheet(isPresented: $showingAI) { AISettingsView() }
        .formStyle(.grouped)
        .navigationTitle("设置")
        #if os(macOS)
        .frame(width: 460)
        .padding(.vertical, 8)
        #else
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("好") { dismiss() } } }
        #endif
    }

    private var lockNote: String {
        #if os(macOS)
        "屏幕睡眠、锁屏时也会锁上。"
        #else
        "切到别的 App 时先盖住内容。"
        #endif
    }

    private func slider(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>, step: Double, label: @escaping (Double) -> String) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: value, in: range, step: step)
                Text(label(value.wrappedValue)).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 52, alignment: .trailing)
            }
        }
    }
}

/// 编辑器配色：一排小样（底色上写个「文」，下面一条是链接的颜色），点哪个用哪个。浅色 / 深色跟着当前外观显示。
struct PaletteChooser: View {
    @Binding var selection: EditorPalette

    var body: some View {
        HStack(spacing: 10) {
            ForEach(EditorPalette.allCases, id: \.self) { palette in
                Button { selection = palette } label: {
                    VStack(spacing: 4) {
                        ZStack(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 7).fill(Color(palette.background))
                            Text("文").font(.system(size: 15, design: .serif)).foregroundStyle(Color(palette.text))
                                .frame(maxHeight: .infinity)
                            Capsule().fill(Color(palette.accent)).frame(width: 16, height: 3).padding(.bottom, 5)
                        }
                        .frame(width: 44, height: 36)
                        .overlay {
                            RoundedRectangle(cornerRadius: 7)
                                .strokeBorder(selection == palette ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: selection == palette ? 2 : 1)
                        }
                        Text(palette.title).font(.caption).foregroundStyle(selection == palette ? .primary : .secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("配色：\(palette.title)")
                .accessibilityAddTraits(selection == palette ? [.isButton, .isSelected] : .isButton)
            }
        }
    }
}

#if os(iOS)
/// 手机上换 App 图标（Ulysses 的备选图标）：墨蓝（默认）、浅色、黑色。换了系统会弹一句「已更改图标」。
struct AppIconChooser: View {
    @State private var current = UIApplication.shared.alternateIconName
    private let icons: [(name: String?, title: String, preview: String)] = [
        (nil, "墨蓝", "IconPreview-Default"),
        ("AppIcon-Light", "浅色", "IconPreview-Light"),
        ("AppIcon-Black", "黑色", "IconPreview-Black"),
    ]

    var body: some View {
        HStack(spacing: 18) {
            ForEach(icons, id: \.title) { icon in
                Button {
                    guard current != icon.name else { return }
                    Task {
                        do {
                            try await UIApplication.shared.setAlternateIconName(icon.name)
                            current = icon.name
                        } catch {
                            DebugLog.write("app icon: \(error.localizedDescription)")
                        }
                    }
                } label: {
                    VStack(spacing: 6) {
                        Image(icon.preview).resizable().frame(width: 60, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(current == icon.name ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: current == icon.name ? 2.5 : 1)
                            }
                        Text(icon.title).font(.caption).foregroundStyle(current == icon.name ? .primary : .secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(icon.title)
                .accessibilityAddTraits(current == icon.name ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }
}
#endif

#if os(macOS)
/// 打开方式：访达里双击 .md 用哪个 App（比如原来默认用 Ulysses，可以一键换成默认用 Folio）。
/// 点一下请系统换成 Folio；系统不让就照着下面那行在访达里手动换。看的是 bundle id，不是哪一份 Folio.app（调试版、正式版都算）。
struct DefaultAppSection: View {
    private static let markdown = UTType("net.daringfireball.markdown") ?? .plainText
    @State private var current: URL?
    @State private var failed = false

    private var isFolio: Bool {
        current.flatMap { Bundle(url: $0)?.bundleIdentifier } == Bundle.main.bundleIdentifier
    }

    private var currentName: String {
        guard let current else { return "（没有）" }
        return FileManager.default.displayName(atPath: current.path).replacingOccurrences(of: ".app", with: "")
    }

    var body: some View {
        Section {
            LabeledContent("Markdown 文件（.md）") {
                if isFolio {
                    Label("用 Ithaca 打开", systemImage: "checkmark").foregroundStyle(.secondary)
                } else {
                    Button("改成用 Ithaca 打开") { makeDefault() }
                }
            }
        } header: {
            Text("打开方式")
        } footer: {
            Text(footer)
        }
        .onAppear(perform: refresh)
    }

    private var footer: String {
        if failed {
            return "系统没让 Ithaca 自己改。手动换：访达里右键一份 .md →「显示简介」→「打开方式」选 Ithaca →「全部更改…」。"
        }
        let how = "文稿库和外部文件夹里的直接跳到那一篇；别处的放在侧栏「打开文件」里，改动写回原文件，不拷进文稿库。"
        return isFolio ? "双击 .md 用 Ithaca 打开：\(how)" : "现在双击 .md 用「\(currentName)」打开。换成 Ithaca 后，\(how)"
    }

    private func refresh() {
        current = NSWorkspace.shared.urlForApplication(toOpen: Self.markdown)
    }

    private func makeDefault() {
        Task {
            do {
                try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: Self.markdown)
                failed = false
                DebugLog.write("default app for markdown: set to Ithaca")
            } catch {
                failed = true
                DebugLog.write("default app for markdown failed: \(error.localizedDescription)")
            }
            refresh()
        }
    }
}
#endif
