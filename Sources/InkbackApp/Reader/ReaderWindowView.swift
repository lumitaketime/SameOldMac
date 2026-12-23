import SwiftUI
import InkbackCore
import ReaderKit

/// 一個閱讀視窗
struct ReaderWindowView: View {
    let bookID: String?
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
    }

    private func start() {
        guard session == nil else { return }
        guard let id = bookID, let record = library.book(id) else {
            missing = true
            return
        }
        let s = ReaderSession(bookID: id, epubURL: library.paths.epub(id), cacheURL: library.paths.cache(id),
                              position: record.position, appearance: library.appearance,
                              turnSettings: library.turnSettings)
        s.setSystemDark(system.isDark)
        s.onPositionChange = { position, progress in
            LibraryStore.shared.updatePosition(id, position: position, progress: progress)
        }
        s.onAppearanceChange = { a in
            LibraryStore.shared.setAppearance(a)
        }
        library.markOpened(id)
        session = s
        Task { await s.open() }
    }
}

/// 閱讀畫面：書頁＋浮在上面的工具列、底部頁碼、目錄
struct ReaderScreen: View {
    @Bindable var session: ReaderSession
    @Environment(LibraryStore.self) private var library
    @Environment(SystemAppearance.self) private var system
    @Environment(\.openWindow) private var openWindow
    @State private var appearanceShown = false
    @State private var scrubValue: Double = 0
    @State private var scrubbing = false

    private var theme: ReaderTheme { session.theme }
    private var ink: Color { Color(rgb: theme.ink) }
    private var secondary: Color { Color(rgb: theme.secondary) }
    private var paper: Color { Color(rgb: theme.paper) }

    var body: some View {
        ZStack {
            paper.ignoresSafeArea()
            ReaderViewHost(view: session.readerView, dark: theme.isDark)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                bottomBar
            }
            .ignoresSafeArea()

            if session.tocVisible {
                tocOverlay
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
        .navigationTitle(session.title.isEmpty ? "閱讀" : session.title)
        .focusedSceneValue(\.readerSession, session)
        .onChange(of: system.isDark, initial: true) { _, dark in session.setSystemDark(dark) }
        .onChange(of: library.appearance) { _, a in session.setAppearance(a) }
        .onChange(of: library.turnSettings) { _, s in session.setTurnSettings(s) }
        .onChange(of: appearanceShown) { _, shown in session.setChromeLocked(shown) }
        .onDisappear { LibraryStore.shared.saveNow() }
        .animation(.easeInOut(duration: 0.25), value: session.chromeVisible)
        .animation(.easeInOut(duration: 0.2), value: session.tocVisible)
        .animation(.easeInOut(duration: 0.2), value: session.pointerNearBottom)
    }

    // MARK: - 頂端工具列

    private var topBar: some View {
        HStack(spacing: 4) {
            ChromeButton(symbol: "chevron.backward", title: "書庫", color: ink) {
                openWindow(id: WindowID.library)
            }
            .help("回到書庫")
            ChromeButton(symbol: "list.bullet", title: nil, color: ink) { session.toggleTOC() }
                .help("目錄")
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
            ChromeButton(symbol: nil, title: "Aa", color: ink) { appearanceShown.toggle() }
                .help("外觀")
                .popover(isPresented: $appearanceShown, arrowEdge: .bottom) {
                    AppearancePanel(session: session)
                }
        }
        .padding(.leading, 78)   // 讓出視窗左上角的紅黃綠按鈕
        .padding(.trailing, 14)
        .padding(.top, 9)
        .frame(height: 50, alignment: .top)
        .opacity(session.chromeVisible ? 1 : 0)
        .allowsHitTesting(session.chromeVisible)
    }

    // MARK: - 底部：頁碼與進度條

    private var bottomBar: some View {
        VStack(spacing: 2) {
            if canScrub && (session.pointerNearBottom || scrubbing) && session.chromeVisible {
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
            .allowsHitTesting(false)
        }
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
        .onChange(of: session.globalPage) { _, g in
            if !scrubbing, let g { scrubValue = Double(g) }
        }
    }

    private var canScrub: Bool { (session.totalPages ?? 0) > 1 }

    // MARK: - 目錄

    private var tocOverlay: some View {
        ZStack(alignment: .leading) {
            Color.black.opacity(theme.isDark ? 0.35 : 0.15)
                .ignoresSafeArea()
                .onTapGesture { session.setTOCVisible(false) }
            TOCPanel(session: session)
                .frame(width: 320)
                .frame(maxHeight: .infinity)
                .background(.regularMaterial)
                .environment(\.colorScheme, theme.isDark ? .dark : .light)
                .shadow(color: .black.opacity(0.2), radius: 12, x: 4)
                .ignoresSafeArea()
                .transition(.move(edge: .leading))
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
