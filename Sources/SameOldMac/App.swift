import AppKit

@main
struct SameOldMacApp {
    @MainActor
    static func main() {
        // 命令列模式（給 CI 測試或進階使用者），不啟動選單列 App
        if let code = CLI.runIfRequested(CommandLine.arguments) {
            exit(code)
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)   // 只出現在選單列，不出現在 Dock
        app.run()
        _ = delegate
    }
}
