import SwiftUI
import InkbackCore
import ReaderKit

@main
struct InkbackApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var library = LibraryStore.shared
    @State private var system = SystemAppearance.shared

    var body: some Scene {
        Window("書庫", id: WindowID.library) {
            LibraryView()
                .environment(library)
                .environment(MakingStore.shared)
                .environment(system)
                .background(OpenWindowCatcher())
        }
        .defaultSize(width: 1080, height: 720)
        .commands { InkbackCommands(library: library) }

        WindowGroup("閱讀", id: WindowID.reader, for: String.self) { $bookID in
            ReaderWindowView(bookID: $bookID)
                .environment(library)
                .environment(MakingStore.shared)
                .environment(system)
                .background(OpenWindowCatcher())
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 820)
        .commandsRemoved()

        Settings {
            AISettingsView().environment(AIStore.shared)
        }
    }
}

enum WindowID {
    static let library = "library"
    static let reader = "reader"
}

/// 系統的淺色／深色模式（不受閱讀視窗自己的外觀影響）
@MainActor
@Observable
final class SystemAppearance {
    static let shared = SystemAppearance()
    private(set) var isDark = false
    @ObservationIgnored private var observation: NSKeyValueObservation?

    private init() {
        update()
        observation = NSApplication.shared.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.update() }
        }
    }

    private func update() {
        let dark = NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if dark != isDark { isDark = dark }
    }
}

/// 讓 AppDelegate（例如在 Finder 雙擊 EPUB）也能開新視窗
@MainActor
enum WindowOpener {
    static var action: OpenWindowAction?
    static var pending: [String] = []

    static func openBook(_ id: String) {
        LibraryStore.shared.markOpened(id)
        if let action {
            action(id: WindowID.reader, value: id)
        } else {
            pending.append(id)
        }
    }

    /// PDF 的確認視窗要有書庫視窗才顯示得出來
    static func openLibrary() { action?(id: WindowID.library) }

    static func install(_ action: OpenWindowAction) {
        self.action = action
        let queued = pending
        pending.removeAll()
        for id in queued { action(id: WindowID.reader, value: id) }
    }
}

private struct OpenWindowCatcher: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear { WindowOpener.install(openWindow) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let out = LaunchOptions.selfTestOutput {
            // 自動測試模式：不開書庫視窗，跑完就結束
            for w in NSApp.windows { w.close() }
            Task { @MainActor in
                let code = await SelfTest(output: out).run()
                exit(code)
            }
            return
        }
        AIFolder.removeOld()
        Task { @MainActor in await LibraryStore.shared.installSamplesIfNeeded() }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter { $0.isFileURL }
        guard !files.isEmpty else { return }
        if files.contains(where: { $0.pathExtension.lowercased() != "epub" }) { WindowOpener.openLibrary() }
        Task { @MainActor in
            let ids = await LibraryStore.shared.addFiles(files)
            for id in ids { WindowOpener.openBook(id) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        MakingStore.shared.quit()
        LibraryStore.shared.saveNow()
        LibraryStore.shared.saveSettingsNow()
    }
}

/// 選單
struct InkbackCommands: Commands {
    let library: LibraryStore
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.readerSession) private var session

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("書庫") { openWindow(id: WindowID.library) }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Button("加入 EPUB、PDF 或資料夾…") { NotificationCenter.default.post(name: .inkbackImport, object: nil) }
                .keyboardShortcut("o")
        }
        CommandGroup(after: .toolbar) {
            Button("放大字") { session?.biggerFont() }
                .keyboardShortcut("+")
                .disabled(session == nil)
            Button("縮小字") { session?.smallerFont() }
                .keyboardShortcut("-")
                .disabled(session == nil)
            Button("目錄") { session?.toggle(.toc) }
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(session == nil)
            Button("筆記與書籤") { session?.toggle(.notes) }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(session == nil)
            Button(session?.isBookmarked == true ? "拿掉書籤" : "加上書籤") { session?.toggleBookmark() }
                .keyboardShortcut("d")
                .disabled(session == nil)
            Button("對照原書…") { NotificationCenter.default.post(name: .inkbackCompare, object: session) }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(session.flatMap { MakingStore.shared.job(forBook: $0.bookID) } == nil)
            Divider()
        }
        CommandGroup(after: .textEditing) {
            Button("搜尋整本書…") { session?.toggle(.search) }
                .keyboardShortcut("f")
                .disabled(session == nil)
            Button("下一筆") { session?.nextHit() }
                .keyboardShortcut("g")
                .disabled(session?.searchResult?.hits.isEmpty != false)
            Button("上一筆") { session?.previousHit() }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(session?.searchResult?.hits.isEmpty != false)
        }
        CommandGroup(after: .appInfo) {
            Button("翻頁手感…") { NotificationCenter.default.post(name: .inkbackTurnSettings, object: nil) }
        }
    }
}

extension Notification.Name {
    static let inkbackImport = Notification.Name("InkbackImport")
    static let inkbackTurnSettings = Notification.Name("InkbackTurnSettings")
    /// 選單的「對照原書」；object 是 ReaderSession
    static let inkbackCompare = Notification.Name("InkbackCompare")
    /// object 是 BookReplacement
    static let inkbackBookReplaced = Notification.Name("InkbackBookReplaced")
}

/// 書重新產生，換成新的檔案
struct BookReplacement {
    let old: String
    let new: String
}


struct ReaderSessionKey: FocusedValueKey {
    typealias Value = ReaderSession
}

extension FocusedValues {
    var readerSession: ReaderSession? {
        get { self[ReaderSessionKey.self] }
        set { self[ReaderSessionKey.self] = newValue }
    }
}
