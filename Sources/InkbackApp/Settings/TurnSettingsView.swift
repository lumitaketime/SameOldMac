import SwiftUI
import AppKit
import ReaderKit

/// 設定 → 翻頁：上面是真的可以翻的書，下面的滑桿一拉就看得到變化。打開中的書也會跟著變。
struct TurnSettingsView: View {
    @Environment(LibraryStore.self) private var library
    @State private var preview: TurnPreview?
    @State private var advanced: Bool
    @State private var message: String?

    init(advanced: Bool = false) { _advanced = State(initialValue: advanced) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            stage
            presets
            HStack(alignment: .top, spacing: 36) {
                column("紙張") {
                    slider("紙的厚薄", "薄", "厚", \.maxCurlRadius, 0.03 ... 0.3, .pose(0.45))
                    slider("紙角抬起", "平", "翹", \.autoTurnLift, 0 ... 0.35, .pose(0.3))
                    slider("影子", "淡", "深", \.shadowOpacity, 0 ... 0.8, .pose(0.45))
                    slider("捲起處的明暗", "亮", "暗", \.minShade, 0.3 ... 1, .pose(0.45), reversed: true)
                    slider("背面透出的字", "不透", "明顯", \.backsideShowThrough, 0 ... 0.5, .pose(0.55))
                }
                column("動作") {
                    slider("翻頁速度", "慢", "快", \.autoTurnDuration, 0.2 ... 1.6, .play, reversed: true)
                    slider("放手之後", "慢慢落下", "俐落", \.springResponse, 0.12 ... 0.9, .play, reversed: true)
                    slider("翻過多少才算翻頁", "一點點", "大半頁", \.commitProgress, 0.15 ... 0.85, .poseAtValue)
                    slider("點左右邊緣翻頁的範圍", "窄", "寬", \.edgeHotZone, 0.05 ... 0.45, .zone)
                }
            }
            DisclosureGroup("更多", isExpanded: $advanced) {
                HStack(alignment: .top, spacing: 36) {
                    column(nil) {
                        slider("連續翻頁的速度", "慢", "快", \.rapidTurnDuration, 0.08 ... 0.8, .none, reversed: true)
                        slider("捲起的過程", "馬上捲", "漸漸捲", \.radiusRamp, 0.05 ... 0.8, .pose(0.15))
                        slider("書的頭尾翻不動時的彈動", "小", "大", \.boundaryLift, 0 ... 0.5, .none)
                    }
                    column(nil) {
                        slider("輕掃翻頁的力道", "輕", "用力", \.flickVelocity, 100 ... 2500, .none)
                        slider("點一下時容許的晃動", "小", "大", \.clickSlop, 1 ... 20, .none)
                    }
                }
                .padding(.top, 8)
            }
        }
        .padding(22)
        .frame(width: 680)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { if preview == nil { preview = TurnPreview(library.turnSettings) } }
        .onDisappear { preview = nil }
        .onChange(of: library.turnSettings) { _, s in preview?.view.turnSettings = s }
    }

    // MARK: - 試翻

    private var stage: some View {
        ZStack {
            Color(rgb: ReaderTheme.white.desk)
            if let preview {
                TurnPreviewHost(view: preview.view)
                if preview.showsZone { zones(preview.view.pagesFrame) }
            }
        }
        .frame(height: 340)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.12)))
        .overlay(alignment: .bottom) {
            Text(hint)
                .font(.system(size: 11))
                .foregroundStyle(Color.black.opacity(0.5))
                .padding(.bottom, 6)
                .allowsHitTesting(false)
        }
    }

    private var hint: String {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return "系統開啟了「減少動態效果」，翻頁會改用淡入" }
        if let preview, !preview.view.supportsCurl { return "這台電腦沒有可用的 Metal 顯示功能，仿真翻頁改用滑動代替" }
        return "可以直接在這裡翻：拖曳書頁、點左右兩邊，或用觸控板雙指左右滑"
    }

    /// 點了會翻頁的範圍
    private func zones(_ pages: CGRect) -> some View {
        let w = pages.width / 2 * library.turnSettings.edgeHotZone
        return ZStack(alignment: .topLeading) {
            ForEach([pages.minX, pages.maxX - w], id: \.self) { x in
                Rectangle().fill(Color.accentColor.opacity(0.25)).frame(width: w, height: pages.height).offset(x: x, y: pages.minY)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    // MARK: - 範本

    private var presets: some View {
        HStack(spacing: 8) {
            ForEach(TurnPreset.all) { p in
                Button(p.name) { set(p.settings); preview?.play() }
                    .buttonStyle(.bordered)
                    .tint(library.turnSettings == p.settings ? Color.accentColor : nil)
            }
            Spacer()
            if let message { Text(message).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
            Button("翻一頁") { preview?.play() }
            Menu {
                Button("拷貝參數") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(library.turnSettings.json(), forType: .string)
                    message = "已拷貝"
                }
                Button("貼上參數") { paste() }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("拷貝或貼上參數")
        }
    }

    private func paste() {
        guard let text = NSPasteboard.general.string(forType: .string) else { message = "剪貼簿裡沒有文字"; return }
        do {
            set(try PageTurnSettings.parse(text))
            message = "已套用"
            preview?.play()
        } catch { message = "剪貼簿裡的不是翻頁參數" }
    }

    private func set(_ s: PageTurnSettings) { library.setTurnSettings(s) }

    // MARK: - 滑桿

    private func column<Content: View>(_ title: String?, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title { Text(title).font(.headline) }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func slider(_ title: String, _ low: String, _ high: String, _ key: WritableKeyPath<PageTurnSettings, Double>,
                        _ range: ClosedRange<Double>, _ show: TurnPreview.Show, reversed: Bool = false) -> some View {
        let value = Binding<Double>(get: {
            let v = min(max(library.turnSettings[keyPath: key], range.lowerBound), range.upperBound)
            return reversed ? range.lowerBound + range.upperBound - v : v
        }, set: { v in
            var s = library.turnSettings
            s[keyPath: key] = reversed ? range.lowerBound + range.upperBound - v : v
            set(s)
            preview?.changed(show, s[keyPath: key])
        })
        return VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.callout)
            Slider(value: value, in: range) { Text(title) } minimumValueLabel: {
                Text(low).font(.caption).foregroundStyle(.secondary)
            } maximumValueLabel: {
                Text(high).font(.caption).foregroundStyle(.secondary)
            } onEditingChanged: { editing in
                if !editing { preview?.finished(show) }
            }
            .labelsHidden()
            .controlSize(.small)
        }
    }
}

/// 一組現成的手感
struct TurnPreset: Identifiable {
    let name: String
    let settings: PageTurnSettings
    var id: String { name }

    private init(_ name: String, _ change: (inout PageTurnSettings) -> Void = { _ in }) {
        var s = PageTurnSettings()
        change(&s)
        (self.name, settings) = (name, s)
    }

    static let all = [
        TurnPreset("預設"),
        TurnPreset("輕薄紙") {
            ($0.maxCurlRadius, $0.radiusRamp, $0.autoTurnLift) = (0.07, 0.18, 0.17)
            ($0.minShade, $0.backsideShowThrough, $0.shadowOpacity) = (0.75, 0.3, 0.25)
            $0.autoTurnDuration = 0.45
        },
        TurnPreset("厚紙") {
            ($0.maxCurlRadius, $0.radiusRamp, $0.autoTurnLift) = (0.2, 0.35, 0.06)
            ($0.minShade, $0.backsideShowThrough, $0.shadowOpacity) = (0.55, 0.03, 0.45)
            ($0.autoTurnDuration, $0.springResponse) = (0.65, 0.45)
        },
        TurnPreset("俐落") {
            ($0.autoTurnDuration, $0.rapidTurnDuration, $0.springResponse) = (0.28, 0.15, 0.2)
            ($0.commitProgress, $0.flickVelocity) = (0.35, 400)
        },
        TurnPreset("慢慢翻") {
            ($0.autoTurnDuration, $0.rapidTurnDuration, $0.springResponse) = (1.1, 0.4, 0.6)
            $0.shadowOpacity = 0.4
        },
    ]
}

/// 試翻的書：調紙張時停在翻到一半，調速度時放手就翻一頁
@MainActor
@Observable
final class TurnPreview {
    enum Show: Equatable { case pose(Double), poseAtValue, play, zone, none }

    @ObservationIgnored let view: ReaderView
    private(set) var showsZone = false
    @ObservationIgnored private var forward = true
    @ObservationIgnored private var rest: Task<Void, Never>?

    init(_ settings: PageTurnSettings) {
        view = ReaderView(frame: CGRect(x: 0, y: 0, width: 636, height: 340))
        var a = ReaderAppearance()
        (a.layout, a.margin, a.turnStyle, a.autoNight) = (.spread, 0.02, .curl, false)
        view.turnSettings = settings
        view.setAppearance(a, theme: .white)
        view.openDemo()
    }

    /// 滑桿正在動
    func changed(_ show: Show, _ value: Double) {
        switch show {
        case .pose(let p): view.pose(at: p)
        case .poseAtValue: view.pose(at: value)
        case .zone: view.endPose(); showsZone = true
        case .play, .none: return
        }
        settle(after: 4)   // 用鍵盤調整時沒有「放開」，過一會兒自己恢復
    }

    /// 放開滑桿
    func finished(_ show: Show) {
        switch show {
        case .pose, .poseAtValue, .zone: settle(after: 1.6)
        case .play: play()
        case .none: break
        }
    }

    private func settle(after seconds: Double) {
        rest?.cancel()
        rest = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            guard let self, !Task.isCancelled else { return }
            self.view.endPose()
            self.showsZone = false
        }
    }

    /// 翻一頁；一次往後、一次往前，不會翻到底
    func play() {
        rest?.cancel()
        showsZone = false
        view.endPose()
        rest = Task { [weak self] in
            for _ in 0 ..< 60 {
                guard let self, !Task.isCancelled else { return }
                if self.view.isIdle {
                    self.view.turn(self.forward ? .next : .previous)
                    self.forward.toggle()
                    return
                }
                try? await Task.sleep(nanoseconds: 30_000_000)
            }
        }
    }
}

struct TurnPreviewHost: NSViewRepresentable {
    let view: ReaderView
    func makeNSView(context: Context) -> ReaderView { view }
    func updateNSView(_ nsView: ReaderView, context: Context) {}
}
