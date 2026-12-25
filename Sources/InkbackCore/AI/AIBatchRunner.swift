import Foundation

/// 一次的結果。error 不是 nil：做到一半停下來了，已經做好的會保留。
public struct AIBatchReport: Sendable {
    public var error: AIError?
    /// 一直答錯而跳過的數量
    public var skipped = 0
    public var done = 0
    public var total = 0

    public init() {}

    /// 沒有全部做完的原因；都做完是 nil
    public func problem(_ stage: AIStage) -> String? {
        if let error { return "\(stage.name)做到 \(done)／\(total) 頁停下來：\(error.localizedDescription)" }
        return skipped > 0 ? "\(stage.name)有 \(skipped) 頁 AI 答不好，先跳過了" : nil
    }
}

/// 一批一批問大模型：同時問幾題、答錯會重試、沒登入或用量到上限就停下來。
/// 每一批由 body 自己存檔，所以中斷之後可以接著做。
final class AIBatchRunner: @unchecked Sendable {
    let service: AIService
    /// 重試前等多久（秒）
    var retryDelays: [Double] = [2, 10]
    private let lock = NSLock()
    private var stopped = false

    init(_ service: AIService) { self.service = service }

    func cancel() {
        lock.lock(); stopped = true; lock.unlock()
        service.cancel()
    }

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }

    /// progress 回報（做好的數量、總數）。只有被停止時才丟出錯誤。
    func run<Job>(_ jobs: [Job], size: (Job) -> Int, done start: Int, total: Int, atOnce: Int? = nil,
                  _ progress: @escaping @Sendable (Int, Int) -> Void, _ body: @escaping (Job) throws -> Void) throws -> AIBatchReport {
        progress(start, total)
        let state = NSLock()
        let sizes = jobs.map(size)
        var next = 0, done = start, report = AIBatchReport(), failures = 0
        DispatchQueue.concurrentPerform(iterations: max(1, min(atOnce ?? service.parallel, jobs.count))) { _ in
            while !self.isCancelled {
                state.lock()
                guard next < jobs.count, report.error == nil else { state.unlock(); return }
                let at = next
                next += 1
                state.unlock()
                do {
                    try self.retrying { try body(jobs[at]) }
                    state.lock(); failures = 0; done += sizes[at]; let n = done; state.unlock()
                    progress(n, total)
                } catch {
                    let e = error as? AIError ?? .failed(self.service.choice.provider, error.localizedDescription)
                    state.lock()
                    failures += 1
                    // 偶爾一批答不好就跳過；連著三次，或是沒登入、用量到上限這種問題，就停下來
                    if e.isWorthRetrying, e != .network(self.service.choice.provider), failures < 3 {
                        report.skipped += sizes[at]
                    } else if report.error == nil {
                        report.error = e
                    }
                    state.unlock()
                }
            }
        }
        if isCancelled { throw MakeError.cancelled }
        report.done = done
        report.total = total
        // 全部都沒做成：不能只說「跳過」
        if report.error == nil, report.skipped > 0, done == start { report.error = .badAnswer(service.choice.provider) }
        return report
    }

    private func retrying(_ body: () throws -> Void) throws {
        for delay in retryDelays {
            do { return try body() } catch let e as AIError where e.isWorthRetrying && !isCancelled {
                let end = Date().addingTimeInterval(delay)
                while Date() < end, !isCancelled { Thread.sleep(forTimeInterval: 0.1) }
            }
        }
        try body()
    }
}
