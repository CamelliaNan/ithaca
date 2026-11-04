import FolioKit
import Foundation
import Observation

/// 导出样式：内置几套 + 用户自己存的（这台设备上）；上次用的样式、格式、作者名。
@MainActor
@Observable
final class ExportStyles {
    private(set) var custom: [ExportStyle] = []
    var selectedID: String {
        didSet { UserDefaults.standard.set(selectedID, forKey: Keys.selected) }
    }
    /// 电子书 / Word 里写的作者
    var author: String {
        didSet { UserDefaults.standard.set(author, forKey: Keys.author) }
    }
    /// 上次导出的格式（快速导出 ⌘6 照它来）
    var lastFormat: ExportFormat {
        didSet { UserDefaults.standard.set(lastFormat.rawValue, forKey: Keys.format) }
    }

    private enum Keys {
        static let custom = "exportStylesCustom"
        static let selected = "exportStyleID"
        static let author = "exportAuthor"
        static let format = "exportLastFormat"
    }

    init() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: Keys.custom), let list = try? JSONDecoder().decode([ExportStyle].self, from: data) { custom = list }
        selectedID = d.string(forKey: Keys.selected) ?? ExportStyle.standard.id
        author = d.string(forKey: Keys.author) ?? ""
        lastFormat = d.string(forKey: Keys.format).flatMap(ExportFormat.init(rawValue:)) ?? .pdf
    }

    var all: [ExportStyle] { ExportStyle.builtIn + custom }
    var selected: ExportStyle { all.first { $0.id == selectedID } ?? .standard }

    func style(id: String) -> ExportStyle? { all.first { $0.id == id } }

    /// 存成一套新的（从内置的改出来的、或另存一份）。
    @discardableResult
    func saveAsNew(_ style: ExportStyle, name: String) -> ExportStyle {
        var s = style
        s.id = "custom-" + UUID().uuidString
        s.name = name.trimmingCharacters(in: .whitespaces).isEmpty ? "\(style.name)（我的）" : name.trimmingCharacters(in: .whitespaces)
        custom.append(s)
        persist()
        selectedID = s.id
        return s
    }

    /// 改自己存的那套（内置的不改）。
    func update(_ style: ExportStyle) {
        guard let i = custom.firstIndex(where: { $0.id == style.id }) else { return }
        custom[i] = style
        persist()
    }

    func delete(_ id: String) {
        custom.removeAll { $0.id == id }
        persist()
        if selectedID == id { selectedID = ExportStyle.standard.id }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(custom) { UserDefaults.standard.set(data, forKey: Keys.custom) }
    }
}

/// 要导出 / 预览的几篇（Mac 的预览窗口靠它开，所以要能存）。
struct ExportTarget: Codable, Hashable, Identifiable {
    var urls: [URL]
    var title: String
    var id: String { urls.map(\.path).joined(separator: "|") }
}
