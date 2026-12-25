import SwiftUI
import InkbackCore

/// 「製書與翻譯」：每一本的進度，做完可以打開、匯出或翻譯
struct MakingView: View {
    @Environment(MakingStore.self) private var making
    @Environment(TranslateStore.self) private var translate
    @State private var removing: MakeJob?
    @State private var proofing: MakeJob?
    @State private var reviewing: MakeJob?

    var body: some View {
        LazyVStack(spacing: 12) {
            if making.paused.count > 1 || making.stoppable.count > 1 {
                HStack(spacing: 10) {
                    Text(summary).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    if making.paused.count > 1 { Button("全部繼續（\(making.paused.count)）") { making.resumeAll() } }
                    if making.stoppable.count > 1 { Button("全部停止") { making.stopAll() } }
                }
            }
            ForEach(translate.jobs) { TranslateRow(job: $0) }
            ForEach(making.jobs) { job in
                row(job)
            }
        }
        .padding(28)
        .sheet(item: $proofing) { job in
            ProofView(jobID: job.id, title: job.info.options.title)
                .environment(making)
        }
        .sheet(item: $reviewing) { job in
            AIReviewSheet(job: job, plan: job.info.options.ai ?? AIStore.shared.settings.plan)
                .environment(making)
                .environment(AIStore.shared)
        }
        .confirmationDialog(removing.map { "刪除《\($0.info.options.title)》的製書資料？" } ?? "",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible) {
            Button("刪除", role: .destructive) {
                if let j = removing { making.remove(j.id) }
                removing = nil
            }
            Button("取消", role: .cancel) { removing = nil }
        } message: {
            Text("會刪除複製進來的 PDF 和辨識結果。原本的 PDF 和書架上做好的書都不受影響。")
        }
    }

    private var summary: String {
        let done = making.jobs.filter { $0.phase == .done }.count
        return "\(making.jobs.count) 本，做好 \(done) 本" + (making.stoppable.isEmpty ? "" : "，還有 \(making.stoppable.count) 本在排隊或進行中")
    }

    private func row(_ job: MakeJob) -> some View {
        MakingRow(symbol: symbol(job), tint: job.phase == .failed ? .red : job.phase == .done ? .green : .accentColor, title: job.info.options.title,
                  progress: job.phase == .recognizing || job.phase == .paused || job.phase == .reviewing && job.total > 0 ? .some(job.fraction) : nil,
                  busy: job.phase == .exporting || job.phase == .reviewing, status: job.statusText, remaining: job.remaining,
                  stacked: job.phase == .done) {
            buttons(job)
        }
    }

    private func symbol(_ job: MakeJob) -> String {
        switch job.phase {
        case .waiting: return "hourglass"
        case .recognizing, .exporting: return "text.viewfinder"
        case .reviewing: return "sparkles"
        case .paused: return "pause.circle"
        case .failed: return "exclamationmark.triangle"
        case .done: return "checkmark.circle"
        }
    }

    @ViewBuilder
    private func buttons(_ job: MakeJob) -> some View {
        Group {
            switch job.phase {
            case .waiting, .recognizing, .reviewing:
                Button("停止") { making.stop(job.id) }
            case .paused:
                Button("繼續") { making.resume(job.id) }
            case .failed:
                Button("再試一次") { making.resume(job.id) }
            case .exporting:
                EmptyView()
            case .done:
                Button("打開") { if let id = job.info.bookID { WindowOpener.openBook(id) } }
                    .disabled(job.info.bookID == nil)
                Menu("匯出") {
                    Button("EPUB…") { making.saveAs(job.id, .epub) }
                    Button("純文字 TXT…") { making.saveAs(job.id, .text) }
                    Button("Markdown…") { making.saveAs(job.id, .markdown) }
                }
                .fixedSize()
                Button("翻譯…") { if let id = job.info.bookID { translate.ask(id) } }
                    .disabled(job.info.bookID == nil)
                Button("對照原書…") { proofing = job }
                if job.info.aiProblem != nil {
                    Button("繼續 AI 核對") { making.resume(job.id) }
                } else {
                    Button("用 AI 核對…") { reviewing = job }
                }
            }
            Menu {
                if job.phase == .paused, job.stage != nil {
                    Button("不等 AI，先做成書") { making.export(job.id) }
                    Button("換一個 AI…") { reviewing = job }
                }
                if job.phase == .done {
                    Menu("換版式重新輸出") {
                        Button("橫排") { making.relayout(job.id, .horizontal) }
                        Button("直排") { making.relayout(job.id, .vertical) }
                    }
                    if job.info.aiProblem != nil { Button("換一個 AI 核對…") { reviewing = job } }
                    if job.info.aiMessage != nil { Button("拿掉所有 AI 改的字") { making.removeAI(job.id) } }
                }
                Button("在 Finder 中顯示") { making.showInFinder(job.id) }
                Divider()
                Button("刪除製書資料…", role: .destructive) { removing = job }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }
}

/// 製書或翻譯的一列：圖示、書名、進度、說明、按鈕。做完的按鈕比較多，放在下面一排。
struct MakingRow<Buttons: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    /// 做了多少；nil 是不顯示，或還不知道（busy 是 true 時）
    let progress: Double?
    let busy: Bool
    let status: String
    let remaining: String?
    var stacked = false
    @ViewBuilder let buttons: Buttons

    var body: some View {
        HStack(alignment: stacked ? .top : .center, spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(tint)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline).lineLimit(1)
                if let progress {
                    ProgressView(value: progress)
                } else if busy {
                    ProgressView().progressViewStyle(.linear)
                }
                HStack(spacing: 8) {
                    Text(status)
                    if let remaining { Text(remaining) }
                }
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
                if stacked { HStack(spacing: 10) { buttons }.padding(.top, 5) }
            }
            Spacer(minLength: 0)
            if !stacked { HStack(spacing: 10) { buttons } }
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08)))
    }
}
