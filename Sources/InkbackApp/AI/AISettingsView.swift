import SwiftUI
import InkbackCore

/// 設定 → AI：四個來源的狀態、新書預設要不要用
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
        .frame(width: 640)
        .onAppear { ai.refresh() }
    }

    private func row(_ p: AIProvider) -> some View {
        HStack(spacing: 10) {
            Circle().fill(ai.states[p]?.isReady == true ? Color.green : Color.primary.opacity(0.2)).frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name)
                Text(status(p)).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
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
        case .ready(let models, let detail): return p == .local ? "\(detail)：\(models.count) 個模型" : "可以使用（\(detail)）"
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
