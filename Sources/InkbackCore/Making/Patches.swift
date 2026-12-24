import Foundation

/// 對辨識結果的一處修改（SPEC 第 8 節）。原始辨識結果永遠不改，輸出時才套用。
public struct Patch: Codable, Equatable, Identifiable, Sendable {
    public enum Source: String, Codable, Sendable { case candidate, model, vlm, human, rule }
    public enum Status: String, Codable, Sendable { case auto, pending, rejected, human }

    public var id: String
    public var page: Int
    public var block: Int
    public var line: Int
    /// 在這一行原始文字裡的位置（以字計算，不含 charEnd）
    public var charStart: Int
    public var charEnd: Int
    public var before: String
    public var after: String
    public var source: Source
    public var model: String?
    public var reason: String?
    public var status: Status

    enum CodingKeys: String, CodingKey {
        case id, page, block, line, before, after, source, model, reason, status
        case charStart = "char_start", charEnd = "char_end"
    }

    public var applies: Bool { status == .auto || status == .human }

    /// 使用者把一行改成 text：只記下真正不同的那一段。沒有不同就回傳 nil。
    public static func human(_ l: ScanLine, text: String) -> Patch? {
        let old = Array(l.text), new = Array(text)
        guard old != new else { return nil }
        var a = 0
        while a < old.count, a < new.count, old[a] == new[a] { a += 1 }
        var b = 0
        while b < old.count - a, b < new.count - a, old[old.count - 1 - b] == new[new.count - 1 - b] { b += 1 }
        return Patch(id: String(format: "p%03d-b%d-l%d-human", l.page, l.block, l.line), page: l.page, block: l.block, line: l.line,
                     charStart: a, charEnd: old.count - b, before: String(old[a ..< old.count - b]), after: String(new[a ..< new.count - b]),
                     source: .human, model: nil, reason: nil, status: .human)
    }

    /// 同一個地方有好幾個修改時，誰優先：人工 > 使用者採用的 > 看圖 > 看文字 > 規則
    var priority: Int {
        if source == .human { return 5 }
        if status == .human { return 4 }
        switch source {
        case .vlm: return 3
        case .model: return 2
        case .candidate: return 1
        default: return 0
        }
    }

    /// 同一處、同樣改法的修改（不管是誰提出的）
    public var key: String { "\(page)-\(block)-\(line)-\(charStart)-\(before)-\(after)" }
    /// 哪一行
    public var lineKey: String { "\(page)-\(block)-\(line)" }
    public var isAI: Bool { source == .vlm || source == .model }

    private func overlaps(_ o: Patch) -> Bool {
        if charStart == o.charStart, charEnd == o.charEnd { return true }
        return max(charStart, o.charStart) < min(charEnd, o.charEnd)
            || charStart == charEnd && charStart > o.charStart && charStart < o.charEnd
            || o.charStart == o.charEnd && o.charStart > charStart && o.charStart < charEnd
    }

    /// 真正會套用的修改，由前到後。位置和原文對不上的略過；重疊的只留優先的那一個。
    public static func effective(_ patches: [Patch], on text: String) -> [Patch] {
        let original = Array(text)
        var chosen: [Patch] = []
        for p in patches.filter(\.applies).sorted(by: { ($0.priority, $0.charEnd) > ($1.priority, $1.charEnd) }) {
            guard p.charStart >= 0, p.charStart <= p.charEnd, p.charEnd <= original.count,
                  String(original[p.charStart ..< p.charEnd]) == p.before, !chosen.contains(where: p.overlaps) else { continue }
            chosen.append(p)
        }
        return chosen.sorted { ($0.charStart, $0.charEnd) < ($1.charStart, $1.charEnd) }
    }

    /// 套用到一行文字
    public static func apply(_ patches: [Patch], to text: String) -> String { String(applied(patches, to: text).map(\.character)) }

    /// 套用後的每個字，以及它在原文裡的位置；被改過的字沒有位置
    static func applied(_ patches: [Patch], to text: String) -> [(character: Character, origin: Int?)] {
        var out: [(character: Character, origin: Int?)] = []
        var i = 0
        let original = Array(text)
        for p in effective(patches, on: text) {
            while i < p.charStart { out.append((original[i], i)); i += 1 }
            out += p.after.map { ($0, nil) }
            i = max(i, p.charEnd)
        }
        while i < original.count { out.append((original[i], i)); i += 1 }
        return out
    }
}

extension MakeProject {
    public var patches: URL { root.appendingPathComponent("review/patches.jsonl") }

    public func loadPatches() -> [Patch] {
        guard let text = try? String(contentsOf: patches, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { try? JSONDecoder().decode(Patch.self, from: Data($0.utf8)) }
    }

    public func savePatches(_ list: [Patch]) throws {
        try FileManager.default.createDirectory(at: patches.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let lines = try list.map { String(decoding: try e.encode($0), as: UTF8.self) }
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: patches, options: .atomic)
    }

    /// 使用者改好的一行；改回原樣就移除修改
    public static func settingHumanText(_ text: String, for line: ScanLine, in list: [Patch]) -> [Patch] {
        let k = "\(line.page)-\(line.block)-\(line.line)"
        var all = list.filter { !($0.source == .human && $0.lineKey == k) }
        if let p = Patch.human(line, text: text) {
            all.append(p)
        } else {
            // 改回和辨識結果一樣：這一行的自動修改都退回
            for i in all.indices where all[i].lineKey == k { all[i].status = .rejected }
        }
        return all
    }

    /// 使用者在這一行打字改過的地方；沒有改過是 nil
    public static func humanPatch(for lineKey: String, in list: [Patch]) -> Patch? {
        list.first { $0.source == .human && $0.lineKey == lineKey }
    }

    /// 還原：拿掉使用者在這一行打字改的，回到改之前（自動修改照樣套用）
    public static func removingHumanText(_ lineKey: String, in list: [Patch]) -> [Patch] {
        list.filter { !($0.source == .human && $0.lineKey == lineKey) }
    }

    public func setHumanText(_ text: String, for line: ScanLine) throws {
        try savePatches(Self.settingHumanText(text, for: line, in: loadPatches()))
    }

    /// 套用修改後的一頁
    public static func apply(_ patches: [Patch], to page: ScanPage) -> ScanPage {
        let mine = Dictionary(grouping: patches.filter { $0.page == page.page }) { "\($0.block)-\($0.line)" }
        guard !mine.isEmpty else { return page }
        var out = page
        for i in out.lines.indices {
            guard let list = mine["\(out.lines[i].block)-\(out.lines[i].line)"], !out.lines[i].candidates.isEmpty else { continue }
            // 人工改過的一行以人工為準
            let human = list.filter { $0.source == .human }
            out.lines[i].candidates[0].text = Patch.apply(human.isEmpty ? list : human, to: out.lines[i].text)
        }
        return out
    }
}
