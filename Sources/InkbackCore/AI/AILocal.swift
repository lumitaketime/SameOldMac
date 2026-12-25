import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 本機模型：LM Studio 或 Ollama 的 OpenAI 相容 API
public final class LocalAI: AIService, @unchecked Sendable {
    /// 常見的位址：LM Studio（1234；被占用時是 1235）、Ollama（11434）
    public static let addresses = ["http://127.0.0.1:1234", "http://127.0.0.1:1235", "http://127.0.0.1:11434"]

    public let choice: AIChoice
    /// 本機一次只算一題
    public let parallel = 1
    let server: String
    private let lock = NSLock()
    private var tasks: [URLSessionTask] = []
    private var stopped = false

    public init(choice: AIChoice, server: String) {
        self.choice = choice
        self.server = server
    }

    public static func serverName(_ s: String) -> String { s.hasSuffix(":11434") ? "Ollama" : "LM Studio" }

    public func cancel() {
        lock.lock()
        stopped = true
        let list = tasks
        lock.unlock()
        list.forEach { $0.cancel() }
    }

    public func ask(_ r: AIRequest) throws -> AIReply {
        do {
            return try send(r, structured: true)
        } catch AIError.failed(_, let m) where m.contains("response_format") || m.contains("json_schema") || m.contains("grammar") {
            // 這個模型或伺服器不支援固定格式：只靠提示詞
            return try send(r, structured: false)
        }
    }

    private func send(_ r: AIRequest, structured: Bool) throws -> AIReply {
        guard let url = URL(string: server + "/v1/chat/completions") else { throw AIError.localNotRunning }
        var q = URLRequest(url: url)
        q.httpMethod = "POST"
        q.timeoutInterval = max(r.timeout, 1200)
        q.setValue("application/json", forHTTPHeaderField: "Content-Type")
        q.httpBody = try Self.body(model: choice.model, r, structured: structured)
        let (data, status, error) = perform(q)
        lock.lock(); let cancelled = stopped; lock.unlock()
        if cancelled { throw AIError.cancelled }
        if let error {
            switch (error as? URLError)?.code {
            case .timedOut: throw AIError.timedOut(.local)
            case .cannotConnectToHost, .cannotFindHost: throw AIError.localNotRunning
            default: throw AIError.network(.local)
            }
        }
        return try Self.parse(data ?? Data(), status: status, model: choice.model, hasImage: r.image != nil)
    }

    private func perform(_ q: URLRequest) -> (Data?, Int, Error?) {
        let done = DispatchSemaphore(value: 0)
        let box = Box()
        let task = URLSession.shared.dataTask(with: q) { data, response, error in
            box.value = (data, (response as? HTTPURLResponse)?.statusCode ?? 0, error)
            done.signal()
        }
        lock.lock()
        tasks.append(task)
        let cancelled = stopped
        lock.unlock()
        task.resume()
        if cancelled { task.cancel() }
        done.wait()
        lock.lock()
        tasks.removeAll { $0 === task }
        lock.unlock()
        return box.value
    }

    private final class Box: @unchecked Sendable { var value: (Data?, Int, Error?) = (nil, 0, nil) }

    static func body(model: String, _ r: AIRequest, structured: Bool) throws -> Data {
        var user: Any = r.prompt
        if let image = r.image {
            user = [["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + image.base64EncodedString()]] as [String: Any],
                    ["type": "text", "text": r.prompt]]
        }
        let system = structured ? r.system : r.system + "\n\n只輸出一個符合這個 JSON Schema 的 JSON 物件，不要其他文字：\n" + r.schema
        var b: [String: Any] = ["model": model, "temperature": 0, "stream": false,
                                "messages": [["role": "system", "content": system], ["role": "user", "content": user] as [String: Any]] as [Any]]
        if structured, let schema = AIJSON.dictionary(Data(r.schema.utf8)) {
            b["response_format"] = ["type": "json_schema", "json_schema": ["name": "answer", "strict": true, "schema": schema] as [String: Any]] as [String: Any]
        }
        return try JSONSerialization.data(withJSONObject: b, options: [.sortedKeys])
    }

    static func parse(_ data: Data, status: Int, model: String, hasImage: Bool) throws -> AIReply {
        let json = AIJSON.dictionary(data)
        guard status == 200, let json, json["error"] == nil else {
            let e = json?["error"]
            let said = (e as? [String: Any])?["message"] as? String ?? e as? String ?? String(decoding: data.prefix(300), as: UTF8.self)
            let t = said.lowercased()
            if hasImage, t.contains("image") || t.contains("vision") || t.contains("multimodal") || t.contains("mmproj") { throw AIError.cannotSee(AIModelOption.shortName(model)) }
            if t.contains("no models loaded") { throw AIError.localNoModel }
            throw AIError.failed(.local, said)
        }
        let message = ((json["choices"] as? [[String: Any]])?.first)?["message"] as? [String: Any]
        let u = json["usage"] as? [String: Any]
        let usage = AIUsage(input: (u?["prompt_tokens"] as? NSNumber)?.intValue ?? 0, output: (u?["completion_tokens"] as? NSNumber)?.intValue ?? 0)
        guard let text = message?["content"] as? String, let d = AIJSON.object(in: text) else { throw AIError.badAnswer(.local) }
        return AIReply(json: d, usage: usage, model: json["model"] as? String)
    }

    // MARK: - 找伺服器與模型

    /// 哪一個位址有回應、有哪些模型；都沒有就是 nil
    public static func find(preferred: String = "") async -> (server: String, models: [AIModelOption])? {
        var list = addresses
        var mine = preferred.trimmingCharacters(in: .whitespaces)
        while mine.hasSuffix("/") { mine.removeLast() }
        if mine.hasSuffix("/v1") { mine.removeLast(3) }
        if !mine.isEmpty { list = [mine] + list.filter { $0 != mine } }
        for base in list {
            if let m = await models(base) { return (base, m) }
        }
        return nil
    }

    private static func models(_ base: String) async -> [AIModelOption]? {
        // LM Studio 自己的清單會說明哪些模型能看圖、哪些已經載入
        if let d = await get(base + "/api/v0/models"), let list = d["data"] as? [[String: Any]] { return options(lmStudio: list) }
        guard let d = await get(base + "/v1/models") else { return nil }
        return options(ids: (d["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String })
    }

    private static func get(_ address: String) async -> [String: Any]? {
        guard let url = URL(string: address) else { return nil }
        var q = URLRequest(url: url)
        q.timeoutInterval = 1.5
        guard let (data, response) = try? await URLSession.shared.data(for: q), (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return AIJSON.dictionary(data)
    }

    /// 已經載入的排前面；去掉只做搜尋用的（embedding）模型
    static func options(lmStudio list: [[String: Any]]) -> [AIModelOption] {
        let usable = list.filter { $0["type"] as? String != "embeddings" }.compactMap { m -> (AIModelOption, Bool)? in
            guard let id = m["id"] as? String else { return nil }
            let loaded = m["state"] as? String == "loaded", sees = m["type"] as? String == "vlm"
            let note = [loaded ? "已載入" : nil, sees ? nil : "不能看圖"].compactMap { $0 }.joined(separator: "、")
            return (AIModelOption(id: id, name: AIModelOption.shortName(id), note: note, seesImages: sees), loaded)
        }
        return usable.filter(\.1).map(\.0) + usable.filter { !$0.1 }.map(\.0)
    }

    static func options(ids: [String]) -> [AIModelOption] {
        ids.filter { !$0.lowercased().contains("embed") && !$0.lowercased().contains("bge-") }.map { AIModelOption(id: $0, name: AIModelOption.shortName($0)) }
    }
}
