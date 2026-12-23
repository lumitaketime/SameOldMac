import SwiftUI
import InkbackCore

/// 對照原書：左邊是原來的書頁，右邊是辨識出來的文字，可以直接改。改過的字存成修改清單，原始辨識結果不動。
struct ProofView: View {
    let jobID: String
    let title: String
    @Environment(\.dismiss) private var dismiss
    @Environment(MakingStore.self) private var making
    @State private var pageNumber = 1
    @State private var range = 1 ... 1
    @State private var page: ScanPage?
    @State private var original: [String: String] = [:]
    @State private var image: NSImage?
    @State private var focused: String?
    @State private var changed = false
    @State private var pages: PDFPages?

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
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("對照原書：《\(title)》").font(.headline).lineLimit(1)
            Spacer()
            Button { pageNumber -= 1 } label: { Image(systemName: "chevron.left") }
                .disabled(pageNumber <= range.lowerBound)
                .help("上一頁")
            Text("第 \(pageNumber) 頁／共 \(range.upperBound) 頁").font(.callout.monospacedDigit())
            Button { pageNumber += 1 } label: { Image(systemName: "chevron.right") }
                .disabled(pageNumber >= range.upperBound)
                .help("下一頁")
            Spacer()
            Button(changed ? "完成並更新書" : "完成") {
                if changed { making.resume(jobID) }
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(12)
    }

    private var picture: some View {
        GeometryReader { geo in
            if let image, let page {
                let scale = min((geo.size.width - 24) / image.size.width, (geo.size.height - 24) / image.size.height)
                let w = max(1, image.size.width * scale), h = max(1, image.size.height * scale)
                ZStack(alignment: .topLeading) {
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
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.primary.opacity(0.06))
    }

    @ViewBuilder
    private var lines: some View {
        if let page, !page.lines.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(page.lines, id: \.self.identity) { line in
                        ProofLine(text: line.text, uncertain: line.confidence < 0.5, active: focused == key(line)) {
                            focused = key(line)
                        } commit: { new in
                            save(new, for: line)
                        }
                    }
                }
                .padding(14)
                .id(page.page)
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
        pages = try? PDFPages(url: p.source)
        // 從第一個有文字的頁開始
        pageNumber = r.prefix(30).first { p.loadPage($0)?.kind == .text } ?? r.lowerBound
        await load(pageNumber)
    }

    private func load(_ number: Int) async {
        guard let pages else { return }
        let p = making.project(jobID)
        let raw = p.loadPage(number)
        original = Dictionary((raw?.lines ?? []).map { ($0.identity, $0.text) }, uniquingKeysWith: { a, _ in a })
        page = raw.map { MakeProject.apply(p.loadPatches(), to: $0) }
        focused = nil
        let data = await Task.detached(priority: .userInitiated) { pages.jpeg(page: number, rect: [0, 0, 1, 1], maxDimension: 2000) }.value
        guard number == pageNumber else { return }
        image = data.flatMap(NSImage.init(data:))
    }

    private func save(_ text: String, for line: ScanLine) {
        guard text != line.text else { return }
        var raw = line
        if let o = original[line.identity], !raw.candidates.isEmpty { raw.candidates[0].text = o }
        do {
            try making.project(jobID).setHumanText(text, for: raw)
            if let i = page?.lines.firstIndex(where: { $0.identity == line.identity }) { page?.lines[i].candidates[0].text = text }
            changed = true
        } catch {
            LibraryStore.shared.alertMessage = "修改沒有存起來：\(error.localizedDescription)"
        }
    }
}

extension ScanLine {
    var identity: String { "\(page)-\(block)-\(line)" }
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
        .onChange(of: draft) { _, new in commit(new) }      // 邊打邊存：直接按「完成」或換頁也不會漏掉
    }
}
