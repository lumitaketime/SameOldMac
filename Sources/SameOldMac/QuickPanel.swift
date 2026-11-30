import SwiftUI

/// 點選單列圖示打開的快速面板：總開關、三種樣式、狀態、齒輪與結束。
struct QuickPanel: View {
    @ObservedObject var model: AppModel
    var openSettings: () -> Void
    var quit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 標題列＋總開關
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("隱藏動態島", "Hide Dynamic Island", ja: "Dynamic Island を隠す"))
                        .font(.system(size: 13, weight: .semibold))
                    Text(model.status)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Toggle("", isOn: $model.enabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
            }

            // 三種樣式
            HStack(spacing: 8) {
                ForEach(HideMode.allCases, id: \.self) { mode in
                    StyleCard(mode: mode, selected: model.mode == mode) { model.mode = mode }
                }
            }
            .disabled(!model.enabled)
            .opacity(model.enabled ? 1 : 0.45)

            // 背面 Apple 標誌發光
            HStack(spacing: 8) {
                Image(systemName: model.logoGlowOff ? "lightbulb.slash" : "lightbulb")
                    .frame(width: 18)
                    .foregroundStyle(.secondary)
                Text(L("關閉背面標誌燈", "Turn off the logo light", ja: "背面ロゴのライトをオフ"))
                    .font(.system(size: 12.5))
                Spacer()
                Toggle("", isOn: $model.logoGlowOff)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }

            Divider()

            HStack {
                Button(action: openSettings) {
                    Label(L("設定", "Settings", ja: "設定"), systemImage: "gearshape")
                }
                .buttonStyle(.borderless)
                Spacer()
                Button(L("結束", "Quit", ja: "終了"), action: quit)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 12))
        }
        .padding(14)
        .frame(width: 304)
        .id(model.language)   // 換語言時整個重畫
    }
}

/// 樣式縮圖：螢幕上緣的小示意
struct StyleCard: View {
    let mode: HideMode
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                StylePreview(mode: mode)
                    .frame(width: 84, height: 50)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.12),
                                          lineWidth: selected ? 2.5 : 1)
                    )
                Text(mode.title)
                    .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// 示意圖：淺藍桌布＋選單列＋瀏海（與 App 實際畫的形狀同比例）
struct StylePreview: View {
    let mode: HideMode

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            // 桌布
            ctx.fill(Path(CGRect(origin: .zero, size: size)),
                     with: .linearGradient(Gradient(colors: [Color(red: 0.74, green: 0.83, blue: 0.95),
                                                              Color(red: 0.45, green: 0.58, blue: 0.82)]),
                                           startPoint: .zero, endPoint: CGPoint(x: w * 0.4, y: h)))
            let bar = h * 0.24
            // 選單列
            switch mode {
            case .fullBar:
                ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: bar)), with: .color(.black))
            case .classicNotchFrosted:
                ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: bar)), with: .color(.white.opacity(0.6)))
            case .classicNotch:
                break
            }
            // 選單列上的小點（代表選單文字）
            let dot = mode == .fullBar ? Color.white.opacity(0.85) : Color.black.opacity(0.45)
            for i in 0..<3 {
                ctx.fill(Path(roundedRect: CGRect(x: 5 + CGFloat(i) * 7, y: bar * 0.38, width: 5, height: bar * 0.26),
                              cornerRadius: 1), with: .color(dot))
            }
            ctx.fill(Path(roundedRect: CGRect(x: w - 14, y: bar * 0.38, width: 9, height: bar * 0.26), cornerRadius: 1),
                     with: .color(dot))
            // 瀏海
            if mode.drawsNotch {
                let nw = w * 0.30, nh = bar * 1.05
                let rect = CGRect(x: (w - nw) / 2, y: 0, width: nw, height: nh)
                // SwiftUI 的座標原點在左上，所以上下翻轉後借用 App 的瀏海路徑
                let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: nh)
                let notch = Renderer.notchPath(rect: CGRect(x: rect.minX, y: 0, width: nw, height: nh),
                                               bottomRadius: nh * 0.35, shoulderRadius: nh * 0.17)
                ctx.fill(Path(notch).applying(flip), with: .color(.black))
            }
        }
    }
}
