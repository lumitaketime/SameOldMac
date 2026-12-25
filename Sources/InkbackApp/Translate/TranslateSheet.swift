import SwiftUI
import InkbackCore

/// 「翻譯…」：選語言、怎麼做、新書的書名
struct TranslateSheet: View {
    let book: BookRecord
    /// 按了開始之後
    var started: (TranslateMethod) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @Environment(AIStore.self) private var ai
    @Environment(LibraryStore.self) private var library
    /// nil：還在看這本書是哪一種文字
    @State private var script: ChineseConverter.Script?
    @State private var options = TranslateOptions()
    @State private var checks = false
    @State private var problem: String?

    init(book: BookRecord, script: ChineseConverter.Script? = nil, options: TranslateOptions? = nil, started: @escaping (TranslateMethod) -> Void = { _ in }) {
        self.book = book
        self.started = started
        _script = State(initialValue: script)
        if let options {
            _options = State(initialValue: options)
            _checks = State(initialValue: options.ai != nil)
        }
    }

    /// 簡繁互換（不是翻成另一種語言）
    private var converts: Bool {
        guard let script, script != .notChinese else { return false }
        return options.target.isChinese
    }

    private var isSame: Bool { (script == .traditional && options.target == .traditional) || (script == .simplified && options.target == .simplified) }

    private var method: TranslateMethod? {
        guard let script else { return nil }
        var o = options
        if converts, !checks { o.ai = nil }
        return try? BookTranslator.method(o, from: script)
    }

    private var usesAI: Bool { !converts || (checks && options.target == .traditional) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("翻譯《\(book.title)》").font(.title2.weight(.semibold)).lineLimit(1)
                Text(found).font(.callout).foregroundStyle(.secondary)
            }
            if let problem {
                Text(problem).foregroundStyle(.red)
            } else if script == nil {
                ProgressView().controlSize(.small)
            } else {
                form
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(converts && !usesAI ? "轉換" : "開始") { begin() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(method == nil || (usesAI && ai.problem(options.ai, needsImage: false) != nil))
            }
        }
        .padding(24)
        .frame(width: 620)
        .task { await look() }
        // 檢查完有哪些 AI 可以用，才替使用者選第一個
        .onChange(of: ai.checking.isEmpty) { _, finished in
            if finished, options.ai == nil { options.ai = ai.firstReady(needsImage: false) }
        }
    }

    private var found: String {
        switch script {
        case .none: return "正在看這本書是哪一種文字…"
        case .simplified: return "這本書是簡體中文。會產生一本新書，原書不會改動。"
        case .traditional: return "這本書是繁體中文。會產生一本新書，原書不會改動。"
        case .notChinese: return "這本書不是中文。會產生一本新書，原書不會改動。"
        }
    }

    @ViewBuilder
    private var form: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 14) {
            GridRow {
                Text("翻成").gridColumnAlignment(.trailing)
                Picker("", selection: $options.target) {
                    ForEach(TranslateTarget.allCases) { Text($0.name).tag($0) }
                }
                .labelsHidden()
                .frame(width: 180)
            }
            if converts, !isSame {
                GridRow {
                    Text("做法")
                    VStack(alignment: .leading, spacing: 8) {
                        if options.target == .traditional {
                            Picker("", selection: $checks) {
                                Text("在這台 Mac 上轉換（幾秒鐘，不用網路）").tag(false)
                                Text("轉換之後，再請 AI 看前後文檢查一遍").tag(true)
                            }
                            .pickerStyle(.radioGroup)
                            .labelsHidden()
                        } else {
                            Text("在這台 Mac 上轉換（幾秒鐘，不用網路）")
                        }
                        Toggle(options.target == .traditional ? "引號換成「」『』" : "引號換成 “ ” ‘ ’", isOn: $options.quotes)
                        if options.target == .traditional {
                            Toggle("換成臺灣用語（例如 軟件 → 軟體、出租車 → 計程車）", isOn: $options.taiwanWords)
                        }
                    }
                }
            }
            GridRow {
                Text("新書名")
                TextField("", text: $options.title, prompt: Text(titlePrompt)).textFieldStyle(.roundedBorder)
            }
        }
        if usesAI, !isSame {
            AIChoiceRow(name: "使用", hint: converts ? "AI 只會指出轉錯的字，由 Inkback 檢查過才改" : "AI 一段一段翻譯，粗體、註腳和圖片都會留在原來的位置",
                        needsImage: false, canSkip: false, choice: $options.ai)
        }
        Text(notice)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var titlePrompt: String {
        if converts { return ChineseConverter(options.target == .simplified ? .toSimplified : .toTraditional, taiwanWords: options.taiwanWords).text(book.title) }
        return "留空：由 AI 翻譯書名"
    }

    private var notice: String {
        if isSame { return "這本書已經是\(options.target.name)了，請選別的語言。" }
        if !usesAI { return "全部在這台 Mac 上進行，不會上傳。" }
        guard let c = options.ai else { return "請選一個 AI。" }
        let time = "可以隨時停止，下次從停下來的地方繼續；進度在左邊的「製書與翻譯」裡看。"
        guard let company = c.provider.company else { return "由這台 Mac 上的 \(c.modelName) 執行，不會上傳，但會花比較久。" + time }
        return "書的文字會送到 \(company)（\(c.modelName)），用的是你自己方案的用量。" + (converts ? "" : "整本翻譯的用量不小，") + time
    }

    private func look() async {
        ai.refresh()
        let preset = AIStore.shared.settings.translate
        if options.ai == nil { options.ai = preset ?? ai.firstReady(needsImage: false) }
        guard script == nil else { return }
        checks = preset != nil
        let url = library.paths.epub(book.id)
        do {
            let s = try await Task.detached(priority: .userInitiated) { try BookTranslator.script(of: url) }.value
            if s == .traditional { options.target = .simplified }
            script = s
        } catch {
            problem = "這本書不能翻譯：\(error.localizedDescription)"
        }
    }

    private func begin() {
        guard let method else { return }
        var o = options
        o.title = o.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if method == .convert { o.ai = nil }
        dismiss()
        Task { await TranslateStore.shared.start(book, o, method) }
        started(method)
    }
}

/// 「製書與翻譯」頁裡的一列翻譯
struct TranslateRow: View {
    let job: TranslateJob
    @Environment(TranslateStore.self) private var store
    @State private var switching = false

    var body: some View {
        MakingRow(symbol: symbol, tint: job.phase == .failed ? .red : job.phase == .done ? .green : .accentColor, title: job.title,
                  progress: job.phase == .running && job.info.total > 0 || job.phase == .paused ? .some(job.fraction) : nil,
                  busy: job.phase == .finishing || job.phase == .running, status: job.statusText, remaining: job.remaining,
                  stacked: job.phase == .done) {
            switch job.phase {
            case .waiting, .running: Button("停止") { store.stop(job.id) }
            case .paused: Button("繼續") { store.resume(job.id) }
            case .failed: Button("再試一次") { store.resume(job.id) }
            case .finishing: EmptyView()
            case .done:
                Button("打開") { if let id = job.info.resultID { WindowOpener.openBook(id) } }.disabled(job.info.resultID == nil)
                Button("匯出 EPUB…") { if let id = job.info.resultID { LibraryStore.shared.export(id) } }.disabled(job.info.resultID == nil)
            }
            Menu {
                if job.phase == .paused || job.phase == .failed { Button("換一個 AI…") { switching = true } }
                Button("從這裡移除", role: .destructive) { store.remove(job.id) }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
        }
        .sheet(isPresented: $switching) {
            SwitchAISheet(choice: job.info.options.ai) { store.resume(job.id, with: $0) }.environment(AIStore.shared)
        }
    }

    private var symbol: String {
        switch job.phase {
        case .waiting: return "hourglass"
        case .running, .finishing: return "character.book.closed"
        case .paused: return "pause.circle"
        case .failed: return "exclamationmark.triangle"
        case .done: return "checkmark.circle"
        }
    }
}

/// 用量到上限時換一家繼續；做好的段落會留著
private struct SwitchAISheet: View {
    @State var choice: AIChoice?
    let done: (AIChoice) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(AIStore.self) private var ai

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("換一個 AI 繼續").font(.title2.weight(.semibold))
            AIChoiceRow(name: "使用", hint: "已經做好的段落會留著，從停下來的地方繼續", needsImage: false, canSkip: false, choice: $choice)
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("繼續") { if let choice { done(choice) }; dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(choice == nil || ai.problem(choice, needsImage: false) != nil)
            }
        }
        .padding(24)
        .frame(width: 600)
        .onAppear { ai.refresh() }
    }
}
