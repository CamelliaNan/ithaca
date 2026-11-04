import FolioKit
import Foundation
import Observation
import SwiftUI

/// 编辑器设置：存在本机（UserDefaults，JSON），全 App 共用一份。
@MainActor
@Observable
final class SettingsStore {
    var editor: EditorSettings {
        didSet { save() }
    }

    private static let key = "editorSettings"

    init() {
        #if DEBUG
        // 调试：启动参数 -FolioEditorSettings '<JSON>' 直接用这份设置（自测用）
        // 不走 UserDefaults 的参数域：它会把值当属性列表解析，JSON 解析不了就丢了
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-FolioEditorSettings"), i + 1 < args.count,
           case let json = args[i + 1],
           let s = try? JSONDecoder().decode(EditorSettings.self, from: Data(json.utf8)) {
            editor = s
            return
        }
        #endif
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let s = try? JSONDecoder().decode(EditorSettings.self, from: data) {
            editor = s
        } else {
            editor = EditorSettings()
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(editor) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    var colorScheme: ColorScheme? {
        switch editor.appearance {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    func zoomIn() { editor.zoom = min(editor.zoom + 0.1, EditorSettings.zoomRange.upperBound) }
    func zoomOut() { editor.zoom = max(editor.zoom - 0.1, EditorSettings.zoomRange.lowerBound) }
    func resetZoom() { editor.zoom = 1 }
}
