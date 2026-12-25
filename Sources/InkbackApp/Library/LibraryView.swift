import SwiftUI
import UniformTypeIdentifiers
import InkbackCore
import ReaderKit

/// 書架（主視窗）
struct LibraryView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(MakingStore.self) private var making
    @Environment(TranslateStore.self) private var translate
    @State private var filter: ShelfFilter = .all
    @State private var query = ""
    @State private var selection: String?
    @State private var importerShown = false
    @State private var dropTargeted = false
    @State private var removing: BookRecord?

    // 一長串修飾詞編譯器推不出來，分成三段
    var body: some View {
        sheets
            .onChange(of: making.jobs.count + translate.jobs.count) { old, new in
                if new > old { filter = .making }
            }
            .focusedSceneValue(\.focusedBookID, focusedBook)
            .onReceive(NotificationCenter.default.publisher(for: .inkbackImport)) { _ in importerShown = true }
            .frame(minWidth: 720, minHeight: 460)
    }

    private var focusedBook: String? { filter == .making ? nil : selection }

    private var sheets: some View {
        let draft = Binding<MakeDraft?>(get: { making.drafts.first }, set: { _ in })
        let batch = Binding<MakeBatch?>(get: { making.batch }, set: { if $0 == nil { making.batch = nil } })
        let asking = Binding<BookRecord?>(get: { translate.asking }, set: { translate.asking = $0 })
        return dialogs
            .sheet(item: draft) { draft in
                MakeSheet(draft: draft).environment(AIStore.shared)
            }
            .sheet(item: batch) { batch in
                BatchSheet(batch: batch).environment(AIStore.shared)
            }
            .sheet(item: asking) { book in
                TranslateSheet(book: book).environment(AIStore.shared).environment(library)
            }
    }

    private var dialogs: some View {
        let alertShown = Binding<Bool>(get: { library.alertMessage != nil }, set: { if !$0 { library.alertMessage = nil } })
        let removeShown = Binding<Bool>(get: { removing != nil }, set: { if !$0 { removing = nil } })
        let removeTitle: String = removing.map { "從書庫移除《\($0.title)》？" } ?? ""
        return split
            .fileImporter(isPresented: $importerShown, allowedContentTypes: Self.epubTypes + [.pdf, .folder], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result {
                    Task { await add(urls) }
                }
            }
            .alert("沒有完成", isPresented: alertShown) {
                Button("好") { library.alertMessage = nil }
            } message: {
                Text(library.alertMessage ?? "")
            }
            .confirmationDialog(removeTitle, isPresented: removeShown, titleVisibility: .visible) {
                Button("移除", role: .destructive) {
                    if let b = removing { library.remove(b.id) }
                    removing = nil
                }
                Button("取消", role: .cancel) { removing = nil }
            } message: {
                Text("書檔與閱讀進度會一起刪除。書籤、螢光筆和筆記會留著，再加入同一本書就會回來。")
            }
    }

    private var split: some View {
        NavigationSplitView {
            List(selection: Binding<ShelfFilter?>(get: { filter }, set: { if let v = $0 { filter = v } })) {
                Section("書庫") {
                    ForEach(ShelfFilter.allCases) { f in
                        Label(f.title, systemImage: f.symbol)
                            .badge(library.count(f))
                            .tag(f)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
        } detail: {
            shelf
                .navigationTitle(filter.title)
                .toolbar { toolbar }
                .searchable(text: $query, placement: .toolbar, prompt: "搜尋書名或作者")
        }
    }

    static let epubTypes: [UTType] = {
        var types: [UTType] = []
        if let t = UTType("org.idpf.epub-container") { types.append(t) }
        if let t = UTType("org.idpf.epub-folder") { types.append(t) }
        if let t = UTType(filenameExtension: "epub"), !types.contains(t) { types.append(t) }
        return types.isEmpty ? [.data] : types
    }()

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .automatic) {
            Picker("排序", selection: Binding(get: { library.sort }, set: { library.setSort($0) })) {
                ForEach(ShelfSort.allCases) { s in Text("依\(s.title)").tag(s) }
            }
            .pickerStyle(.menu)
            .disabled(filter == .recent)
            .help("排序方式")
        }
        ToolbarItem(placement: .primaryAction) {
            Button { importerShown = true } label: {
                Label(filter == .making ? "選擇 PDF" : "加入書", systemImage: "plus")
            }
            .help(filter == .making ? "選擇掃描的 PDF，轉成文字書（也可以直接拖進來）" : "加入 EPUB、PDF 或整個資料夾（也可以直接拖進視窗）")
        }
    }

    @ViewBuilder
    private var shelf: some View {
        let books = library.sortedBooks(filter: filter, query: query)
        ZStack {
            ScrollView {
                if filter == .making {
                    if making.jobs.isEmpty, translate.jobs.isEmpty {
                        emptyState(symbol: "doc.viewfinder", title: "把掃描的 PDF 拖到這一頁",
                                   detail: "Inkback 會辨識書頁上的文字，做成 EPUB 和 TXT，完成後自動放上書架。一次拖好幾份或整個資料夾也可以。\n只想直接讀 PDF 的話，拖到「全部書籍」就好。")
                    } else {
                        MakingView()
                    }
                } else if books.isEmpty {
                    if query.isEmpty {
                        emptyState(symbol: filter == .recent ? "clock" : "books.vertical",
                                   title: filter == .recent ? "還沒有讀過的書" : "書庫是空的",
                                   detail: "把 EPUB 或 PDF 拖進這個視窗，或按右上角的「＋」加入，馬上就能讀。")
                    } else {
                        emptyState(symbol: "magnifyingglass", title: "找不到「\(query)」", detail: "換個書名或作者試試看。")
                    }
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 180), spacing: 30, alignment: .top)],
                              alignment: .leading, spacing: 34) {
                        ForEach(books) { book in
                            BookCard(book: book, selected: selection == book.id)
                                .onTapGesture(count: 2) { open(book) }
                                .onTapGesture { selection = book.id }
                                .contextMenu { menu(book) }
                        }
                    }
                    .padding(.horizontal, 32)
                    .padding(.vertical, 28)
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
            .onTapGesture { selection = nil }

            if dropTargeted { dropHint }
            if let n = library.notice {
                NoticeBar(notice: n)
                    .padding(.bottom, 22)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if library.isImporting || making.reading != nil || translate.converting != nil {
                ProgressView(busyText)
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .animation(.easeOut(duration: 0.2), value: library.notice)
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter { $0.isFileURL }
            guard !files.isEmpty else { return false }
            Task { await add(files) }
            return true
        } isTargeted: { dropTargeted = $0 }
    }

    private var dropHint: some View {
        RoundedRectangle(cornerRadius: 14)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.accentColor.opacity(0.08)))
            .overlay(Text(filter == .making ? "放開來轉成文字書" : "放開來加入書庫（EPUB、PDF 或整個資料夾）")
                .font(.title2.weight(.semibold)).foregroundStyle(Color.accentColor))
            .padding(16)
            .allowsHitTesting(false)
    }

    private var busyText: String {
        if let r = making.reading { return "正在讀取 PDF…（\(r.done + 1)／\(r.total)）" }
        if let t = translate.converting { return "正在轉換《\(t)》…" }
        return "正在加入…"
    }

    @ViewBuilder
    private func menu(_ book: BookRecord) -> some View {
        Button("打開") { open(book) }
        Divider()
        Button(book.isPDF ? "匯出 PDF…" : "匯出 EPUB…") { library.export(book.id) }
        if book.isPDF {
            Button("轉成文字書…") { Task { await making.propose(shelf: book) } }
        } else {
            Button("翻譯…") { translate.ask(book.id) }
        }
        Button("在 Finder 中顯示") { NSWorkspace.shared.activateFileViewerSelecting([library.paths.file(book)]) }
        Divider()
        Button("從書庫移除…", role: .destructive) { removing = book }
    }

    private func emptyState(symbol: String, title: String, detail: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title).font(.title3.weight(.semibold))
            Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 120)
        .padding(.horizontal, 40)
    }

    /// 拖到「製書與翻譯」頁的 PDF 才轉成文字書；其他頁直接放上書架
    private func add(_ urls: [URL]) async {
        let convert = filter == .making
        let ids = await library.addFiles(urls, convert: convert)
        if convert, let id = ids.last, let b = library.book(id) { library.notice = ShelfNotice(text: "《\(b.title)》已放上書架", bookID: id) }
    }

    private func open(_ book: BookRecord) {
        selection = book.id
        WindowOpener.openBook(book.id)
    }
}

/// 書架下緣的一句話：剛加入、轉換好或匯出了什麼，幾秒後自己消失
struct NoticeBar: View {
    let notice: ShelfNotice
    @Environment(LibraryStore.self) private var library
    @Environment(MakingStore.self) private var making

    var body: some View {
        HStack(spacing: 14) {
            Text(notice.text).lineLimit(1).truncationMode(.middle)
            if let id = notice.bookID {
                Button("打開") { library.notice = nil; WindowOpener.openBook(id) }
                if notice.canConvert, let book = library.book(id) {
                    Button("轉成文字書…") { library.notice = nil; Task { await making.propose(shelf: book) } }
                }
            }
            Button { library.notice = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .help("關閉")
        }
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
        .padding(.horizontal, 24)
        .task(id: notice.id) {
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            if !Task.isCancelled, library.notice?.id == notice.id { library.notice = nil }
        }
    }
}

/// 書架上的一本書：封面、書名、作者、讀到幾 %
struct BookCard: View {
    @Environment(LibraryStore.self) private var library
    let book: BookRecord
    let selected: Bool
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            cover
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 2, bottomLeadingRadius: 2,
                                                  bottomTrailingRadius: 6, topTrailingRadius: 6))
                .overlay(alignment: .bottomTrailing) {
                    if book.isPDF {
                        Text("PDF")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
                            .padding(7)
                    }
                }
                .shadow(color: .black.opacity(0.22), radius: 1, y: 1)
                .shadow(color: .black.opacity(0.16), radius: 10, y: 8)
                .overlay {
                    if selected {
                        UnevenRoundedRectangle(topLeadingRadius: 2, bottomLeadingRadius: 2,
                                               bottomTrailingRadius: 6, topTrailingRadius: 6)
                            .strokeBorder(Color.accentColor, lineWidth: 3)
                            .padding(-4)
                    }
                }
                .offset(y: hovering ? -3 : 0)
                .animation(.easeOut(duration: 0.15), value: hovering)
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(book.author.isEmpty ? (book.isPDF ? "PDF" : "作者不詳") : book.author)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                status
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help([book.title, book.note].compactMap { $0 }.joined(separator: "\n"))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var cover: some View {
        if book.hasCover, let img = library.cover(for: book.id) {
            Image(nsImage: img)
                .resizable()
                .scaledToFill()
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                .clipped()
        } else {
            GeneratedCover(title: book.title, author: book.author)
        }
    }

    @ViewBuilder
    private var status: some View {
        if book.isNew {
            Text("新")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 4))
        } else if book.isFinished {
            Text("讀完").font(.system(size: 12)).foregroundStyle(.secondary)
        } else {
            Text("\(book.percent)%")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

/// 沒有封面的書：用書名產生封面。短的中文書名直排。
struct GeneratedCover: View {
    let title: String
    let author: String

    static let palette: [(UInt32, UInt32)] = [
        (0x2F4858, 0xF2EFE6), (0x7A3B2E, 0xF5EADF), (0x3D5A45, 0xEEF0E6),
        (0x4B3F6B, 0xEFEAF7), (0x6B5B2E, 0xF6F0DD), (0x264653, 0xE9F1F0),
    ]

    var colors: (Color, Color) {
        var h: UInt32 = 0
        for scalar in title.unicodeScalars { h = h &* 31 &+ scalar.value }
        let c = Self.palette[Int(h % UInt32(Self.palette.count))]
        return (Color(hex: c.0), Color(hex: c.1))
    }

    var vertical: Bool {
        guard let first = title.unicodeScalars.first else { return false }
        let cjk = (0x2E80 ... 0x9FFF).contains(first.value) || (0xF900 ... 0xFAFF).contains(first.value)
        return cjk && title.count <= 10
    }

    /// 直排封面不放括號裡的附註：《論語選讀（直排）》→「論語選讀」
    private var shortTitle: String {
        let main = title.prefix { $0 != "（" && $0 != "(" }
        return main.isEmpty ? title : String(main)
    }

    var body: some View {
        let (bg, fg) = colors
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .topLeading) {
                bg
                Rectangle().fill(.black.opacity(0.18)).frame(width: 2).padding(.leading, 5)
                VStack(alignment: vertical ? .trailing : .leading) {
                    if vertical {
                        VerticalText(text: shortTitle, size: w * 0.17)
                            .frame(maxHeight: geo.size.height * 0.74, alignment: .top)
                    } else {
                        Text(title)
                            .font(.custom("Songti TC", size: w * 0.16).weight(.bold))
                            .lineSpacing(0)
                            .minimumScaleFactor(0.5)
                    }
                    Spacer(minLength: 4)
                    Text(author)
                        .font(.custom("Songti TC", size: max(9, w * 0.075)))
                        .opacity(0.85)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .foregroundStyle(fg)
                .padding(.top, geo.size.height * 0.12)
                .padding(.horizontal, w * 0.13)
                .padding(.bottom, w * 0.13)
                .frame(width: geo.size.width, height: geo.size.height, alignment: vertical ? .topTrailing : .topLeading)
            }
        }
    }
}

/// 直排的書名：一字一行，太長就換到左邊下一行
struct VerticalText: View {
    let text: String
    let size: CGFloat

    var body: some View {
        let chars = text.map(String.init)
        let perColumn = 6
        let columns = stride(from: 0, to: chars.count, by: perColumn).map { Array(chars[$0 ..< min($0 + perColumn, chars.count)]) }
        HStack(alignment: .top, spacing: size * 0.25) {
            ForEach(Array(columns.enumerated().reversed()), id: \.offset) { _, column in
                VStack(spacing: size * 0.1) {
                    ForEach(Array(column.enumerated()), id: \.offset) { _, ch in
                        Text(ch)
                            .font(.custom("Songti TC", size: size).weight(.bold))
                            .minimumScaleFactor(0.5)
                    }
                }
            }
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: 1)
    }

    init(rgb c: ReaderRGB) {
        self.init(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: 1)
    }
}
