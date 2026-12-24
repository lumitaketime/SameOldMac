import SwiftUI
import InkbackCore

/// 對照原書：左邊是原來的書頁，右邊是辨識出來的文字，可以直接改；AI 改的字可以逐一還原或採用。
/// 改過的字存成修改清單，原始辨識結果不動。
struct ProofView: View {
    let jobID: String
    let title: String
    /// 從閱讀器打開時：要找的那一段文字
    var passage: BookPassage?
    @Environment(\.dismiss) private var dismiss
    @Environment(MakingStore.self) private var making
    @State private var pageNumber = 1
    @State private var range = 1 ... 1
    @State private var page: ScanPage?
    @State private var original: [String: ScanLine] = [:]
    /// 整本書的修改清單。改了先留在記憶體，稍後一次寫進檔案。
    @State private var patches: [Patch] = []
    @State private var saving: Task<Void, Never>?
    /// 跳到某一行：要先換頁時記在這裡
    @State private var target: String?
    @State private var image: NSImage?
    @State private var focused: String?
    @State private var changed = false
    @State private var pages: PDFPages?
    /// 在這個視窗改過的行。存檔時只換這些行，不蓋掉別的視窗改的。
    @State private var touched: Set<String> = []
    /// 書頁放大，跟著正在看的那一行移動
    @State private var zoomed = false
    @State private var scroll = ScrollPosition(edge: .top)
    /// 從閱讀器跳過來的字在那一行的哪裡
    @State private var along: (line: String, at: Double)?
    @State private var locating = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HSplitView {
                picture.frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                lines.frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 860, idealWidth: 1080, minHeight: 560, idealHeight: 720)
        .task { await start() }
        .task(id: pageNumber) { await load(pageNumber) }
        .onDisappear { saveNow() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("對照原書：《\(title)》").font(.headline).lineLimit(1)
            Spacer()
            Button { pageNumber -= 1 } label: { Image(systemName: "chevron.left") }
                .disabled(pageNumber <= range.lowerBound)
                .help("上一頁")
            Text(locating ? "正在找原書的位置…" : "第 \(pageNumber) 頁／共 \(range.upperBound) 頁").font(.callout.monospacedDigit())
            Button { pageNumber += 1 } label: { Image(systemName: "chevron.right") }
                .disabled(pageNumber >= range.upperBound)
                .help("下一頁")
            Toggle(isOn: $zoomed) { Image(systemName: "plus.magnifyingglass") }
                .toggleStyle(.button)
                .help(zoomed ? "看整頁" : "放大書頁，跟著右邊正在看的那一行")
            Spacer()
            if !aiMarks.isEmpty {
                let waiting = aiMarks.filter { $0.status == .pending }.count
                Button(waiting > 0 ? "下一處待確認（\(waiting)）" : "下一處 AI 修改（\(aiMarks.count)）") { nextMark(waitingOnly: waiting > 0) }
                    .keyboardShortcut("g")
                    .help("跳到下一處 AI 建議或改過的字（⌘G）")
            }
            Button(changed ? "完成並更新書" : "完成") {
                saveNow()
                if changed { making.export(jobID) }
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(12)
    }

    private var picture: some View {
        GeometryReader { geo in
            if let image, let page {
                let fit = min((geo.size.width - 24) / image.size.width, (geo.size.height - 24) / image.size.height)
                let scale = zoomed ? fit * 2.2 : fit
                let w = max(1, image.size.width * scale), h = max(1, image.size.height * scale)
                let sheet = ZStack(alignment: .topLeading) {
                    Image(nsImage: image).resizable().frame(width: w, height: h).rotationEffect(.degrees(-(page.skew ?? 0)))
                    if let line = page.lines.first(where: { key($0) == focused }), line.bbox.count == 4 {
                        Rectangle()
                            .fill(Color.yellow.opacity(0.25))
                            .overlay(Rectangle().strokeBorder(Color.orange, lineWidth: 1.5))
                            .frame(width: line.bbox[2] * w + 8, height: line.bbox[3] * h + 8)
                            .offset(x: line.bbox[0] * w - 4, y: line.bbox[1] * h - 4)
                    }
                }
                .frame(width: w, height: h)
                if zoomed {
                    ScrollView([.horizontal, .vertical]) { sheet }
                        .scrollPosition($scroll)
                        .onChange(of: ZoomTarget(page: page.page, line: focused, size: geo.size, width: w), initial: true) {
                            let point = zoomPoint(page, w, h, geo.size)
                            Task { @MainActor in scroll.scrollTo(point: point) }
                        }
                } else {
                    sheet.position(x: geo.size.width / 2, y: geo.size.height / 2)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.primary.opacity(0.06))
    }

    /// 放大時捲到哪裡：正在看的那一行放在中間
    private func zoomPoint(_ page: ScanPage, _ w: CGFloat, _ h: CGFloat, _ view: CGSize) -> CGPoint {
        var x = 0.5, y = 0.0
        if let line = page.lines.first(where: { key($0) == focused }), line.bbox.count == 4 {
            // 一行比畫面長：從閱讀器來的對準那個字，不然從行首看起
            let at = along.flatMap { $0.line == focused ? $0.at : nil } ?? 0.2
            x = line.bbox[0] + line.bbox[2] * (line.orientation == .vertical ? 0.5 : at)
            y = line.bbox[1] + line.bbox[3] * (line.orientation == .vertical ? at : 0.5)
        }
        return CGPoint(x: min(max(0, x * w - view.width / 2), max(0, w - view.width)),
                       y: min(max(0, y * h - view.height / 2), max(0, h - view.height)))
    }

    @ViewBuilder
    private var lines: some View {
        if let page, !page.lines.isEmpty {
            let marks = Dictionary(grouping: visibleMarks(page)) { $0.lineKey }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(page.lines, id: \.self.identity) { line in
                            VStack(alignment: .leading, spacing: 2) {
                                ProofLine(text: line.text, uncertain: line.confidence < 0.5, active: focused == key(line)) {
                                    focused = key(line)
                                } commit: { new in
                                    save(new, for: line)
                                }
                                if let mine = MakeProject.humanPatch(for: key(line), in: patches) {
                                    HumanMark(patch: mine) { undo(line) }
                                        .padding(.leading, 18)
                                }
                                ForEach(marks[key(line)] ?? [], id: \.key) { mark in
                                    AIMark(patch: mark) { decide(mark, $0) }
                                        .padding(.leading, 18)
                                }
                            }
                        }
                    }
                    .padding(14)
                    .id(page.page)
                }
                .onChange(of: focused) { _, line in
                    if let line, line == target {
                        target = nil
                        proxy.scrollTo(line, anchor: .center)
                    }
                }
            }
        } else {
            VStack(spacing: 8) {
                Text(page?.kind == .picture ? "這一頁當成圖片處理" : page?.kind == .blank ? "空白頁" : "這一頁還沒有辨識結果")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func key(_ l: ScanLine) -> String { l.identity }

    private func start() async {
        let p = making.project(jobID)
        guard let info = try? p.loadInfo(), let r = info.pages else { return }
        range = r
        patches = p.loadPatches()
        // 從第一個有文字的頁開始；從閱讀器打開的，跳到正在讀的那一行
        var first: Int?
        if let passage {
            zoomed = true
            locating = true
            let place = await Task.detached(priority: .userInitiated) { LineLocator.find(passage, in: p, pages: r) }.value
            locating = false
            first = place?.page
            target = place?.line
            along = place.flatMap { place in place.line.map { ($0, place.along) } }
        }
        let start = first ?? r.prefix(30).first { p.loadPage($0)?.kind == .text } ?? r.lowerBound
        pages = try? PDFPages(url: p.source)
        // 換了頁碼，.task(id:) 會去載入；沒換就自己來
        if start == pageNumber { await load(start) } else { pageNumber = start }
    }

    private func load(_ number: Int) async {
        guard let pages else { return }
        let p = making.project(jobID)
        let raw = p.loadPage(number)
        original = Dictionary((raw?.lines ?? []).map { ($0.identity, $0) }, uniquingKeysWith: { a, _ in a })
        page = raw.map { MakeProject.apply(patches, to: $0) }
        focused = nil
        if let target, original[target] != nil {
            // 等這一頁的文字先排好，才捲得到那一行
            Task { @MainActor in focused = target }
        }
        let data = await Task.detached(priority: .userInitiated) { pages.jpeg(page: number, rect: [0, 0, 1, 1], maxDimension: 2000) }.value
        guard number == pageNumber else { return }
        image = data.flatMap(NSImage.init(data:))
    }

    private func save(_ text: String, for line: ScanLine) {
        guard text != line.text, let raw = original[line.identity] else { return }
        patches = MakeProject.settingHumanText(text, for: raw, in: patches)
        if let i = page?.lines.firstIndex(where: { $0.identity == line.identity }), page?.lines[i].candidates.isEmpty == false {
            page?.lines[i].candidates[0].text = text
        }
        touched.insert(line.identity)
        saveSoon()
    }

    /// 還原：回到打字修改之前的樣子（AI 和規則改的照樣套用）
    private func undo(_ line: ScanLine) {
        guard let raw = original[line.identity] else { return }
        patches = MakeProject.removingHumanText(line.identity, in: patches)
        if let i = page?.lines.firstIndex(where: { $0.identity == line.identity }), page?.lines[i].candidates.isEmpty == false {
            page?.lines[i].candidates[0].text = Patch.apply(patches.filter { $0.lineKey == line.identity }, to: raw.text)
        }
        touched.insert(line.identity)
        focused = line.identity
        saveSoon()
    }

    private func saveSoon() {
        changed = true
        saving?.cancel()
        saving = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            if !Task.isCancelled { saveNow() }
        }
    }

    private func saveNow() {
        guard saving != nil else { return }
        saving?.cancel()
        saving = nil
        let p = making.project(jobID)
        let merged = p.loadPatches().filter { !touched.contains($0.lineKey) } + patches.filter { touched.contains($0.lineKey) }
        do { try p.savePatches(merged) } catch {
            LibraryStore.shared.alertMessage = "修改沒有存起來：\(error.localizedDescription)"
        }
    }

    // MARK: - AI 改的字

    /// 整本書裡 AI 提出的修改；自己打字改過的行、已經退回的不算
    private var aiMarks: [Patch] {
        let human = Set(patches.filter { $0.source == .human }.map(\.lineKey))
        return patches.filter { $0.isAI && $0.status != .rejected && range.contains($0.page) && !human.contains($0.lineKey) }
            .sorted { ($0.page, $0.block, $0.line, $0.charStart) < ($1.page, $1.block, $1.line, $1.charStart) }
    }

    /// 這一頁要顯示的，包括剛退回的（可以反悔）
    private func visibleMarks(_ page: ScanPage) -> [Patch] {
        let mine = patches.filter { $0.page == page.page }
        let human = Set(mine.filter { $0.source == .human }.map(\.lineKey))
        return mine.filter { $0.isAI && !human.contains($0.lineKey) }.sorted { $0.charStart < $1.charStart }
    }

    private func decide(_ mark: Patch, _ status: Patch.Status) {
        for i in patches.indices where patches[i].key == mark.key && patches[i].source != .human { patches[i].status = status }
        if let i = page?.lines.firstIndex(where: { $0.identity == mark.lineKey }), let raw = original[mark.lineKey], page?.lines[i].candidates.isEmpty == false {
            page?.lines[i].candidates[0].text = Patch.apply(patches.filter { $0.lineKey == mark.lineKey }, to: raw.text)
        }
        focused = mark.lineKey
        touched.insert(mark.lineKey)
        saveSoon()
    }

    private func nextMark(waitingOnly: Bool) {
        let list = aiMarks.filter { !waitingOnly || $0.status == .pending }
        guard !list.isEmpty else { return }
        // 從目前這一行往後找，到底了就從頭開始
        let here = focused.flatMap { original[$0] }
        let next = list.first { m in
            guard let here else { return m.page >= pageNumber }
            return (m.page, m.block, m.line) > (here.page, here.block, here.line)
        } ?? list[0]
        target = next.lineKey
        if next.page == pageNumber {
            if focused == next.lineKey { focused = nil }
            Task { @MainActor in focused = next.lineKey }
        } else {
            pageNumber = next.page
        }
    }
}

/// 這些變了，放大的書頁就要重新對準
private struct ZoomTarget: Equatable {
    var page: Int
    var line: String?
    var size: CGSize
    var width: CGFloat
}

/// 使用者自己打字改過的一行：改了什麼，可以還原
private struct HumanMark: View {
    let patch: Patch
    let undo: () -> Void

    private var what: String {
        if patch.before.isEmpty { return "加上「\(patch.after)」" }
        if patch.after.isEmpty { return "刪掉「\(patch.before)」" }
        return "「\(patch.before)」改成「\(patch.after)」"
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "pencil").foregroundStyle(Color.accentColor)
            Text("你改過：" + what).lineLimit(3)
            Spacer(minLength: 4)
            Button("還原", action: undo)
        }
        .font(.callout)
        .controlSize(.small)
        .padding(.vertical, 2)
    }
}

extension ScanLine {
    var identity: String { "\(page)-\(block)-\(line)" }
}

/// AI 對一行的一處修改：改了什麼、為什麼、要不要
private struct AIMark: View {
    let patch: Patch
    let decide: (Patch.Status) -> Void

    private var what: String {
        if patch.before.isEmpty { return "加上「\(patch.after)」" }
        if patch.after.isEmpty { return "刪掉「\(patch.before)」" }
        return "「\(patch.before)」改成「\(patch.after)」"
    }

    private var state: String {
        switch patch.status {
        case .pending: return "AI 建議："
        case .rejected: return "不改："
        case .auto, .human: return "AI 已改："
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "sparkles").foregroundStyle(patch.status == .pending ? Color.orange : patch.status == .rejected ? Color.secondary : Color.green)
            Text(state + what).lineLimit(3)
            Text(patch.reason ?? "").foregroundStyle(.secondary).lineLimit(2)
                .help(patch.model.map { "由 \($0) 提出" } ?? "")
            Spacer(minLength: 4)
            switch patch.status {
            case .pending:
                Button("採用") { decide(.human) }
                Button("不改") { decide(.rejected) }
            case .rejected:
                Button("採用") { decide(.human) }
            case .auto, .human:
                Button("還原") { decide(.rejected) }
            }
        }
        .font(.callout)
        .controlSize(.small)
        .padding(.vertical, 2)
    }
}

/// 一行文字，邊打邊存
private struct ProofLine: View {
    let text: String
    let uncertain: Bool
    let active: Bool
    let focus: () -> Void
    let commit: (String) -> Void
    @State private var draft: String
    @FocusState private var isFocused: Bool

    init(text: String, uncertain: Bool, active: Bool, focus: @escaping () -> Void, commit: @escaping (String) -> Void) {
        self.text = text
        self.uncertain = uncertain
        self.active = active
        self.focus = focus
        self.commit = commit
        _draft = State(initialValue: text)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle()
                .fill(uncertain ? Color.orange : Color.clear)
                .frame(width: 6, height: 6)
                .help(uncertain ? "電腦對這一行比較沒把握" : "")
            TextField("", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.custom("Songti TC", size: 17))
                .focused($isFocused)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(active ? Color.accentColor.opacity(0.1) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        .onChange(of: isFocused) { _, now in
            if now { focus() }
        }
        .onChange(of: text) { _, new in if new != draft { draft = new } }      // 採用或還原 AI 的修改
        .onChange(of: draft) { _, new in commit(new) }      // 邊打邊存：直接按「完成」或換頁也不會漏掉
    }
}
