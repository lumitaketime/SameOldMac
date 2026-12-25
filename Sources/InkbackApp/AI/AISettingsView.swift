import SwiftUI
import InkbackCore

/// 設定 → AI：四個來源的狀態與模型、新書和翻譯預設用哪一個
struct AISettingsView: View {
    @Environment(AIStore.self) private var ai

    var body: some View {
        @Bindable var ai = ai
        VStack(alignment: .leading, spacing: 16) {
            Text("可以用的 AI").font(.headline)
            VStack(spacing: 0) {
                ForEach(AIProvider.allCases) { p in
                    if p != AIProvider.allCases.first { Divider() }
                    row(p)
                }
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
            if let m = ai.signInMessage { Text(m).font(.callout).foregroundStyle(.red) }

            Text("新書預設").font(.headline)
            AIChoiceRow(stage: .scan, choice: $ai.settings.plan.scan)
            AIChoiceRow(stage: .proof, choice: $ai.settings.plan.proof)

            Text("翻譯預設").font(.headline)
            AIChoiceRow(name: "翻譯", hint: "不使用：簡體和繁體互換只在這台 Mac 上做；其他語言要翻譯時再選", needsImage: false, choice: $ai.settings.translate)

            HStack {
                Text("本機模型的位址")
                TextField("", text: $ai.settings.localServer, prompt: Text("留空：自動找 LM Studio 和 Ollama"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { ai.refresh([.local]) }
            }
            Text("Claude、ChatGPT、Gemini 都是透過官方的程式，用你自己登入的方案；Inkback 不會看到帳號密碼，也不需要 API 金鑰。選了連線的 AI，書頁圖片或文字才會送出去。Gemini 的程式會把對話紀錄留在這台 Mac 的「.gemini」資料夾。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(22)
        .frame(width: 680)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { ai.refresh() }
    }

    private func row(_ p: AIProvider) -> some View {
        HStack(spacing: 10) {
            Circle().fill(ai.states[p]?.isReady == true ? Color.green : Color.primary.opacity(0.2)).frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(p.name)
                    if ai.states[p]?.isReady == true { Text("目前使用 \(ai.current(p).modelName)").foregroundStyle(.secondary) }
                }
                Text(status(p)).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                if let a = ai.answers[p] { Text(a.text).font(.callout).foregroundStyle(a.isGood ? Color.green : Color.red).lineLimit(3) }
            }
            Spacer()
            if ai.states[p]?.isReady == true {
                if ai.asking.contains(p) {
                    ProgressView().controlSize(.small)
                } else {
                    Button("試問一句") { ai.ask(p) }.help("真的問一句很短的話，確認現在回答的是哪一個模型（會用掉一點點用量）")
                }
            }
            AIActionButton(provider: p)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func status(_ p: AIProvider) -> String {
        switch ai.states[p] {
        case .none: return "正在檢查…"
        case .missing: return p == .local ? "LM Studio 或 Ollama 沒有打開" : "還沒安裝 \(p.programName)"
        case .signedOut: return "已安裝 \(p.programName)，還沒登入"
        case .ready(let models, let detail):
            let names = models.filter { !$0.id.isEmpty && $0.id != "opus" }.map(\.name)
            if names.isEmpty { return p == .local ? "\(detail)：還沒有模型" : "可以使用（\(detail)）" }
            return "\(detail)：" + names.prefix(5).joined(separator: "、") + (names.count > 5 ? "…共 \(names.count) 個" : "")
        }
    }
}

/// 做好的書再用 AI 核對一次
struct AIReviewSheet: View {
    let job: MakeJob
    @Environment(\.dismiss) private var dismiss
    @Environment(AIStore.self) private var ai
    @Environment(MakingStore.self) private var making
    @State private var plan: AIPlan
    @State private var redo = false
    @State private var finished: [AIStage: Int] = [:]

    init(job: MakeJob, plan: AIPlan) {
        self.job = job
        _plan = State(initialValue: plan)
    }

    private var doneBefore: Int { max(plan.scan == nil ? 0 : finished[.scan] ?? 0, plan.proof == nil ? 0 : finished[.proof] ?? 0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("用 AI 核對《\(job.info.options.title)》").font(.title2.weight(.semibold)).lineLimit(1)
            AIChoiceRow(stage: .scan, choice: $plan.scan)
            AIChoiceRow(stage: .proof, choice: $plan.proof)
            if doneBefore > 0 {
                Toggle("核對過的頁也重做（已經做過 \(doneBefore) 頁）", isOn: $redo)
            }
            Text((plan.isEmpty ? "請至少選一種。" : AIStore.notice(plan)) + "你自己改過的字、採用或退回過的修改都會保留。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("開始核對") {
                    making.review(job.id, plan, redo: redo && doneBefore > 0)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(plan.isEmpty || ai.problem(plan) != nil)
            }
        }
        .padding(24)
        .frame(width: 640)
        .onAppear {
            ai.refresh()
            let p = making.project(job.id)
            for s in AIStage.allCases { finished[s] = p.finishedAI(s, job.info) }
            // 上次全部做完了：再按一次就是想重做
            redo = doneBefore > 0 && job.info.aiProblem == nil
        }
    }
}
