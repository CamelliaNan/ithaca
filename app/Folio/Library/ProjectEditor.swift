import FolioKit
import SwiftUI

/// 新建项目 / 项目设置：名字、模板（新建时）、图标、颜色。
struct ProjectEditor: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State var draft: ProjectDraft

    private var isNew: Bool { draft.folder == nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("项目名", text: $draft.name, prompt: Text(isNew ? "项目名（不填就叫「\(template.name)」）" : "项目名"))
                }
                if isNew {
                    Section("模板") {
                        Picker("模板", selection: $draft.templateID) {
                            ForEach(ProjectTemplate.all) { t in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(t.name)
                                    Text(t.summary).font(.caption).foregroundStyle(.secondary)
                                }
                                .tag(t.id)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                }
                Section("图标") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 36)), count: 7), spacing: 8) {
                        ForEach(ProjectInfo.icons, id: \.self) { icon in
                            Button { draft.info.icon = icon } label: {
                                Image(systemName: icon)
                                    .font(.title3)
                                    .foregroundStyle(draft.info.color?.color ?? .accentColor)
                                    .frame(width: 38, height: 38)
                                    .background(draft.info.icon == icon ? Color.secondary.opacity(0.2) : .clear, in: .rect(cornerRadius: 8))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(icon)
                        }
                    }
                }
                Section("颜色") {
                    // 窄屏（手机）放不下一行就折到第二行
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 32, maximum: 40), spacing: 6)], spacing: 8) {
                        swatch(nil)
                        ForEach(KeywordColor.allCases, id: \.self) { swatch($0) }
                    }
                    .padding(.vertical, 2)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isNew ? "新建项目" : "项目设置")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "建好" : "好") {
                        library.saveProject(draft)
                        dismiss()
                    }
                }
            }
            .onChange(of: draft.templateID) { draft.info.icon = template.icon }
        }
        #if os(macOS)
        .frame(minWidth: 440, idealWidth: 480, minHeight: 560, idealHeight: 640)
        #endif
    }

    private var template: ProjectTemplate {
        ProjectTemplate.all.first { $0.id == draft.templateID } ?? .blank
    }

    /// 颜色圆点；nil 是「不设颜色」（跟着系统强调色）。
    private func swatch(_ color: KeywordColor?) -> some View {
        Button { draft.info.color = color } label: {
            Circle()
                .fill(color?.color ?? Color.accentColor)
                .frame(width: 22, height: 22)
                .overlay {
                    if draft.info.color == color {
                        Circle().strokeBorder(.primary, lineWidth: 2).padding(-4)
                    }
                }
                .overlay {
                    if color == nil { Image(systemName: "circle.slash").font(.caption2).foregroundStyle(.white) }
                }
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(color?.name ?? "不设颜色")
    }
}
