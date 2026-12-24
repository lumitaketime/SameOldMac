import SwiftUI
import InkbackCore

/// 「製書中」：每一本的進度，做完可以打開或另存
struct MakingView: View {
    @Environment(MakingStore.self) private var making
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
        HStack(alignment: .center, spacing: 16) {
            Image(systemName: symbol(job))
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(job.phase == .failed ? Color.red : job.phase == .done ? Color.green : Color.accentColor)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 5) {
                Text(job.info.options.title).font(.headline).lineLimit(1)
                if job.phase == .recognizing || job.phase == .paused || job.phase == .reviewing && job.total > 0 {
                    ProgressView(value: job.fraction)
                } else if job.phase == .exporting || job.phase == .reviewing {
                    ProgressView().progressViewStyle(.linear)
                }
                HStack(spacing: 8) {
                    Text(job.statusText)
                    if let r = job.remaining { Text(r) }
                }
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            buttons(job)
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08)))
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
        HStack(spacing: 10) {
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
                    Button("另存 TXT…") { making.saveAs(job.id, .text) }
                    Button("另存 EPUB…") { making.saveAs(job.id, .epub) }
                    Button("另存 Markdown…") { making.saveAs(job.id, .markdown) }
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
