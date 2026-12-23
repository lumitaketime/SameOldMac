import SwiftUI
import ReaderKit

/// 「翻頁手感」：貼上翻頁手感試作「複製參數」產生的 JSON
struct TurnSettingsSheet: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("翻頁手感").font(.title2.weight(.semibold))
            Text("把「翻頁手感試作」按「複製參數」得到的文字貼在這裡，閱讀器就會用同樣的手感。")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text)
                .font(.system(size: 12, design: .monospaced))
                .frame(minHeight: 260)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.15)))
            if let error {
                Text(error).foregroundStyle(.red).font(.system(size: 12))
            }
            HStack {
                Button("恢復預設值") { text = PageTurnSettings().json(); error = nil }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("套用") { apply() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear { text = library.turnSettings.json() }
    }

    private func apply() {
        do {
            let s = try PageTurnSettings.parse(text)
            library.setTurnSettings(s)
            dismiss()
        } catch {
            self.error = "看不懂這段參數：\(error.localizedDescription)"
        }
    }
}
