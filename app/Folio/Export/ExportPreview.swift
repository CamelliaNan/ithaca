import FolioKit
import PDFKit
import SwiftUI
import WebKit

/// 导出预览（Ulysses 的 ⇧⌘P）：选格式、样式，改字体字号段落纸张页码目录，看排出来的样子，满意了再导出。
/// PDF 预览就是真的 PDF；Word 用同样的样式排成 PDF 看大致的样子；电子书、网页看网页。
/// 正文那边一存盘，预览跟着重排（Mac 上是单独的窗口，可以和编辑器并排）。
struct ExportPreviewView: View {
    let target: ExportTarget
    @Environment(LibraryCore.self) private var core
    @Environment(ExportStyles.self) private var styles
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showControls = false
    #endif
    @State private var format: ExportFormat = .pdf
    @State private var draft: ExportStyle = .standard
    @State private var preview: Preview = .loading
    @State private var isRendering = false
    @State private var started = false
    @State private var exportFile: ExportFile?
    @State private var isExporting = false
    @State private var errorMessage: String?
    @State private var naming = false
    @State private var newName = ""

    enum Preview: Equatable {
        case loading
        case pdf(Data)
        case html(String)
        case text(String)
        case failed(String)
    }

    private struct RenderKey: Hashable {
        var format: ExportFormat
        var style: ExportStyle
        var author: String
        var saves: Int
    }

    var body: some View {
        layout
            .onAppear {
                guard !started else { return }
                started = true
                format = styles.lastFormat
                draft = core.exportStyle(for: target.urls, styles: styles)
            }
            .task(id: RenderKey(format: format, style: draft, author: styles.author, saves: core.saveCount)) {
                guard started else { return }
                await render()
            }
            .onChange(of: draft) { _, s in if !s.isBuiltIn { styles.update(s) } }
            .fileExporter(isPresented: $isExporting, document: exportFile, contentType: exportFile?.contentType ?? .data,
                          defaultFilename: exportFile?.filename) { _ in exportFile = nil }
            .alert("存成我的样式", isPresented: $naming) {
                TextField("名字", text: $newName)
                Button("存") {
                    draft = styles.saveAsNew(draft, name: newName)
                    core.rememberExportStyle(draft.id, for: target.urls)
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("存在这台设备上，以后导出时可以直接选。")
            }
            .alert("导出没成功", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("好") {}
            } message: {
                Text(errorMessage ?? "")
            }
    }

    // MARK: - 排版

    @ViewBuilder
    private var layout: some View {
        #if os(macOS)
        HStack(spacing: 0) {
            controls.frame(width: 300)
            Divider()
            previewArea
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("导出…") { Task { await export() } }
                    .keyboardShortcut("e")
            }
        }
        .navigationTitle("导出预览：\(target.title)")
        #else
        NavigationStack {
            Group {
                if sizeClass == .regular {
                    HStack(spacing: 0) {
                        controls.frame(width: 320)
                        Divider()
                        previewArea
                    }
                } else {
                    previewArea
                }
            }
            .navigationTitle(target.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                if sizeClass != .regular {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("格式与样式", systemImage: "slider.horizontal.3") { showControls = true }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("导出…") { Task { await export() } }
                }
            }
            .sheet(isPresented: $showControls) {
                NavigationStack {
                    controls
                        .navigationTitle("格式与样式")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("好") { showControls = false } } }
                }
                .presentationDetents([.medium, .large])
            }
        }
        #endif
    }

    @ViewBuilder
    private var previewArea: some View {
        ZStack {
            switch preview {
            case .loading:
                ProgressView()
            case .pdf(let data):
                PDFPreview(data: data)
            case .html(let html):
                HTMLPreview(html: html)
            case .text(let text):
                ScrollView {
                    Text(text)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
            case .failed(let message):
                ContentUnavailableView("预览不出来", systemImage: "exclamationmark.triangle", description: Text(message))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            if let note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                    .padding(10)
            }
        }
        .overlay(alignment: .topTrailing) {
            if isRendering, preview != .loading {
                ProgressView().controlSize(.small).padding(10)
            }
        }
    }

    private var note: String? {
        switch format {
        case .docx: "Word 里大致是这个样子；目录的页码 Word 打开时更新"
        case .epub: "电子书的字号、翻页由阅读器管，这里是大致的样子"
        case .richText: "贴进 Pages / Word 时大致是这个样子"
        case .textBundle, .textPack: "正文是这份 Markdown，图片放在里面的 assets 文件夹；Bear、iA Writer、Ulysses 都认"
        default: nil
        }
    }

    // MARK: - 设置

    private var modified: Bool { draft.isBuiltIn && draft != styles.style(id: draft.id) }

    private var controls: some View {
        @Bindable var styles = styles
        return Form {
            Section {
                Picker("格式", selection: $format) {
                    ForEach(ExportFormat.allCases) { Text($0.title).tag($0) }
                }
            }
            if format.usesStyle || format == .richText {
                Section("样式") {
                    Picker("样式", selection: Binding(get: { draft.id }, set: { id in
                        if let s = styles.style(id: id) {
                            draft = s
                            // 项目里的记在项目上；别的记成「上次用的」
                            if !core.rememberExportStyle(id, for: target.urls) { styles.selectedID = id }
                        }
                    })) {
                        ForEach(styles.all) { Text($0.name).tag($0.id) }
                    }
                    if modified {
                        HStack {
                            Text("改过了，还没存").foregroundStyle(.secondary)
                            Spacer()
                            Button("还原") { draft = styles.style(id: draft.id) ?? draft }
                        }
                    }
                    Button(draft.isBuiltIn ? "存成我的样式…" : "另存一份…") {
                        newName = draft.isBuiltIn ? "\(draft.name)（我的）" : "\(draft.name) 2"
                        naming = true
                    }
                    if !draft.isBuiltIn {
                        Button("删除这套样式", role: .destructive) {
                            styles.delete(draft.id)
                            draft = styles.selected
                        }
                    }
                }
                Section("文字") {
                    Picker("字体", selection: $draft.font) {
                        Text("宋体（衬线）").tag(ExportStyle.Font.serif)
                        Text("苹方（无衬线）").tag(ExportStyle.Font.sans)
                    }
                    if format != .epub {
                        Stepper("字号 \(number(draft.fontSize)) 点", value: $draft.fontSize, in: 8...20, step: 0.5)
                    }
                    LabeledContent("行高 \(number(draft.lineHeight))") {
                        Slider(value: $draft.lineHeight, in: 1.2...2.4, step: 0.05)
                    }
                    LabeledContent("段后空 \(number(draft.paragraphSpacing))") {
                        Slider(value: $draft.paragraphSpacing, in: 0...1.5, step: 0.1)
                    }
                    Toggle("段首空两字", isOn: $draft.firstLineIndent)
                    Toggle("两端对齐", isOn: $draft.justify)
                    Toggle("标题居中", isOn: $draft.centerHeadings)
                    Toggle("分隔线画成「＊ ＊ ＊」", isOn: $draft.ornamentalDivider)
                    if target.urls.count > 1, format != .epub {
                        Picker("篇与篇之间", selection: $draft.sheetSeparator) {
                            ForEach(ExportStyle.SheetSeparator.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                    }
                }
                if format == .pdf || format == .docx {
                    Section("页面") {
                        Picker("纸张", selection: $draft.paper) {
                            ForEach(ExportStyle.Paper.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        Stepper("页边距 \(Int(draft.margin)) 毫米", value: $draft.margin, in: 10...40, step: 1)
                        Toggle("页码", isOn: $draft.pageNumbers)
                    }
                }
                if format != .html {
                    Section("目录") {
                        if format == .epub {
                            Text("电子书总带目录（阅读器里的目录）").foregroundStyle(.secondary)
                        } else {
                            Toggle("前面放一页目录", isOn: $draft.tableOfContents)
                        }
                        if draft.tableOfContents || format == .epub {
                            Stepper("列到第 \(draft.tocDepth) 级标题", value: $draft.tocDepth, in: 1...3)
                        }
                    }
                }
                if format == .docx || format == .epub || format == .pdf {
                    Section {
                        TextField("作者", text: $styles.author, prompt: Text("名字"))
                    } header: {
                        Text("作者")
                    } footer: {
                        Text("写进文件信息里（电子书的作者、Word 的作者）")
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func number(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.2f", v).replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
    }

    // MARK: - 排 / 导出

    private func render() async {
        // 停一下再排：拖滑块、连着打字时不一直重排
        try? await Task.sleep(for: .milliseconds(preview == .loading ? 0 : 350))
        guard !Task.isCancelled else { return }
        isRendering = true
        defer { isRendering = false }
        do {
            let separator = format.usesStyle || format == .richText ? MarkdownExport.sheetBreakMarker : "----"
            let md = try ExportService.combinedMarkdown(target.urls, library: core, separator: separator)
            let next: Preview
            switch format {
            case .pdf, .docx:
                next = .pdf(try await PDFMaker(markdown: md, title: target.title, author: styles.author, style: draft).make())
            case .epub:
                next = .html(ExportService.embedImages(MarkdownExport.htmlDocument(md, title: target.title, style: draft, media: .ebook)))
            case .html, .richText:
                next = .html(ExportService.embedImages(MarkdownExport.htmlDocument(md, title: target.title, style: draft, media: .screen)))
            case .markdown, .textBundle, .textPack:
                next = .text(md.replacingOccurrences(of: MarkdownExport.sheetBreakMarker, with: "----"))
            case .plainText:
                next = .text(MarkdownExport.plainText(md))
            }
            guard !Task.isCancelled else { return }
            preview = next
        } catch {
            guard !Task.isCancelled else { return }
            preview = .failed(error.localizedDescription)
        }
    }

    private func export() async {
        core.flushEditors()
        do {
            exportFile = try await ExportService.file(format, urls: target.urls, title: target.title, style: draft, author: styles.author, library: core)
            styles.lastFormat = format
            if draft.isBuiltIn, !modified, !core.rememberExportStyle(draft.id, for: target.urls) { styles.selectedID = draft.id }
            isExporting = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - PDF / 网页预览

#if os(macOS)
typealias PlatformViewRepresentable = NSViewRepresentable
#else
typealias PlatformViewRepresentable = UIViewRepresentable
#endif

/// 预览 PDF：换了内容还停在原来那一页。
struct PDFPreview: PlatformViewRepresentable {
    let data: Data

    final class Coordinator {
        var data: Data?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    private func make() -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        return view
    }

    private func update(_ view: PDFView, _ coordinator: Coordinator) {
        guard coordinator.data != data else { return }
        coordinator.data = data
        let index = view.currentPage.flatMap { view.document?.index(for: $0) } ?? 0
        view.document = PDFDocument(data: data)
        if index > 0, let doc = view.document, doc.pageCount > 0, let page = doc.page(at: min(index, doc.pageCount - 1)) {
            view.go(to: page)
        }
    }

    #if os(macOS)
    func makeNSView(context: Context) -> PDFView { make() }
    func updateNSView(_ view: PDFView, context: Context) { update(view, context.coordinator) }
    #else
    func makeUIView(context: Context) -> PDFView { make() }
    func updateUIView(_ view: PDFView, context: Context) { update(view, context.coordinator) }
    #endif
}

/// 预览网页 / 电子书：换了内容还停在原来滚到的地方。
struct HTMLPreview: PlatformViewRepresentable {
    let html: String

    final class Coordinator: NSObject, WKNavigationDelegate {
        var html: String?
        var scrollY: Double = 0

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard scrollY > 0 else { return }
            webView.evaluateJavaScript("window.scrollTo(0, \(scrollY))")
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    private func make(_ coordinator: Coordinator) -> WKWebView {
        let view = WKWebView()
        view.navigationDelegate = coordinator
        return view
    }

    private func update(_ view: WKWebView, _ coordinator: Coordinator) {
        guard coordinator.html != html else { return }
        let first = coordinator.html == nil
        coordinator.html = html
        if first {
            view.loadHTMLString(html, baseURL: nil)
            return
        }
        view.evaluateJavaScript("window.scrollY") { value, _ in
            coordinator.scrollY = (value as? Double) ?? 0
            view.loadHTMLString(html, baseURL: nil)
        }
    }

    #if os(macOS)
    func makeNSView(context: Context) -> WKWebView { make(context.coordinator) }
    func updateNSView(_ view: WKWebView, context: Context) { update(view, context.coordinator) }
    #else
    func makeUIView(context: Context) -> WKWebView { make(context.coordinator) }
    func updateUIView(_ view: WKWebView, context: Context) { update(view, context.coordinator) }
    #endif
}
