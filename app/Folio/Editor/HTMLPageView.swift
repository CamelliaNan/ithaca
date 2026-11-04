import FolioKit
import SwiftUI
import WebKit

/// 网页（.html）：列表里点一篇网页，编辑器那栏显示成网页（访达打开的、外部文件夹里的网页能直接看）。
/// Mac 上像浏览器一样看：⌘F 页内查找（FindBar）、⌘+ / ⌘- / ⌘0 缩放、点链接留在 Folio 里（⌘[ 返回）。
/// 手机顶上一条：标题、「刷新」「在浏览器中打开」「导入成文稿」，链接交给浏览器开。
struct HTMLPageView: View {
    let url: URL
    var slot: EditorSlot = .primary
    @Environment(LibraryModel.self) private var library
    @Environment(\.openURL) private var openURL
    /// 点「刷新」加一，网页重新读文件
    @State private var reloads = 0

    var body: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            header
            Divider()
            HTMLFileView(url: url, readAccess: library.pageReadAccess(for: url), reloads: reloads + library.pageReloadRequest)
            #else
            // Mac 上标题、刷新、在浏览器中打开、导入在窗口工具栏里（EditorArea.pageControls），页面从顶上直接开始
            HTMLFileView(url: url, readAccess: library.pageReadAccess(for: url), reloads: library.pageReloadRequest,
                         browsing: PageBrowsing(zoom: library.pageZoom,
                                                request: library.pageNavigationRequest[slot] ?? PageNavigationRequest(),
                                                report: { [slot] nav in
                                                    if library.pageNavigation[slot] != nav { library.pageNavigation[slot] = nav }
                                                }))
            #endif
        }
    }

    #if os(iOS)
    private var header: some View {
            HStack(spacing: 10) {
                Label(url.deletingPathExtension().lastPathComponent, systemImage: "globe")
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Text("网页 · 只看").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if HTMLPages.twin(of: url) != nil {
                    // 同名的 .md（先写的那一版）：并排看 / 跳过去
                    Button { library.showSideBySide(url) } label: { Label("md 版", systemImage: "doc.text") }
                        .labelStyle(.titleAndIcon)
                        .font(.caption)
                        .help("和同名的 .md 并排看（左边改字，右边是这个网页）")
                }
                HStack(spacing: 12) {
                    Button { reloads += 1 } label: { Label("刷新", systemImage: "arrow.clockwise") }
                        .help("文件改过了：重新读一遍")
                    Button { openURL(url) } label: { Label("在浏览器中打开", systemImage: "safari") }
                        .help("在浏览器中打开")
                    Button { library.importFiles([url]) } label: { Label("导入成文稿", systemImage: "square.and.arrow.down") }
                        .disabled(library.root == nil)
                        .help("把网页里的字转成一篇 Markdown 文稿，放进眼前的组（网页本身不动）")
                }
                .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 14).padding(.vertical, 8)
    }
    #endif
}

/// 只看网页时像浏览器（Mac）：缩放多少、要不要后退 / 前进、点了链接以后报给工具栏
struct PageBrowsing {
    var zoom: Double
    var request: PageNavigationRequest
    var report: (PageNavigation) -> Void
}

/// 读一个网页文件显示出来。
/// 只看（Mac）：链接留在 Folio 里；手机、改源码时：链接、新窗口交给系统（浏览器）开。
/// 改源码时（Mac）右边那个也是它：按汇报时的宽度排版再缩到栏宽、重读时停在原来滚到的地方、点一句话告诉源码那边。
struct HTMLFileView: PlatformViewRepresentable {
    let url: URL
    let readAccess: URL
    let reloads: Int
    /// 按这个宽度排版，再按比例缩到栏宽（不挤成手机版）；nil 就按栏宽排
    var layoutWidth: CGFloat? = nil
    /// 点了网页上的一句（改源码时）：源码那边跳过去。nil 就不管点击
    var onPick: ((HTMLSource.Pick) -> Void)? = nil
    /// 只看网页时像浏览器（Mac）：链接留在里面、缩放、后退前进。nil 就是链接交给浏览器
    var browsing: PageBrowsing? = nil

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var loaded: (URL, Int)?
        var onPick: ((HTMLSource.Pick) -> Void)?
        var browsing: PageBrowsing?
        var readAccess: URL?
        /// 重读之前滚到的地方（重读完滚回去）
        var restoreScroll: (Double, Double)?
        /// 处理过的后退 / 前进是第几次（视图重建时不重放旧的）
        var handledRequest = 0
        /// 读完第一次时把光标放进网页（⌘F、方向键滚动就对着它）
        var focused = false
        weak var webView: WKWebView?
        var observations: [NSKeyValueObservation] = []

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard action.navigationType == .linkActivated, let target = action.request.url else {
                decisionHandler(.allow)
                return
            }
            // 页内跳转（#小标题）照常
            if target.isFileURL && target.path == webView.url?.path {
                decisionHandler(.allow)
                return
            }
            // 只看（Mac）：网址、能读到的本地网页就在这里打开；别的（邮件、读不到的文件）交给系统
            if browsing != nil, opensInside(target) {
                decisionHandler(.allow)
                return
            }
            open(target)
            decisionHandler(.cancel)
        }

        /// 点的是下载（压缩包之类网页里显示不了的）：交给系统
        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
            if !response.canShowMIMEType, let target = response.response.url {
                open(target)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            // 要开新窗口的链接：只看时就在这里打开，不然交给浏览器
            if let target = action.request.url {
                if browsing != nil, opensInside(target) { webView.load(action.request) } else { open(target) }
            }
            return nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            #if DEBUG
            probePick(webView)
            probeLinks(webView)
            #if os(macOS)
            // 自测：`-FolioPageFindTest <字>` 读完就打开查找条找这几个字、再跳一下
            if browsing != nil, let query = UserDefaults.standard.string(forKey: "FolioPageFindTest"),
               let host = webView.superview as? FindHost, !host.findBar.isVisible {
                host.findBar.selfTest(query)
            }
            #endif
            #endif
            #if os(macOS)
            if browsing != nil, !focused {
                focused = true
                webView.window?.makeFirstResponder(webView)
            }
            #endif
            reportNavigation()
            #if os(macOS)
            (webView.superview as? FindHost)?.findBar.contentDidLoad()
            #endif
            guard let (x, y) = restoreScroll else { return }
            restoreScroll = nil
            webView.evaluateJavaScript("window.scrollTo({left: \(x), top: \(y), behavior: 'instant'})")
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == HTMLFileView.pickMessage, let body = message.body as? [String: Any],
                  let text = body["text"] as? String else { return }
            let offset = (body["offset"] as? NSNumber)?.intValue ?? 0
            let occurrence = (body["occurrence"] as? NSNumber)?.intValue ?? 0
            onPick?(HTMLSource.Pick(text: text, offset: offset, occurrence: occurrence))
        }

        /// 能后退、能前进、现在在哪：告诉工具栏和菜单
        func reportNavigation() {
            guard let browsing, let webView else { return }
            #if DEBUG
            DebugLog.write("html nav: back=\(webView.canGoBack) forward=\(webView.canGoForward) \(webView.url?.lastPathComponent ?? "-") zoom=\(webView.pageZoom)")
            #endif
            browsing.report(PageNavigation(canGoBack: webView.canGoBack, canGoForward: webView.canGoForward, current: webView.url))
        }

        /// 网址、能读到的本地网页
        private func opensInside(_ target: URL) -> Bool {
            if let scheme = target.scheme?.lowercased(), scheme == "http" || scheme == "https" { return true }
            guard target.isFileURL, let readAccess else { return false }
            return target.standardizedFileURL.path.hasPrefix(readAccess.standardizedFileURL.path)
        }

        private func open(_ target: URL) {
            #if os(macOS)
            NSWorkspace.shared.open(target)
            #else
            UIApplication.shared.open(target)
            #endif
        }

        #if DEBUG
        /// 自测（调试版）：`-FolioPageClickTest "链接上的字|另一个"` 只看网页时，每读完一页就点一个还没点过、这一页上有的链接（后台点不进网页时用）
        private static var clickedLinks: Set<String> = []
        private func probeLinks(_ webView: WKWebView) {
            guard browsing != nil, let list = UserDefaults.standard.string(forKey: "FolioPageClickTest") else { return }
            for text in list.split(separator: "|").map(String.init) where !Self.clickedLinks.contains(text) {
                guard let data = try? JSONEncoder().encode(text), let literal = String(data: data, encoding: .utf8) else { continue }
                let js = "(() => { const a = [...document.querySelectorAll('a')].find(a => a.textContent.includes(\(literal))); if (!a) return 'none'; a.click(); return a.href; })()"
                webView.evaluateJavaScript(js) { result, _ in
                    MainActor.assumeIsolated {
                        guard let href = result as? String, href != "none" else { return }
                        Self.clickedLinks.insert(text)
                        DebugLog.write("selftest link click: \(text) → \(href)")
                    }
                }
                return
            }
        }

        /// 自测（调试版）：`-FolioSourcePickTest <字>` 改源码时网页读完，自己点一下第一处有这几个字的地方（后台点不进网页时用）
        private static var probed = false
        private func probePick(_ webView: WKWebView) {
            guard onPick != nil, !Self.probed, let probe = UserDefaults.standard.string(forKey: "FolioSourcePickTest"),
                  let data = try? JSONEncoder().encode(probe), let literal = String(data: data, encoding: .utf8) else { return }
            Self.probed = true
            let js = """
            (() => {
              const t = \(literal);
              const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
              for (let n = w.nextNode(); n; n = w.nextNode()) {
                const i = n.textContent.indexOf(t);
                if (i < 0) continue;
                n.parentElement.scrollIntoView({block: 'center'});
                const r = document.createRange(); r.setStart(n, i + 1); r.setEnd(n, i + 2);
                const b = r.getBoundingClientRect();
                n.parentElement.dispatchEvent(new MouseEvent('click', {clientX: b.left + 1, clientY: b.top + b.height / 2, bubbles: true, cancelable: true}));
                return 'clicked';
              }
              return 'not found';
            })()
            """
            webView.evaluateJavaScript(js) { result, _ in DebugLog.write("selftest pick probe: \(String(describing: result))") }
        }
        #endif
    }

    static let pickMessage = "folioPick"

    /// 改源码时塞进网页的一段：点哪一句，把那段字、点在第几个字、同样的字前面有几段告诉 Folio；被点的那段描个框。
    /// 链接这时不跳（要改链接上的字）。样式、脚本里的字不算（源码那边也不算）
    private static let pickScript = """
    (() => {
      const style = document.createElement('style');
      style.textContent = '.folio-picked{outline:2px solid #0B63CE !important;outline-offset:2px !important;border-radius:3px}';
      document.documentElement.appendChild(style);
      const skip = n => { const p = n.parentElement; return !p || p.closest('script,style,template,noscript'); };
      document.addEventListener('click', e => {
        let node = null, offset = 0;
        const r = document.caretRangeFromPoint ? document.caretRangeFromPoint(e.clientX, e.clientY) : null;
        if (r && r.startContainer.nodeType === 3 && r.startContainer.textContent.trim() && !skip(r.startContainer)) {
          node = r.startContainer; offset = r.startOffset;
        }
        if (!node) {
          const w = document.createTreeWalker(e.target, NodeFilter.SHOW_TEXT,
            { acceptNode: n => n.textContent.trim() && !skip(n) ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP });
          node = w.nextNode(); offset = 0;
        }
        if (e.target.closest && e.target.closest('a[href]')) e.preventDefault();
        if (!node) return;
        let k = 0;
        const all = document.createTreeWalker(document.documentElement, NodeFilter.SHOW_TEXT);
        for (let n = all.nextNode(); n && n !== node; n = all.nextNode()) {
          if (!skip(n) && n.textContent === node.textContent) k++;
        }
        document.querySelectorAll('.folio-picked').forEach(x => x.classList.remove('folio-picked'));
        if (node.parentElement) node.parentElement.classList.add('folio-picked');
        window.webkit.messageHandlers.\(pickMessage).postMessage({ text: node.textContent, offset: offset, occurrence: k });
      }, true);
    })();
    """

    func makeCoordinator() -> Coordinator { Coordinator() }

    private func makeWebView(_ coordinator: Coordinator) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        if onPick != nil {
            let controller = configuration.userContentController
            controller.addUserScript(WKUserScript(source: Self.pickScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
            controller.add(WeakMessageHandler(coordinator), name: Self.pickMessage)
        }
        #if os(macOS)
        let view = FittingWebView(frame: .zero, configuration: configuration)
        view.layoutWidth = layoutWidth
        if browsing != nil {
            // 触控板双指左右划后退 / 前进，捏合放大
            view.allowsBackForwardNavigationGestures = true
            view.allowsMagnification = true
        }
        #else
        let view = WKWebView(frame: .zero, configuration: configuration)
        #endif
        view.navigationDelegate = coordinator
        view.uiDelegate = coordinator
        coordinator.webView = view
        coordinator.handledRequest = browsing?.request.serial ?? 0
        if browsing != nil {
            let changed: @Sendable (WKWebView, Any) -> Void = { [weak coordinator] _, _ in
                Task { @MainActor in coordinator?.reportNavigation() }
            }
            coordinator.observations = [
                view.observe(\.canGoBack) { v, c in changed(v, c) },
                view.observe(\.canGoForward) { v, c in changed(v, c) },
                view.observe(\.url) { v, c in changed(v, c) },
            ]
        }
        return view
    }

    private func update(_ view: WKWebView, _ coordinator: Coordinator) {
        coordinator.onPick = onPick
        coordinator.browsing = browsing
        coordinator.readAccess = readAccess
        if let browsing {
            #if os(macOS)
            if layoutWidth == nil, abs(view.pageZoom - browsing.zoom) > 0.001 { view.pageZoom = browsing.zoom }
            #endif
            if browsing.request.serial != coordinator.handledRequest {
                coordinator.handledRequest = browsing.request.serial
                if browsing.request.step < 0 { view.goBack() } else if browsing.request.step > 0 { view.goForward() }
            }
        }
        if let (u, n) = coordinator.loaded, u == url {
            guard n != reloads else { return }
            // 同一个网页重读（源码存了、点了刷新）：记下滚到哪，读完滚回去；绕过缓存（旁边的样式、图片也重读）
            coordinator.loaded = (url, reloads)
            view.evaluateJavaScript("[window.scrollX, window.scrollY]") { value, _ in
                MainActor.assumeIsolated {
                    if let xy = value as? [NSNumber], xy.count == 2 { coordinator.restoreScroll = (xy[0].doubleValue, xy[1].doubleValue) }
                    DebugLog.write("html page reload: \(url.lastPathComponent) keep scroll \(coordinator.restoreScroll.map { "\(Int($0.1))" } ?? "-")")
                    view.reloadFromOrigin()
                }
            }
            return
        }
        coordinator.loaded = (url, reloads)
        DebugLog.write("html page: \(url.lastPathComponent)")
        view.loadFileURL(url, allowingReadAccessTo: readAccess)
    }

    #if os(macOS)
    func makeNSView(context: Context) -> FindHost {
        let webView = makeWebView(context.coordinator) as! FittingWebView
        let host = FindHost(content: webView, engine: WebFindEngine(webView: webView))
        webView.findBar = host.findBar
        return host
    }
    func updateNSView(_ host: FindHost, context: Context) { update(host.webView, context.coordinator) }
    static func dismantleNSView(_ host: FindHost, coordinator: Coordinator) {
        coordinator.observations = []
        host.webView.configuration.userContentController.removeScriptMessageHandler(forName: pickMessage)
    }
    #else
    func makeUIView(context: Context) -> WKWebView { makeWebView(context.coordinator) }
    func updateUIView(_ view: WKWebView, context: Context) { update(view, context.coordinator) }
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.observations = []
        view.configuration.userContentController.removeScriptMessageHandler(forName: pickMessage)
    }
    #endif
}

/// 网页那边拿着它、它不拿着 Coordinator（不然谁都放不掉）
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?
    init(_ target: any WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

#if os(macOS)
extension FindHost {
    var webView: FittingWebView { content as! FittingWebView }
}

/// 栏比排版宽度窄时按比例缩小（网页照汇报时的样子排，不挤成手机版）；⌘F / ⌘G / ⌘E 交给查找条
final class FittingWebView: WKWebView {
    var layoutWidth: CGFloat?
    weak var findBar: FindBar?

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard let layoutWidth, newSize.width > 0 else { return }
        let zoom = min(1, max(0.35, newSize.width / layoutWidth))
        if abs(pageZoom - zoom) > 0.005 { pageZoom = zoom }
    }

    override func performTextFinderAction(_ sender: Any?) {
        guard let findBar, let tag = (sender as? NSValidatedUserInterfaceItem)?.tag, findBar.perform(tag: tag) else {
            return super.performTextFinderAction(sender)
        }
    }

    /// 有的菜单项走这个老名字，编号一样
    @objc func performFindPanelAction(_ sender: Any?) { performTextFinderAction(sender) }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if findBar != nil, item.action == #selector(performTextFinderAction(_:)) || item.action == #selector(performFindPanelAction(_:)) {
            return FindBar.handles(tag: item.tag)
        }
        return super.validateUserInterfaceItem(item)
    }
}
#endif
