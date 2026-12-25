import AppKit
import Observation
import InkbackCore

/// 有哪些大模型可以用、新書預設用哪些
@MainActor
@Observable
final class AIStore {
    static let shared = AIStore()

    /// nil：還沒檢查完
    private(set) var states: [AIProvider: AIPrograms.State] = [:]
    private(set) var checking: Set<AIProvider> = []
    private(set) var signingIn: AIProvider?
    /// 登入沒成功時的說明
    private(set) var signInMessage: String?
    /// 「試問一句」正在等哪一家、結果
    private(set) var asking: Set<AIProvider> = []
    private(set) var answers: [AIProvider: Answer] = [:]
    var settings: AISettings {
        didSet {
            guard settings != oldValue else { return }
            AIPrograms.claudeOverride = settings.claudeModels
            save()
        }
    }

    struct Answer: Equatable {
        var text: String
        var isGood: Bool
    }
    /// 自動測試用固定的狀態，不去檢查這台電腦
    @ObservationIgnored private var isFixed = false

    private var url: URL { LibraryStore.shared.paths.settings }

    private init() {
        settings = AISettings.load(LibraryStore.shared.paths.settings)
        AIPrograms.claudeOverride = settings.claudeModels
    }

    private func save() {
        do { try settings.save(to: url) } catch { NSLog("Inkback：無法寫入 settings.json：\(error)") }
    }

    func setForTesting(_ states: [AIProvider: AIPrograms.State], answers: [AIProvider: Answer] = [:]) {
        isFixed = true
        self.states = states
        self.answers = answers
    }

    /// 這一家現在會用哪個模型：設定裡選過的優先
    func current(_ p: AIProvider) -> AIChoice {
        [settings.plan.proof, settings.plan.scan, settings.translate].compactMap { $0 }.first { $0.provider == p } ?? initial(p, needsImage: false)
    }

    /// 真的問一句最短的話，看回答的是哪一個模型
    func ask(_ p: AIProvider) {
        guard !asking.contains(p), !isFixed else { return }
        asking.insert(p)
        answers[p] = nil
        var choice = current(p)
        if choice.effort == "high" { choice.effort = "medium" }
        let server = settings.localServer
        Task {
            do {
                let service = try await AIPrograms.service(for: choice, localServer: server)
                let r = try await Task.detached(priority: .userInitiated) { try AICheck.run(service) }.value
                answers[p] = Answer(text: String(format: "剛才回答的是 %@（%.0f 秒）", r.modelName, max(1, r.seconds)), isGood: true)
            } catch {
                answers[p] = Answer(text: error.localizedDescription, isGood: false)
            }
            asking.remove(p)
        }
    }

    /// 第一個可以用的
    func firstReady(needsImage: Bool) -> AIChoice? {
        AIProvider.allCases.first { states[$0]?.isReady == true && problem(initial($0, needsImage: needsImage), needsImage: needsImage) == nil }
            .map { initial($0, needsImage: needsImage) }
    }

    /// 重新檢查每一家（同時進行）
    func refresh(_ list: [AIProvider] = AIProvider.allCases) {
        guard !isFixed else { return }
        for p in list where !checking.contains(p) {
            checking.insert(p)
            let server = settings.localServer
            Task {
                states[p] = await AIPrograms.check(p, localServer: server)
                checking.remove(p)
            }
        }
    }

    func signIn(_ p: AIProvider) {
        guard signingIn == nil, !isFixed else { return }
        signingIn = p
        signInMessage = nil
        Task {
            let s = await AIPrograms.signIn(p)
            states[p] = s
            signingIn = nil
            if !s.isReady { signInMessage = "\(p.name) 還沒登入成功。請在瀏覽器完成登入，再按一次「登入」。" }
        }
    }

    /// 不能用的原因；nil 是可以用（或還在檢查）
    func problem(_ c: AIChoice?, needsImage: Bool) -> String? {
        guard let c, let s = states[c.provider] else { return nil }
        switch s {
        case .missing:
            return c.provider == .local ? "LM Studio 或 Ollama 沒有打開" : "這台 Mac 還沒安裝 \(c.provider.programName)"
        case .signedOut:
            return "\(c.provider.name) 還沒登入"
        case .ready(let models, _):
            if c.provider == .local, models.isEmpty { return "LM Studio 或 Ollama 裡還沒有模型" }
            if needsImage, let m = models.first(where: { $0.id == c.model }), !m.seesImages { return "這個模型不能看圖片，請換一個" }
            return nil
        }
    }

    func problem(_ plan: AIPlan) -> String? { problem(plan.scan, needsImage: true) ?? problem(plan.proof, needsImage: false) }

    /// 選了某一家之後的初始選擇
    func initial(_ p: AIProvider, needsImage: Bool) -> AIChoice {
        var c = AIChoice.standard(p)
        if p == .local {
            let models = states[p]?.models ?? []
            c.model = (needsImage ? models.first(where: \.seesImages) : nil)?.id ?? models.first?.id ?? ""
        }
        return c
    }

    /// 開始之前告訴使用者：什麼內容會送到哪裡
    static func notice(_ plan: AIPlan) -> String {
        if plan.isEmpty { return "文字辨識全部在這台 Mac 上進行，不會上傳。" }
        var sent: [String] = []
        if let c = plan.scan, let company = c.provider.company { sent.append("每一頁的書頁圖片和文字會送到 \(company)（\(c.modelName)）") }
        if let c = plan.proof, let company = c.provider.company { sent.append("書的文字會送到 \(company)（\(c.modelName)）") }
        if sent.isEmpty { let names = [plan.scan, plan.proof].compactMap { $0?.modelName }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            return "\(names.joined(separator: "、")) 也在這台 Mac 上執行，不會上傳，但會花比較久。" }
        return sent.joined(separator: "，") + "，用的是你自己方案的用量。建議先做十頁，看看效果和用掉多少。"
    }
}
