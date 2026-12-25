import SwiftUI
import InkbackCore
import ReaderKit

/// 全書搜尋：輸入就開始找，結果照書的順序列出前後文
struct SearchPanel: View {
    @Bindable var session: ReaderSession
    /// 沒有文字的 PDF：轉成文字書
    var convert: () -> Void = {}
    @FocusState private var focused: Bool

    private var hits: [SearchHit] { session.searchResult?.hits ?? [] }

    var body: some View {
        SidePanel(session: session, title: "搜尋") {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜尋整本書", text: $session.searchQuery)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit { open(session.findIndex ?? 0) }
                if !session.searchQuery.isEmpty {
                    Button { session.searchQuery = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                        .buttonStyle(.plain)
                        .help("清除")
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 20)
            Text(status)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
            Divider()
            results
        }
        .onChange(of: session.searchQuery, initial: true) { _, q in session.search(q) }
        .onAppear { focused = true }
    }

    private var status: String {
        if session.isSearching { return "搜尋中…" }
        guard let r = session.searchResult, !noText else { return " " }
        return r.truncated ? "只列出前 \(r.hits.count) 筆" : "找到 \(r.hits.count) 筆"
    }

    /// 掃描的 PDF 只有圖片，沒有文字可以找
    private var noText: Bool { session.isPDF && session.hasNoText }

    private var results: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if session.searchResult != nil, noText {
                    PanelMessage(symbol: "doc.viewfinder", title: "這份 PDF 只有圖片，沒有文字", detail: "轉成文字書之後，就能搜尋、畫螢光筆和換字型。")
                    Button("轉成文字書…", action: convert).padding(.top, 10)
                } else if session.searchResult != nil, hits.isEmpty, !session.isSearching {
                    PanelMessage(symbol: "magnifyingglass", title: "找不到「\(session.searchResult?.query ?? "")」", detail: "換短一點的詞試試看。")
                }
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(hits) { h in
                        row(h).id(h.id)
                    }
                }
            }
            .onAppear {
                if let i = session.findIndex { proxy.scrollTo(i, anchor: .center) }
            }
        }
    }

    private func row(_ h: SearchHit) -> some View {
        Button { open(h.id) } label: {
            VStack(alignment: .leading, spacing: 4) {
                if h.id == 0 || hits[h.id - 1].spine != h.spine {
                    Text(session.chapterTitle(spine: h.spine)).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
                (Text(h.before) + Text(h.match).bold().foregroundColor(.orange) + Text(h.after))
                    .font(.system(size: 13))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .background(h.id == session.findIndex ? Color.accentColor.opacity(0.12) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func open(_ i: Int) {
        guard hits.indices.contains(i) else { return }
        session.setPanel(nil)
        session.showHit(i)
    }
}

/// 逐筆看搜尋結果時，畫面下緣的小列：第幾筆、上一筆、下一筆
struct FindBar: View {
    let session: ReaderSession

    private var short: String {
        let q = session.searchResult?.query ?? ""
        return q.count > 14 ? q.prefix(13) + "…" : q
    }

    var body: some View {
        HStack(spacing: 10) {
            Button { session.setPanel(.search) } label: {
                Text("「\(short)」")
            }
            .help("回到搜尋結果")
            Text("第 \((session.findIndex ?? 0) + 1) 筆／共 \(session.searchResult?.hits.count ?? 0) 筆").monospacedDigit().foregroundStyle(.secondary)
            Button { session.previousHit() } label: { Image(systemName: "chevron.up") }.help("上一筆（⇧⌘G）")
            Button { session.nextHit() } label: { Image(systemName: "chevron.down") }.help("下一筆（⌘G）")
            Button { session.closeFind() } label: { Image(systemName: "xmark") }
                .keyboardShortcut(.cancelAction)
                .help("結束搜尋（Esc）")
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 16)
        .frame(height: 32)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12)))
    }
}
