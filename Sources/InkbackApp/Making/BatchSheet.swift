import SwiftUI
import InkbackCore

/// 一次拖進好幾份 PDF 的確認視窗：每本可以改書名、作者或不勾選，其他選項共用
struct BatchSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AIStore.self) private var ai
    @State var batch: MakeBatch

    private var plan: Binding<AIPlan> {
        Binding(get: { batch.ai ?? AIPlan() }, set: { batch.ai = $0.isEmpty ? nil : $0 })
    }

    private var pages: Int { batch.chosen.reduce(0) { $0 + $1.draft.pageCount } }
    private var known: Int { batch.items.filter(\.known).count }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("把 \(batch.items.count) 份掃描 PDF 轉成書").font(.title2.weight(.semibold))
                Text("不想轉的取消勾選。書名和作者可以直接改。" + (known > 0 ? "有 \(known) 份已經做過，先幫你取消勾選了。" : ""))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            list
            HStack(spacing: 28) {
                Picker("原書的文字", selection: $batch.direction) {
                    Text("自動判斷").tag(MakeOptions.Direction.auto)
                    Text("橫排").tag(MakeOptions.Direction.horizontal)
                    Text("直排").tag(MakeOptions.Direction.vertical)
                }
                .fixedSize()
                Picker("做好的書", selection: $batch.layout) {
                    Text("照原書").tag(MakeOptions.Direction.auto)
                    Text("橫排").tag(MakeOptions.Direction.horizontal)
                    Text("直排").tag(MakeOptions.Direction.vertical)
                }
                .fixedSize()
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("AI 協助（可以不用，整批一起設定）").font(.headline)
                AIChoiceRow(stage: .scan, choice: plan.scan)
                AIChoiceRow(stage: .proof, choice: plan.proof)
            }
            Text(AIStore.notice(plan.wrappedValue) + "會照順序一本一本做，做好就放上書架。中途可以停止或關掉 App，下次按「全部繼續」。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("已勾選 \(batch.chosen.count) 本，共 \(pages) 頁").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button("取消", role: .cancel) {
                    MakingStore.shared.batch = nil
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("全部開始") {
                    let b = batch
                    dismiss()
                    Task { await MakingStore.shared.start(b) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(batch.chosen.isEmpty || ai.problem(plan.wrappedValue) != nil)
            }
        }
        .padding(24)
        .frame(width: 720)
        .onAppear { ai.refresh() }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach($batch.items) { $item in
                    HStack(spacing: 10) {
                        Toggle("", isOn: $item.included).labelsHidden()
                        TextField("書名", text: $item.draft.options.title)
                        TextField("作者", text: $item.draft.options.author, prompt: Text("作者（可以留空）")).frame(width: 150)
                        Text(item.known ? "已做過" : "").foregroundStyle(.orange).frame(width: 44)
                        Text("\(item.draft.pageCount) 頁").monospacedDigit().foregroundStyle(.secondary).frame(width: 64, alignment: .trailing)
                    }
                    .font(.callout)
                    .textFieldStyle(.roundedBorder)
                    .opacity(item.included ? 1 : 0.55)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .help(item.draft.url.lastPathComponent)
                }
            }
            .padding(.vertical, 6)
        }
        .frame(height: min(260, CGFloat(batch.items.count) * 34 + 14))
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }
}
