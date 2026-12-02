import SwiftUI

struct DictationVocabularySettings: View {
    @AppStorage(DictationVocabulary.key) private var vocabulary = DictationVocabulary.initial
    @AppStorage(DictationVocabulary.firstPassKey) private var useOnFirstPass = false
    @State private var editing = false

    var body: some View {
        let words = DictationVocabulary(vocabulary)
        HStack(spacing: 8) {
            Button("听写常用词…") { editing = true }
            Group {
                if let error = words.validationError { Text(error) }
                else if words.terms.isEmpty { Text("尚未设置常用词") }
                else { Text(words.firstPassTerms(enabled: useOnFirstPass).isEmpty ? "首遍优先识别已关闭" : "首遍优先识别已开启") }
            }.font(.caption).foregroundStyle(.secondary)
        }
        .controlSize(.small)
        .sheet(isPresented: $editing) {
            DictationVocabularyEditor(draft: vocabulary, useOnFirstPass: useOnFirstPass) { list, enabled in
                vocabulary = list
                useOnFirstPass = enabled
            }
        }
    }
}

struct DictationVocabularyEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: String
    @State var useOnFirstPass: Bool
    let save: (String, Bool) -> Void

    var body: some View {
        let words = DictationVocabulary(draft)
        let hasWords = !words.firstPassTerms(enabled: true).isEmpty
        VStack(alignment: .leading, spacing: 12) {
            Text("听写常用词").font(.headline)
            Text("填入常说的软件名、人名或术语，用换行、逗号或顿号分隔。")
                .font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $draft)
                .font(.body).padding(5)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color(nsColor: .separatorColor)))
                .accessibilityLabel("听写常用词")
            Toggle("首遍听写优先识别这些词", isOn: Binding(get: { hasWords && useOnFirstPass }, set: { useOnFirstPass = $0 }))
                .disabled(!hasWords)
            HStack {
                Text(words.validationError ?? "已设置 \(words.terms.count) 个词")
                    .font(.caption).foregroundStyle(words.validationError == nil ? Color.secondary : .red)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    save(words.terms.joined(separator: "，"), hasWords && useOnFirstPass)
                    dismiss()
                }
                    .keyboardShortcut(.defaultAction).disabled(words.validationError != nil)
            }
        }
        .padding(20).frame(width: 400, height: 270)
    }
}

struct DictationReviewView: View {
    let original: String
    let candidate: String
    let canReplace: Bool
    let note: String?
    let keep: () -> Void
    let copy: () -> Void
    let replace: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("常用词重识别").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    Text("原句").font(.caption).foregroundStyle(.secondary)
                    Text(original).foregroundStyle(.secondary)
                    Text("新结果").font(.caption).foregroundStyle(.secondary).padding(.top, 4)
                    Text(candidate)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            HStack {
                Button("保留原句", action: keep)
                Spacer()
                if canReplace {
                    Button("复制新结果", action: copy)
                    Button("替换原句", action: replace).buttonStyle(.borderedProminent)
                } else {
                    Button("复制新结果", action: copy).buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(nsColor: .separatorColor)))
    }
}
