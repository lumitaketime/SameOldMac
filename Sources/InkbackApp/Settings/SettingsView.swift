import SwiftUI
import InkbackCore

/// Inkback → 設定…（⌘,）
struct SettingsView: View {
    var body: some View {
        TabView {
            TurnSettingsView().tabItem { Label("翻頁", systemImage: "book.pages") }
            AISettingsView().tabItem { Label("AI", systemImage: "sparkles") }
        }
    }
}
