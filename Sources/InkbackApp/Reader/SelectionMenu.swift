import SwiftUI
import InkbackCore
import ReaderKit

/// 選取文字（或點了螢光筆）跳出的選單：顏色、筆記、拷貝、查字典、搜尋、對照原書
struct SelectionMenu: View {
    let session: ReaderSession
    let selection: ReaderSelection
    /// Inkback 做的書才有；nil 就不顯示
    let compare: (() -> Void)?
    /// 這段文字的螢光筆：點到現有的，或剛剛畫上的
    @State private var markID: String?
    @State private var note = ""
    @State private var editing: Bool
    @FocusState private var focused: Bool
    @AppStorage("lastMarkColor") private var lastColor = MarkColor.yellow.rawValue

    init(session: ReaderSession, selection: ReaderSelection, editing: Bool = false, compare: (() -> Void)?) {
        self.session = session
        self.selection = selection
        self.compare = compare
        _markID = State(initialValue: selection.markID)
        _editing = State(initialValue: editing)
    }

    private var mark: ReadingHighlight? { markID.flatMap { session.notes.highlight($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            colors
            Divider()
            if editing { editor } else { actions }
        }
        .frame(width: editing ? 300 : 236)
        .onDisappear { saveNote() }
    }

    private var colors: some View {
        HStack(spacing: 9) {
            ForEach(MarkColor.allCases) { c in
                Button { paint(c) } label: { swatch(c) }
                    .buttonStyle(.plain)
                    .help(c.displayName)
            }
            Spacer(minLength: 0)
            if let mark {
                Button {
                    note = ""
                    markID = nil
                    session.removeHighlight(mark.id)
                    session.endSelection()
                } label: { Image(systemName: "trash") }
                    .buttonStyle(.plain)
                    .help("刪除螢光筆")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func swatch(_ c: MarkColor) -> some View {
        ZStack {
            if c == .underline {
                Text("字").font(.system(size: 13, weight: .medium)).underline(true, color: c.swiftUIColor)
            } else {
                Circle().fill(c.swiftUIColor)
            }
            if mark?.color == c { Circle().strokeBorder(Color.primary.opacity(0.75), lineWidth: 2).padding(-3) }
        }
        .frame(width: 20, height: 20)
        .contentShape(Rectangle())
    }

    private var actions: some View {
        VStack(spacing: 0) {
            if let mark, !mark.note.isEmpty {
                Text(mark.note)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                Divider()
            }
            MenuRow(symbol: "square.and.pencil", title: mark?.note.isEmpty == false ? "修改筆記" : "加上筆記") {
                if markID == nil { markID = session.highlight(selection, MarkColor(rawValue: lastColor) ?? .yellow) }
                note = mark?.note ?? ""
                editing = true
            }
            MenuRow(symbol: "doc.on.doc", title: "拷貝") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(session.copyText(of: selection), forType: .string)
                session.endSelection()
            }
            MenuRow(symbol: "character.book.closed", title: "查字典") {
                let s = selection
                session.endSelection()
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 250_000_000)      // 等這個選單先收起來
                    session.lookUp(s)
                }
            }
            MenuRow(symbol: "magnifyingglass", title: "在書裡搜尋") {
                session.searchQuery = String(session.text(of: selection).prefix(60))
                session.endSelection()
                session.setPanel(.search)
            }
            if let compare {
                MenuRow(symbol: "text.viewfinder", title: "對照原書、改錯字…") {
                    session.endSelection()
                    compare()
                }
            }
        }
        .padding(.vertical, 5)
    }

    private var editor: some View {
        VStack(alignment: .trailing, spacing: 10) {
            TextEditor(text: $note)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .focused($focused)
                .frame(height: 110)
                .padding(6)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            Button("完成") { session.endSelection() }
                .keyboardShortcut(.return, modifiers: .command)
                .help("存起來（⌘Return）；點旁邊也會存")
        }
        .padding(12)
        .onAppear {
            note = mark?.note ?? note
            focused = true
        }
    }

    private func paint(_ c: MarkColor) {
        lastColor = c.rawValue
        var s = selection
        s.markID = markID
        markID = session.highlight(s, c)
        // 正在寫筆記時只換顏色，不收起選單
        if !editing { session.endSelection() }
    }

    private func saveNote() {
        guard editing, let markID, session.notes.highlight(markID) != nil else { return }
        session.setNote(note, markID)
    }
}

private struct MenuRow: View {
    let symbol: String
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).frame(width: 18)
                Text(title)
                Spacer(minLength: 0)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(hovering ? 0.18 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 5)
        .onHover { hovering = $0 }
    }
}
