import FolioKit
import SwiftUI

/// 脚注的弹框（Ulysses 的脚注是点开在弹框里写）：改内容、删掉；新加的写好按完成才放进正文。
/// 正文里只多一个 [^1]，内容写在这一篇末尾的 [^1]: 那一行。
struct FootnoteEditor: View {
    let draft: FootnoteDraft
    /// 现在的全文（按完成时再取，算位置用最新的）。
    let currentText: () -> String
    let onEdit: (TextEdit) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var note: String
    @FocusState private var focused: Bool

    init(draft: FootnoteDraft, currentText: @escaping () -> String, onEdit: @escaping (TextEdit) -> Void) {
        self.draft = draft
        self.currentText = currentText
        self.onEdit = onEdit
        _note = State(initialValue: draft.note)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    // 不要左边的标签：Mac 的表单会把标签放左边、字挤到右边
                    TextField("", text: $note, prompt: Text("写点什么"), axis: .vertical)
                        .labelsHidden()
                        .lineLimit(3...12)
                        .focused($focused)
                } footer: {
                    Text("导出时按出现的先后自动编号，放在文末。")
                }
                if draft.reference != nil {
                    Section {
                        Button("删除这条脚注", role: .destructive) { remove() }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(draft.reference == nil ? "加脚注" : "脚注 \(draft.label)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { done() }.keyboardShortcut(.defaultAction) }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 260)
        #else
        .presentationDetents([.medium, .large])
        #endif
        .onAppear { focused = true }
    }

    private func done() {
        let text = currentText()
        let segment = CompositeText.segmentRange(at: draft.location, in: text)
        if draft.reference == nil {
            // 新加的什么都没写：不加
            if !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                onEdit(Footnotes.insert(label: draft.label, note: note, text: text, at: draft.location, segment: segment))
            }
        } else if note != draft.note {
            onEdit(Footnotes.setNote(label: draft.label, note: note, text: text, segment: segment, caret: draft.location))
        }
        dismiss()
    }

    private func remove() {
        guard let reference = draft.reference else { return }
        let text = currentText()
        onEdit(Footnotes.remove(label: draft.label, reference: reference, text: text,
                                segment: CompositeText.segmentRange(at: reference.location, in: text)))
        dismiss()
    }
}
