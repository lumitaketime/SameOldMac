import SwiftUI
import InkbackCore

/// 拖入 PDF 後的確認視窗：書名、作者、文字方向、頁碼範圍
struct MakeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: MakeDraft
    @State private var first: Int
    @State private var last: Int

    init(draft: MakeDraft) {
        _draft = State(initialValue: draft)
        _first = State(initialValue: 1)
        _last = State(initialValue: draft.pageCount)
    }

    private var rangeIsValid: Bool { first >= 1 && last <= draft.pageCount && first <= last }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("把掃描 PDF 轉成書").font(.title2.weight(.semibold))
            HStack(alignment: .top, spacing: 24) {
                preview
                Form {
                    TextField("書名", text: $draft.options.title)
                    TextField("作者", text: $draft.options.author, prompt: Text("可以留空"))
                    Picker("原書的文字", selection: $draft.options.direction) {
                        Text("自動判斷").tag(MakeOptions.Direction.auto)
                        Text("橫排").tag(MakeOptions.Direction.horizontal)
                        Text("直排").tag(MakeOptions.Direction.vertical)
                    }
                    Picker("做好的書", selection: $draft.options.layout) {
                        Text("照原書").tag(MakeOptions.Direction.auto)
                        Text("橫排").tag(MakeOptions.Direction.horizontal)
                        Text("直排").tag(MakeOptions.Direction.vertical)
                    }
                    HStack {
                        TextField("頁數", value: $first, format: .number).frame(width: 110)
                        Text("到")
                        TextField("最後一頁", value: $last, format: .number).labelsHidden().frame(width: 60)
                        Text("（共 \(draft.pageCount) 頁）").foregroundStyle(.secondary)
                    }
                    if !rangeIsValid {
                        Text("頁數要在 1 到 \(draft.pageCount) 之間").font(.callout).foregroundStyle(.red)
                    }
                }
            }
            Text("文字辨識全部在這台 Mac 上進行，不會上傳。第一次可以先做十幾頁看看效果。完成後會自動放上書架，也能另存成 TXT 或 EPUB。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("取消", role: .cancel) {
                    MakingStore.shared.drafts.removeAll { $0.id == draft.id }
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("開始轉換") { begin() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!rangeIsValid || draft.options.title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 620)
    }

    @ViewBuilder
    private var preview: some View {
        if let image = draft.preview {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: 150, height: 215)
                .background(Color.white)
                .overlay(Rectangle().strokeBorder(Color.primary.opacity(0.15)))
        } else {
            Image(systemName: "doc.text.image")
                .font(.system(size: 60, weight: .light))
                .foregroundStyle(.tertiary)
                .frame(width: 150, height: 215)
        }
    }

    private func begin() {
        var d = draft
        d.options.title = d.options.title.trimmingCharacters(in: .whitespacesAndNewlines)
        d.options.author = d.options.author.trimmingCharacters(in: .whitespacesAndNewlines)
        d.options.firstPage = first == 1 ? nil : first
        d.options.lastPage = last == draft.pageCount ? nil : last
        dismiss()
        Task { await MakingStore.shared.start(d) }
    }
}
