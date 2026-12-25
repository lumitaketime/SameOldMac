import SwiftUI
import InkbackCore
import ReaderKit

/// 一個閱讀視窗
struct ReaderWindowView: View {
    /// 改了錯字、書重新產生之後，會換成新的書 ID
    @Binding var bookID: String?
    @Environment(LibraryStore.self) private var library
    @Environment(SystemAppearance.self) private var system
    @State private var session: ReaderSession?
    @State private var missing = false

    var body: some View {
        Group {
            if let session {
                ReaderScreen(session: session)
            } else if missing {
                VStack(spacing: 10) {
                    Image(systemName: "book.closed").font(.system(size: 40, weight: .light)).foregroundStyle(.tertiary)
                    Text("書庫裡找不到這本書").font(.title3.weight(.semibold))
                    Text("可能已經從書庫移除。").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Color(rgb: library.appearance.effectiveTheme(systemIsDark: system.isDark).paper)
                    .ignoresSafeArea()
            }
        }
        .frame(minWidth: 420, minHeight: 360)
        .task(id: bookID) { start() }
        .onReceive(NotificationCenter.default.publisher(for: .inkbackBookReplaced)) { n in
            if let r = n.object as? BookReplacement, r.old == bookID { bookID = r.new }
        }
    }

    private func start() {
        guard session == nil else { return }
        guard let id = bookID, let record = library.book(id) else {
            missing = true
            return
        }
        let s = ReaderSession(bookID: id, epubURL: library.paths.file(record), cacheURL: library.paths.cache(id),
                              content: record.content ?? .epub, title: record.title, author: record.author,
                              pageOptions: record.pageOptions ?? PageBookOptions(), position: record.position, notes: library.notes(id), appearance: library.appearance,
                              turnSettings: library.turnSettings)
        s.setSystemDark(system.isDark)
        s.onPositionChange = { [weak s] position, progress in
            guard let s else { return }
            LibraryStore.shared.updatePosition(s.bookID, position: position, progress: progress)
        }
        s.onNotesChange = { [weak s] notes in
            guard let s else { return }
            LibraryStore.shared.saveNotes(notes, for: s.bookID)
        }
        s.onPageOptionsChange = { [weak s] o in
            guard let s else { return }
            LibraryStore.shared.setPageOptions(s.bookID, o)
        }
        s.onAppearanceChange = { a in
            LibraryStore.shared.setAppearance(a)
        }
        library.markOpened(id)
        session = s
        Task { await s.open() }
    }
}

/// 閱讀畫面：書頁＋浮在上面的工具列、底部頁碼、側邊面板、選字選單
struct ReaderScreen: View {
    @Bindable var session: ReaderSession
    @Environment(LibraryStore.self) private var library
    @Environment(MakingStore.self) private var making
    @Environment(SystemAppearance.self) private var system
    @Environment(\.openWindow) private var openWindow
    @State private var comparing: CompareRequest?
    @State private var appearanceShown = false
    @State private var scrubValue: Double = 0
    @State private var scrubbing = false

    private var theme: ReaderTheme { session.theme }
    private var ink: Color { Color(rgb: theme.ink) }
    private var secondary: Color { Color(rgb: theme.secondary) }
    /// EPUB 是紙的顏色；PDF 是書頁底下桌面的顏色
    private var paper: Color { Color(rgb: session.isPDF ? theme.desk : theme.paper) }

    // 一長串修飾詞編譯器推不出來，分成三段
    var body: some View {
        followed
            .animation(.easeInOut(duration: 0.25), value: session.chromeVisible)
            .animation(.easeInOut(duration: 0.2), value: session.panel)
            .animation(.easeInOut(duration: 0.2), value: session.findIndex == nil)
            .animation(.easeInOut(duration: 0.2), value: session.pointerNearBottom)
    }

    /// 跟著系統、外觀設定和書庫的改變
    private var followed: some View {
        titled
            .onChange(of: system.isDark, initial: true) { _, dark in session.setSystemDark(dark) }
            .onChange(of: library.appearance) { _, a in session.setAppearance(a) }
            .onChange(of: library.turnSettings) { _, s in session.setTurnSettings(s) }
            // PDF 剛加入就打開：背景看出是直排之後，改成往右翻
            .onChange(of: library.book(session.bookID)?.pageOptions) { _, o in if let o { session.setPageOptions(o) } }
            .onChange(of: appearanceShown) { _, shown in session.setChromeLocked(shown) }
            .onDisappear { LibraryStore.shared.saveNow() }
    }

    private var titled: some View {
        layers
            .navigationTitle(session.title.isEmpty ? "閱讀" : session.title)
            .focusedSceneValue(\.readerSession, session)
            .focusedSceneValue(\.focusedBookID, session.bookID)
            .onReceive(NotificationCenter.default.publisher(for: .inkbackCompare)) { n in
                if n.object as? ReaderSession === session { compareHere() }
            }
            .sheet(item: $comparing) { r in
                ProofView(jobID: r.jobID, title: session.title, passage: r.passage).environment(making)
            }
            .onReceive(NotificationCenter.default.publisher(for: .inkbackBookReplaced)) { n in
                guard let r = n.object as? BookReplacement, r.old == session.bookID else { return }
                Task {
                    await session.replace(bookID: r.new, epubURL: library.paths.epub(r.new), cacheURL: library.paths.cache(r.new),
                                          position: library.book(r.new)?.position, notes: library.notes(r.new))
                }
            }
    }

    private var layers: some View {
        ZStack {
            paper.ignoresSafeArea()
            ReaderViewHost(view: session.readerView, dark: theme.isDark)
                .popover(item: Binding(get: { session.selection }, set: { if $0 == nil { session.selectionMenuClosed() } }),
                         attachmentAnchor: .rect(.rect(session.selection?.rect ?? .zero)),
                         arrowEdge: menuEdge) { s in
                    SelectionMenu(session: session, selection: s, compare: job == nil ? nil : { compare(session.passage(s)) })
                }
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                bottomBar
            }
            .ignoresSafeArea()

            if let panel = session.panel {
                panelOverlay(panel)
            }
            if job?.phase == .exporting {
                Label("正在更新書…", systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 12))
                    .padding(.horizontal, 14)
                    .frame(height: 30)
                    .background(.regularMaterial, in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 48)
                    .allowsHitTesting(false)
            }
            if let error = session.errorMessage {
                errorView(error)
            } else if session.isLoading {
                ProgressView()
                    .controlSize(.small)
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
    }

    /// 選字選單從文字的哪一邊跳出來：直排在左邊（放不下就右邊），橫排在下面（太低就上面）
    private var menuEdge: Edge {
        guard let r = session.selection?.rect else { return .bottom }
        if session.book?.hasVerticalWriting == true { return r.minX > 260 ? .leading : .trailing }
        return r.maxY < session.readerView.bounds.height * 0.6 ? .bottom : .top
    }

    // MARK: - 頂端工具列

    private var topBar: some View {
        HStack(spacing: 4) {
            ChromeButton(symbol: "chevron.backward", title: "書庫", color: ink) {
                openWindow(id: WindowID.library)
            }
            .help("回到書庫")
            ChromeButton(symbol: "list.bullet", title: nil, color: ink) { session.toggle(.toc) }
                .help("目錄")
            ChromeButton(symbol: "note.text", title: nil, color: ink) { session.toggle(.notes) }
                .help("筆記、螢光筆與書籤")
            // 中間：書名；按住可以拖動視窗
            Text(session.title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .allowsWindowActivationEvents(true)
            ChromeButton(symbol: "magnifyingglass", title: nil, color: ink) { session.toggle(.search) }
                .help("搜尋整本書（⌘F）")
            ChromeButton(symbol: session.isBookmarked ? "bookmark.fill" : "bookmark", title: nil,
                         color: session.isBookmarked ? .red : ink) { session.toggleBookmark() }
                .help(session.isBookmarked ? "拿掉這一頁的書籤（⌘D）" : "在這一頁加上書籤（⌘D）")
            ChromeButton(symbol: nil, title: "Aa", color: ink) { appearanceShown.toggle() }
                .help("外觀")
                .popover(isPresented: $appearanceShown, arrowEdge: .bottom) {
                    AppearancePanel(session: session)
                }
            moreMenu
        }
        .padding(.leading, 78)   // 讓出視窗左上角的紅黃綠按鈕
        .padding(.trailing, 46)  // 讓出右上角的書籤緞帶
        .padding(.top, 9)
        .frame(height: 50, alignment: .top)
        .background { if session.isZoomed { paper.opacity(0.94) } }   // 放大時工具列底下是書頁的字
        .opacity(session.chromeVisible ? 1 : 0)
        .allowsHitTesting(session.chromeVisible)
    }

    /// 匯出、翻譯、轉成文字書、對照原書
    private var moreMenu: some View {
        Menu {
            Button(session.isPDF ? "匯出 PDF…" : "匯出 EPUB…") { library.export(session.bookID) }
            if session.isPDF {
                Button("轉成文字書…") { convert() }
            } else {
                Button("翻譯…") { TranslateStore.shared.ask(session.bookID) }
            }
            if job != nil { Button("對照原書…") { compareHere() } }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 15, weight: .medium)).foregroundStyle(ink)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .tint(ink)
        .fixedSize()
        .padding(.horizontal, 8)
        .frame(height: 28)
        .environment(\.colorScheme, theme.isDark ? .dark : .light)
        .help("匯出、翻譯")
    }

    /// PDF 轉成文字書：確認視窗在書庫
    private func convert() {
        guard let book = library.book(session.bookID) else { return }
        session.setPanel(nil)
        Task { await making.propose(shelf: book) }
    }

    // MARK: - 底部：頁碼與進度條

    private var bottomBar: some View {
        VStack(spacing: 2) {
            if session.findIndex != nil, session.panel == nil {
                FindBar(session: session)
                    .environment(\.colorScheme, theme.isDark ? .dark : .light)
                    .transition(.opacity)
            } else if canScrub && (session.pointerNearBottom || scrubbing) && session.chromeVisible {
                Slider(value: $scrubValue, in: 1 ... Double(max(2, session.totalPages ?? 2))) { editing in
                    scrubbing = editing
                    if !editing { session.go(toGlobalPage: Int(scrubValue.rounded())) }
                }
                .controlSize(.small)
                .frame(maxWidth: 520)
                .padding(.horizontal, 60)
                .transition(.opacity)
            }
            HStack {
                Text(scrubbing ? "第 \(Int(scrubValue.rounded())) 頁" : session.pageLabel)
                Spacer()
                Text(session.remainingLabel)
            }
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(secondary)
            .padding(.horizontal, 22)
            .opacity(session.isZoomed ? 0 : 1)   // 放大時書頁鋪滿視窗，頁碼會壓在字上
            .allowsHitTesting(false)
        }
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
        .onChange(of: session.globalPage) { _, g in
            if !scrubbing, let g { scrubValue = Double(g) }
        }
    }

    private var canScrub: Bool { (session.totalPages ?? 0) > 1 }

    // MARK: - 側邊面板：目錄與筆記在左邊，搜尋在右邊

    private func panelOverlay(_ panel: ReaderPanel) -> some View {
        let onLeft = panel != .search
        return ZStack(alignment: onLeft ? .leading : .trailing) {
            Color.black.opacity(theme.isDark ? 0.35 : 0.15)
                .ignoresSafeArea()
                .onTapGesture { session.setPanel(nil) }
            Group {
                switch panel {
                case .toc: TOCPanel(session: session)
                case .notes: NotesPanel(session: session)
                case .search: SearchPanel(session: session, convert: convert)
                }
            }
            .frame(width: 320)
            .frame(maxHeight: .infinity)
            .background(.regularMaterial)
            .environment(\.colorScheme, theme.isDark ? .dark : .light)
            .shadow(color: .black.opacity(0.2), radius: 12, x: onLeft ? 4 : -4)
            .ignoresSafeArea()
            .transition(.move(edge: onLeft ? .leading : .trailing))
        }
    }

    // MARK: - 對照原書（Inkback 做的書才有）

    private var job: MakeJob? { making.job(forBook: session.bookID) }

    private func compare(_ passage: BookPassage) {
        guard let job else { return }
        if job.isActive && job.phase != .exporting {
            library.alertMessage = "這本書正在製書中（\(job.statusText)），做完或停止之後才能對照原書。"
            openWindow(id: WindowID.library)
            return
        }
        comparing = CompareRequest(jobID: job.id, passage: passage)
    }

    /// 選單或 ⌥⌘R：有選取的字就從那裡開始，沒有就從這一頁開始
    private func compareHere() {
        if let s = session.selection {
            session.endSelection()
            compare(session.passage(s))
        } else if let p = session.currentPassage {
            compare(p)
        }
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 36, weight: .light))
            Text("這本書無法打開").font(.title3.weight(.semibold))
            Text(message).multilineTextAlignment(.center).frame(maxWidth: 380)
            Button("回到書庫") { openWindow(id: WindowID.library) }
        }
        .foregroundStyle(ink)
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(paper)
    }
}

/// 要對照原書的哪一段
struct CompareRequest: Identifiable {
    let id = UUID()
    let jobID: String
    let passage: BookPassage
}

/// 工具列按鈕：沒有底色，滑鼠移上去才出現淡淡的底
struct ChromeButton: View {
    let symbol: String?
    let title: String?
    let color: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if let symbol { Image(systemName: symbol).font(.system(size: 14, weight: .medium)) }
                if let title {
                    Text(title).font(.system(size: title == "Aa" ? 15 : 13, weight: title == "Aa" ? .semibold : .regular))
                }
            }
            .foregroundStyle(color)
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 6).fill(color.opacity(hovering ? 0.1 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// 把 ReaderView（AppKit）放進 SwiftUI
struct ReaderViewHost: NSViewRepresentable {
    let view: ReaderView
    let dark: Bool

    func makeNSView(context: Context) -> ReaderView { view }

    func updateNSView(_ nsView: ReaderView, context: Context) {
        // 視窗外觀跟著紙色：紅黃綠按鈕、彈出視窗在夜間時也是深色
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        if nsView.window?.appearance?.name != appearance?.name {
            nsView.window?.appearance = appearance
        }
        DispatchQueue.main.async {
            if let window = nsView.window, window.appearance?.name != appearance?.name {
                window.appearance = appearance
            }
        }
    }
}
