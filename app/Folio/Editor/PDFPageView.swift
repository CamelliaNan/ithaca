import FolioKit
import PDFKit
import SwiftUI

/// PDF（工作文件夹里 PDF 往往很多）：组里的 PDF 点开在编辑器那栏看——连续往下滚、按栏宽排。
/// Mac 上 ⌘F 查找（和网页同一条查找条）、⌘+ / ⌘- / ⌘0 缩放（和网页同一个大小）、工具栏显示第几页、「在『预览』中打开」去打印标注；
/// 手机顶上一条标题，PDF 自带的查找（接键盘 ⌘F）
struct PDFPageView: View {
    let url: URL
    var slot: EditorSlot = .primary
    @Environment(LibraryModel.self) private var library

    var body: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            HStack(spacing: 10) {
                Label(url.deletingPathExtension().lastPathComponent, systemImage: "doc.richtext")
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Text(library.pdfPosition[slot].map { "第 \($0.page) / \($0.count) 页" } ?? "PDF")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                ShareLink(item: url) { Label("共享", systemImage: "square.and.arrow.up") }
                    .labelStyle(.iconOnly)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            Divider()
            #endif
            PDFFileView(url: url, zoom: library.pageZoom) { [slot] position in
                if library.pdfPosition[slot] != position { library.pdfPosition[slot] = position }
            }
        }
    }
}

/// 读一个 PDF 显示出来；翻到哪一页报给工具栏
struct PDFFileView: PlatformViewRepresentable {
    let url: URL
    /// 1 = 按栏宽；别的是在按栏宽的基础上放大缩小
    let zoom: Double
    let report: (PDFPosition) -> Void

    @MainActor
    final class Coordinator: NSObject {
        var loaded: URL?
        var appliedZoom: Double?
        var report: ((PDFPosition) -> Void)?
        weak var pdfView: PDFView?
        var observer: NSObjectProtocol?

        func reportPage() {
            guard let view = pdfView, let document = view.document, let page = view.currentPage else { return }
            report?(PDFPosition(page: document.index(for: page) + 1, count: document.pageCount))
        }

        /// 1 = 跟着栏宽走（autoScales）；别的：按栏宽的大小乘上它
        func apply(zoom: Double, to view: PDFView) {
            appliedZoom = zoom
            if abs(zoom - 1) < 0.001 {
                view.autoScales = true
            } else {
                view.autoScales = true
                let fit = view.scaleFactorForSizeToFit > 0 ? view.scaleFactorForSizeToFit : view.scaleFactor
                view.autoScales = false
                view.scaleFactor = fit * zoom
            }
            #if DEBUG
            DebugLog.write("pdf zoom: \(zoom) scale=\(String(format: "%.2f", view.scaleFactor)) fit=\(String(format: "%.2f", view.scaleFactorForSizeToFit)) width=\(Int(view.bounds.width))")
            #endif
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    private func makePDFView(_ coordinator: Coordinator) -> PDFView {
        #if os(macOS)
        let view = FolioPDFView()
        view.backgroundColor = .underPageBackgroundColor
        #else
        let view = PDFView()
        view.backgroundColor = .secondarySystemBackground
        view.isFindInteractionEnabled = true
        #endif
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.autoScales = true
        coordinator.pdfView = view
        coordinator.observer = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak coordinator] _ in
            MainActor.assumeIsolated { coordinator?.reportPage() }
        }
        return view
    }

    private func update(_ view: PDFView, _ coordinator: Coordinator) {
        coordinator.report = report
        if coordinator.loaded != url {
            coordinator.loaded = url
            view.document = PDFDocument(url: url)
            DebugLog.write("pdf: \(url.lastPathComponent) \(view.document?.pageCount ?? -1) pages")
            coordinator.appliedZoom = nil
            coordinator.reportPage()
        }
        if coordinator.appliedZoom.map({ abs($0 - zoom) > 0.001 }) ?? true {
            // 刚放进文档时还没排版，下一轮再按栏宽算
            DispatchQueue.main.async { [zoom] in coordinator.apply(zoom: zoom, to: view) }
            coordinator.appliedZoom = zoom
        }
    }

    #if os(macOS)
    func makeNSView(context: Context) -> FindHost {
        let pdfView = makePDFView(context.coordinator) as! FolioPDFView
        let host = FindHost(content: pdfView, engine: PDFFindEngine(pdfView: pdfView))
        pdfView.findBar = host.findBar
        #if DEBUG
        // 自测：`-FolioPageFindTest <字>` 读完就找这几个字再跳一处（网页、PDF 都认）
        if let query = UserDefaults.standard.string(forKey: "FolioPageFindTest") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { host.findBar.selfTest(query) }
        }
        #endif
        return host
    }
    func updateNSView(_ host: FindHost, context: Context) { update(host.content as! PDFView, context.coordinator) }
    static func dismantleNSView(_ host: FindHost, coordinator: Coordinator) {
        if let observer = coordinator.observer { NotificationCenter.default.removeObserver(observer) }
    }
    #else
    func makeUIView(context: Context) -> PDFView { makePDFView(context.coordinator) }
    func updateUIView(_ view: PDFView, context: Context) { update(view, context.coordinator) }
    static func dismantleUIView(_ view: PDFView, coordinator: Coordinator) {
        if let observer = coordinator.observer { NotificationCenter.default.removeObserver(observer) }
    }
    #endif
}

#if os(macOS)
/// ⌘F / ⌘G / ⌘E 交给查找条
final class FolioPDFView: PDFView {
    weak var findBar: FindBar?

    override func performTextFinderAction(_ sender: Any?) {
        guard let findBar, let tag = (sender as? NSValidatedUserInterfaceItem)?.tag, findBar.perform(tag: tag) else {
            return super.performTextFinderAction(sender)
        }
    }

    @objc func performFindPanelAction(_ sender: Any?) { performTextFinderAction(sender) }
}

/// PDF 里找：不分大小写，所有匹配标黄、当前这处选中并翻过去
final class PDFFindEngine: FindEngine {
    private weak var pdfView: PDFView?
    private var matches: [PDFSelection] = []
    private var index = -1

    init(pdfView: PDFView) { self.pdfView = pdfView }

    var placeholder: String { "在 PDF 里查找" }
    var contentView: NSView? { pdfView }

    func search(_ query: String, _ done: @escaping (Int, Int) -> Void) {
        matches = pdfView?.document?.findString(query, withOptions: [.caseInsensitive]) ?? []
        index = matches.isEmpty ? -1 : 0
        paint()
        done(index + 1, matches.count)
    }

    func step(_ direction: Int, _ done: @escaping (Int, Int) -> Void) {
        if !matches.isEmpty {
            index = (index + direction + matches.count) % matches.count
            paint()
        }
        done(index + 1, matches.count)
    }

    func clear() {
        matches = []
        index = -1
        pdfView?.highlightedSelections = nil
        pdfView?.clearSelection()
    }

    func selectedText(_ done: @escaping (String?) -> Void) { done(pdfView?.currentSelection?.string) }

    private func paint() {
        guard let pdfView else { return }
        pdfView.highlightedSelections = matches.map { match in
            let copy = (match.copy() as? PDFSelection) ?? match
            copy.color = NSColor.systemYellow.withAlphaComponent(0.55)
            return copy
        }
        guard matches.indices.contains(index) else { pdfView.clearSelection(); return }
        pdfView.setCurrentSelection(matches[index], animate: false)
        pdfView.go(to: matches[index])
    }
}
#endif

#if os(macOS)
extension PDFFiles {
    /// 在「预览」里打开（打印、标注、签名）；找不到「预览」就用默认的 App
    @MainActor
    static func openInPreview(_ url: URL) {
        if let preview = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview") {
            NSWorkspace.shared.open([url], withApplicationAt: preview, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }
}
#endif
