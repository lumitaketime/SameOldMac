import SwiftUI
import InkbackCore

/// 選一個大模型：哪一家、哪個模型、想多久
struct AIChoiceRow: View {
    let name: String
    let hint: String
    let needsImage: Bool
    /// 可不可以選「不使用」
    let canSkip: Bool
    @Binding var choice: AIChoice?
    @Environment(AIStore.self) private var ai

    init(name: String, hint: String, needsImage: Bool, canSkip: Bool = true, choice: Binding<AIChoice?>) {
        (self.name, self.hint, self.needsImage, self.canSkip) = (name, hint, needsImage, canSkip)
        _choice = choice
    }

    init(stage: AIStage, choice: Binding<AIChoice?>) {
        self.init(name: stage.name, hint: stage == .scan ? "AI 看著書頁圖片，一行一行核對電腦認出來的字" : "AI 只讀文字，從前後文找出認錯的字",
                  needsImage: stage == .scan, choice: choice)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(name).frame(width: 66, alignment: .leading)
                Picker("", selection: provider) {
                    if canSkip {
                        Text("不使用").tag(AIProvider?.none)
                        Divider()
                    } else if choice == nil {
                        Text("請選擇").tag(AIProvider?.none)
                    }
                    ForEach(AIProvider.allCases) { Text($0.name).tag(AIProvider?.some($0)) }
                }
                .labelsHidden()
                .frame(width: 130)
                if let c = choice {
                    Picker("", selection: model) {
                        ForEach(models(c)) { m in
                            Text(m.note.isEmpty ? m.name : "\(m.name)（\(m.note)）").tag(m.id)
                        }
                    }
                    .labelsHidden()
                    .frame(minWidth: 170, maxWidth: 230)
                    if !efforts(c).isEmpty {
                        Picker("", selection: effort) {
                            ForEach(efforts(c), id: \.self) { Text("思考：" + AIModelOption.effortName($0)).tag($0) }
                        }
                        .labelsHidden()
                        .frame(minWidth: 100, maxWidth: 160)
                    }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                if let c = choice, let p = ai.problem(c, needsImage: needsImage) {
                    Text(p).foregroundStyle(.red)
                    AIActionButton(provider: c.provider)
                } else if let c = choice, ai.states[c.provider] == nil {
                    Text("正在檢查 \(c.provider.name)…").foregroundStyle(.secondary)
                } else {
                    Text(hint).foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            .padding(.leading, 74)
        }
    }

    private var provider: Binding<AIProvider?> {
        Binding(get: { choice?.provider }, set: { p in
            guard p != choice?.provider else { return }
            choice = p.map { ai.initial($0, needsImage: needsImage) }
        })
    }

    private var model: Binding<String> {
        Binding(get: { choice?.model ?? "" }, set: { choice?.model = $0 })
    }

    private var effort: Binding<String> {
        Binding(get: { choice?.effort ?? "" }, set: { choice?.effort = $0 })
    }

    /// 清單裡沒有目前選的模型時（還在檢查，或以前選過）也要列出來
    private func models(_ c: AIChoice) -> [AIModelOption] {
        let list = ai.states[c.provider]?.models ?? []
        if list.contains(where: { $0.id == c.model }) { return list }
        return [AIModelOption(id: c.model, name: c.modelName)] + list
    }

    private func efforts(_ c: AIChoice) -> [String] {
        guard !c.effort.isEmpty else { return [] }
        let list = ai.states[c.provider]?.models.first { $0.id == c.model }?.efforts ?? []
        return list.contains(c.effort) ? list : [c.effort] + list
    }
}

/// 依狀態顯示「登入」「下載」或「重新檢查」
struct AIActionButton: View {
    let provider: AIProvider
    @Environment(AIStore.self) private var ai
    @Environment(\.openURL) private var openURL

    var body: some View {
        if ai.signingIn == provider {
            Text("請在瀏覽器完成登入…").foregroundStyle(.secondary)
        } else if ai.checking.contains(provider) {
            Text("檢查中…").foregroundStyle(.secondary)
        } else if ai.states[provider] == .signedOut {
            Button("登入…") { ai.signIn(provider) }
        } else if ai.states[provider] == .missing {
            Button("去下載…") { openURL(provider.downloadPage) }
            Button("重新檢查") { ai.refresh([provider]) }
        } else {
            Button("重新檢查") { ai.refresh([provider]) }
        }
    }
}
