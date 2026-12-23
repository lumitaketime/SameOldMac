import SwiftUI
import AppKit
import ReaderKit

/// Aa 彈出視窗：字級、字型、背景、行距、邊界、翻頁方式、版式
struct AppearancePanel: View {
    @Bindable var session: ReaderSession
    @State private var installed: Set<String> = AppearancePanel.installedFamilies()

    private var a: ReaderAppearance { session.appearance }

    private func update(_ change: (inout ReaderAppearance) -> Void) {
        var copy = session.appearance
        change(&copy)
        session.setAppearance(copy)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 字級
            HStack(spacing: 0) {
                Button { session.smallerFont() } label: {
                    Text("A").font(.system(size: 14)).frame(maxWidth: .infinity, minHeight: 30)
                }
                .disabled(!a.canShrink)
                .help("縮小字（⌘－）")
                Divider().frame(height: 22)
                Button { session.biggerFont() } label: {
                    Text("A").font(.system(size: 22)).frame(maxWidth: .infinity, minHeight: 30)
                }
                .disabled(!a.canGrow)
                .help("放大字（⌘＋）")
            }
            .buttonStyle(.plain)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))

            // 字型
            VStack(spacing: 2) {
                ForEach(ReaderFont.allCases) { font in
                    fontRow(font)
                }
            }

            // 背景
            HStack(spacing: 12) {
                ForEach(ReaderTheme.allCases) { t in
                    themeSwatch(t)
                }
            }
            .frame(maxWidth: .infinity)
            Toggle("深色模式時自動改成夜間", isOn: Binding(get: { a.autoNight }, set: { v in update { $0.autoNight = v } }))
                .toggleStyle(.checkbox)
                .font(.system(size: 12))

            Divider()

            row("行距") {
                Picker("行距", selection: Binding(get: { a.lineSpacing }, set: { v in update { $0.lineSpacing = v } })) {
                    Text("緊").tag(0); Text("中").tag(1); Text("寬").tag(2)
                }
            }
            row("邊界") {
                Picker("邊界", selection: Binding(get: { a.margin }, set: { v in update { $0.margin = v } })) {
                    Text("窄").tag(0); Text("中").tag(1); Text("寬").tag(2)
                }
            }
            row("翻頁") {
                Picker("翻頁", selection: Binding(get: { a.turnStyle }, set: { v in update { $0.turnStyle = v } })) {
                    ForEach(PageTurnStyle.allCases) { s in Text(s.displayName).tag(s) }
                }
            }
            row("版式") {
                Picker("版式", selection: Binding(get: { a.layout }, set: { v in update { $0.layout = v } })) {
                    ForEach(LayoutMode.allCases) { m in Text(m.displayName).tag(m) }
                }
            }

            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                note("系統開啟了「減少動態效果」，翻頁會改用淡入。")
            } else if a.turnStyle == .curl, !session.readerView.supportsCurl {
                note("這台電腦沒有可用的 Metal 顯示功能，仿真翻頁改用滑動代替。")
            }
        }
        .padding(16)
        .frame(width: 300)
        .onAppear { installed = Self.installedFamilies() }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            Text(title).font(.system(size: 12)).frame(width: 34, alignment: .leading)
            content()
                .pickerStyle(.segmented)
                .labelsHidden()
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func fontRow(_ font: ReaderFont) -> some View {
        let selected = a.font == font
        let available = font.familyNames.isEmpty || font.familyNames.contains { installed.contains($0) }
        return Button {
            update { $0.font = font }
        } label: {
            HStack {
                Text(font.displayName)
                    .font(previewFont(font))
                Spacer()
                if !available {
                    Text("未安裝").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if selected {
                    Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold))
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.14) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(available ? font.displayName : "這個字型還沒下載：請打開「字體簿」，搜尋「\(font.familyNames.first ?? "")」並按「下載」。")
    }

    private func previewFont(_ font: ReaderFont) -> Font {
        if let name = font.familyNames.first(where: { installed.contains($0) }) {
            return .custom(name, size: 14)
        }
        return .system(size: 14)
    }

    private func themeSwatch(_ t: ReaderTheme) -> some View {
        let selected = a.theme == t
        return Button {
            update { $0.theme = t }
        } label: {
            VStack(spacing: 4) {
                Circle()
                    .fill(Color(rgb: t.paper))
                    .overlay(Text("文").font(.system(size: 13)).foregroundStyle(Color(rgb: t.ink)))
                    .overlay(Circle().strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.2),
                                                   lineWidth: selected ? 2.5 : 1))
                    .frame(width: 36, height: 36)
                Text(t.displayName).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .help(t.displayName)
    }

    static func installedFamilies() -> Set<String> {
        Set(NSFontManager.shared.availableFontFamilies)
    }
}
