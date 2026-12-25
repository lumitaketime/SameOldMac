import SwiftUI
import AppKit
import InkbackCore
import ReaderKit

/// Aa 彈出視窗：字級、字型、背景、行距、邊界、翻頁方式、版式；PDF 是放大縮小與翻頁方向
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
            if session.isPDF { zoomButtons } else { fontControls }

            // 背景
            HStack(spacing: 12) {
                ForEach(ReaderTheme.allCases) { t in
                    themeSwatch(t)
                }
            }
            .frame(maxWidth: .infinity)
            if session.isPDF {
                Toggle("深色背景時，書頁也反轉成深色", isOn: Binding(get: { a.invertsPages }, set: { v in update { $0.invertsPages = v } }))
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
            }
            Toggle("深色模式時自動改成夜間", isOn: Binding(get: { a.autoNight }, set: { v in update { $0.autoNight = v } }))
                .toggleStyle(.checkbox)
                .font(.system(size: 12))

            Divider()

            if !session.isPDF {
                slider("行距", \.lineHeight, ReaderAppearance.lineHeightRange, String(format: "%.1f", a.lineHeight))
            }
            slider(session.isPDF ? "留白" : "邊界", \.margin, ReaderAppearance.marginRange,
                   "\(Int((a.margin * 100).rounded()))%")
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

            if session.isPDF {
                row("方向") {
                    Picker("方向", selection: Binding(get: { session.pageOptions.rightToLeft }, set: { v in setPages { $0.rightToLeft = v } })) {
                        Text("往左翻（橫排）").tag(false)
                        Text("往右翻（直排）").tag(true)
                    }
                }
                Toggle("雙頁時，封面自己一頁", isOn: Binding(get: { session.pageOptions.firstPageAlone }, set: { v in setPages { $0.firstPageAlone = v } }))
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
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

    private func setPages(_ change: (inout PageBookOptions) -> Void) {
        var o = session.pageOptions
        change(&o)
        session.setPageOptions(o)
    }

    // MARK: - 字級與字型（EPUB）、放大縮小（PDF）

    @ViewBuilder
    private var fontControls: some View {
        pair(Text("A").font(.system(size: 14)), "縮小字（⌘－）", a.canShrink, session.smallerFont,
             Text("A").font(.system(size: 22)), "放大字（⌘＋）", a.canGrow, session.biggerFont)
        VStack(spacing: 2) {
            ForEach(ReaderFont.allCases) { font in
                fontRow(font)
            }
        }
    }

    private var zoomButtons: some View {
        pair(Image(systemName: "minus.magnifyingglass"), "縮小（⌘－）", true, session.zoomOut,
             Image(systemName: "plus.magnifyingglass"), "放大（⌘＋，或在觸控板上雙指張開）", true, session.zoomIn)
    }

    private func pair<L: View, R: View>(_ left: L, _ leftHelp: String, _ canLeft: Bool, _ onLeft: @escaping () -> Void,
                                        _ right: R, _ rightHelp: String, _ canRight: Bool, _ onRight: @escaping () -> Void) -> some View {
        HStack(spacing: 0) {
            Button(action: onLeft) { left.frame(maxWidth: .infinity, minHeight: 30).contentShape(Rectangle()) }
                .disabled(!canLeft)
                .help(leftHelp)
            Divider().frame(height: 22)
            Button(action: onRight) { right.frame(maxWidth: .infinity, minHeight: 30).contentShape(Rectangle()) }
                .disabled(!canRight)
                .help(rightHelp)
        }
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
    }

    // MARK: - 列

    /// 沒有段落的滑桿：拉到哪裡就是哪裡
    private func slider(_ title: String, _ key: WritableKeyPath<ReaderAppearance, Double>,
                        _ range: ClosedRange<Double>, _ value: String) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 12)).frame(width: 34, alignment: .leading)
            Slider(value: Binding(get: { a[keyPath: key] }, set: { v in update { $0[keyPath: key] = v } }), in: range) { Text(title) }
                .labelsHidden()
                .controlSize(.small)
            Text(value).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary).frame(width: 30, alignment: .trailing)
        }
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
