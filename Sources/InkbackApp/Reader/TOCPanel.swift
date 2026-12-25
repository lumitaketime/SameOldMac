import SwiftUI
import InkbackCore
import ReaderKit

/// 目錄側邊面板：點章名跳轉，標示目前所在章節
struct TOCPanel: View {
    @Bindable var session: ReaderSession

    var body: some View {
        let current = session.currentTOCEntry?.id
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(session.title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(2)
                if !session.author.isEmpty {
                    Text(session.author).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 44)
            .padding(.bottom, 12)
            Divider()
            if session.toc.isEmpty {
                Text(session.isPDF ? "這份 PDF 沒有目錄。可以用下面的進度條跳頁。" : "這本書沒有目錄。")
                    .foregroundStyle(.secondary)
                    .padding(20)
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(session.toc) { entry in
                                row(entry, isCurrent: entry.id == current)
                                    .id(entry.id)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .onAppear {
                        if let current { proxy.scrollTo(current, anchor: .center) }
                    }
                }
            }
        }
        .background {
            // Esc 關閉目錄
            Button("") { session.setPanel(nil) }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
        }
    }

    private func row(_ entry: TOCEntry, isCurrent: Bool) -> some View {
        Button {
            session.go(to: entry)
            session.setPanel(nil)
        } label: {
            HStack(spacing: 8) {
                Text(entry.title)
                    .font(.system(size: 13, weight: isCurrent ? .semibold : .regular))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if isCurrent {
                    Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                }
            }
            .padding(.leading, 20 + CGFloat(max(0, entry.level)) * 16)
            .padding(.trailing, 16)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isCurrent ? Color.accentColor.opacity(0.12) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(entry.spineIndex == nil)
    }
}
