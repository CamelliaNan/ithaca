#if os(macOS)
import AppKit
#else
import UIKit
#endif
import FolioKit
import Foundation

/// folio:// 链接（别的 App、快捷指令、外部的 AI 助手发来的）：解析在 FolioKit（FolioURL），执行用和快捷指令共用的那几个（ExternalActions），
/// 做完按 x-success / x-error 回调。打开、搜索在收到链接的那个窗口里做。
extension LibraryCore {
    func handle(_ url: URL, in window: LibraryModel) {
        DebugLog.write("open url: \(url.absoluteString)")
        // 没有窗口时链接会新开一个，它的 onAppear 可能还没到
        window.attach()
        let callbacks = FolioURL.callbacks(of: url)
        do {
            let request = try FolioURL.parse(url).mapError(FolioActionError.init).get()
            let result = try perform(request.command, in: window)
            if let success = callbacks.success { openCallback(FolioURL.callback(success, result)) }
        } catch {
            let e = error as? FolioActionError
            let message = e?.errorDescription ?? error.localizedDescription
            DebugLog.write("open url failed: \(message)")
            if let fail = callbacks.error {
                openCallback(FolioURL.callback(fail, ["errorCode": e?.code ?? "failed", "errorMessage": message]))
            } else {
                window.errorMessage = message
            }
        }
    }

    /// 不是哪个窗口收到的链接（主屏快捷操作）：交给前面的窗口；还没有窗口（冷启动）就等第一个窗口出来。
    func handleLink(_ url: URL) {
        if let w = activeWindow ?? allWindows.first {
            handle(url, in: w)
        } else {
            pendingLinks.append(url)
        }
    }

    private func perform(_ command: FolioURL.Command, in window: LibraryModel) throws -> [String: String] {
        switch command {
        case .getVersion:
            let info = Bundle.main.infoDictionary ?? [:]
            return ["apiVersion": "1",
                    "version": info["CFBundleShortVersionString"] as? String ?? "",
                    "buildNumber": info["CFBundleVersion"] as? String ?? ""]

        case .search(let query):
            window.show(.search(query))
            return [:]

        case .open(let id):
            if let url = try? sheet(id) {
                window.show(.sheet(url))
            } else {
                window.show(.folder(try folder(id)))
            }
            return [:]

        case .newGroup(let name, let parent):
            let url = try createGroup(name: name, in: try folder(parent))
            return ["targetId": identifier(of: url)]

        case .newSheet(let text, let group, let open):
            let url = try createSheet(text: text, in: try group.map { try folder($0) })
            if open { window.show(.sheet(url)) }
            return ["targetId": identifier(of: url)]

        case .openList(let list):
            window.show(.list(list == .all ? .all : list == .recent ? .recent : .favorites))
            return [:]

        case .openLast:
            guard let url = lastSheet() else { throw FolioActionError.badRequest("还没打开过文稿") }
            window.show(.sheet(url))
            return ["targetId": identifier(of: url)]

        case .insert(let id, let text, let position):
            let url = try sheet(id)
            try insert(text, into: url, at: position)
            return ["targetId": identifier(of: url)]
        }
    }

    private func openCallback(_ url: URL) {
        DebugLog.write("callback: \(url.absoluteString)")
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }
}
