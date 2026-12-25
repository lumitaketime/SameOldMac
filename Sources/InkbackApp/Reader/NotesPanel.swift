import SwiftUI
import InkbackCore
import ReaderKit

/// 筆記面板：這本書全部的書籤、螢光筆與筆記，點一下跳回原處
struct NotesPanel: View {
    let session: ReaderSession
    @State private var showBookmarks = false

    private var notes: ReadingNotes { session.notes }

    var body: some View {
        SidePanel(session: session, title: session.isPDF ? "書籤" : "筆記") {
            // PDF 的書頁是圖片，選不到字，只有書籤
            if !session.isPDF {
                Picker("", selection: $showBookmarks) {
                    Text("螢光筆與筆記（\(notes.highlights.count)）").tag(false)
                    Text("書籤（\(notes.bookmarks.count)）").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if showBookmarks { bookmarkRows } else { highlightRows }
                }
            }
        }
        .onAppear { showBookmarks = session.isPDF || notes.highlights.isEmpty && !notes.bookmarks.isEmpty }
    }

    @ViewBuilder
    private var bookmarkRows: some View {
        if notes.bookmarks.isEmpty {
            PanelMessage(symbol: "bookmark", title: "還沒有書籤", detail: "在想記住的那一頁按右上角的書籤按鈕，或按 ⌘D。")
        }
        ForEach(notes.bookmarks) { b in
            NoteRow(chapter: b.chapter, date: b.created) {
                session.go(spine: b.spine, offset: b.offset)
                session.setPanel(nil)
            } remove: {
                session.removeBookmark(b.id)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "bookmark.fill").font(.system(size: 11)).foregroundStyle(.red)
                    Text(b.excerpt.isEmpty ? (session.isPDF ? "第 \(b.offset + 1) 頁" : "（圖片頁）") : b.excerpt).lineLimit(2)
                }
            }
        }
    }

    @ViewBuilder
    private var highlightRows: some View {
        if notes.highlights.isEmpty {
            PanelMessage(symbol: "highlighter", title: "還沒有螢光筆", detail: "用滑鼠在書頁的文字上拖曳選取，再從跳出的選單選一個顏色。")
        }
        ForEach(notes.highlights) { h in
            NoteRow(chapter: h.chapter, date: h.modified) {
                session.go(spine: h.spine, offset: h.start)
                session.setPanel(nil)
            } remove: {
                session.removeHighlight(h.id)
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 2).fill(h.color.swiftUIColor).frame(width: 4)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(h.text).lineLimit(4)
                        if !h.note.isEmpty {
                            Text(h.note).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(8)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// 筆記面板的一列；滑鼠移上去才出現刪除按鈕
private struct NoteRow<Label: View>: View {
    let chapter: String
    let date: Date
    let open: () -> Void
    let remove: () -> Void
    @ViewBuilder let label: Label
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(chapter).lineLimit(1)
                Spacer(minLength: 8)
                if hovering {
                    Button(action: remove) { Image(systemName: "trash") }
                        .buttonStyle(.plain)
                        .help("刪除")
                } else {
                    Text(date, format: .dateTime.month().day())
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .frame(height: 14)
            label
                .font(.system(size: 13))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 11)
        .background(Color.primary.opacity(hovering ? 0.06 : 0))
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("跳到這裡", action: open)
            Button("刪除", role: .destructive, action: remove)
        }
        .overlay(alignment: .bottom) { Divider().padding(.leading, 20) }
    }
}
