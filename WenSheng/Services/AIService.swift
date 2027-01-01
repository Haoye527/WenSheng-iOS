import Foundation

@MainActor
final class AIService: ObservableObject {
    @Published var selectedProvider: AIProviderType {
        didSet { UserDefaults.standard.set(selectedProvider.rawValue, forKey: "ai_provider") }
    }
    @Published var openaiModel: String {
        didSet { UserDefaults.standard.set(openaiModel, forKey: "openai_model") }
    }
    @Published var geminiModel: String {
        didSet { UserDefaults.standard.set(geminiModel, forKey: "gemini_model") }
    }
    @Published var customBaseURL: String {
        didSet { UserDefaults.standard.set(customBaseURL, forKey: "custom_base_url") }
    }
    @Published var customModel: String {
        didSet { UserDefaults.standard.set(customModel, forKey: "custom_model") }
    }

    init() {
        let saved = UserDefaults.standard.string(forKey: "ai_provider") ?? AIProviderType.openai.rawValue
        self.selectedProvider = AIProviderType(rawValue: saved) ?? .openai
        self.openaiModel = UserDefaults.standard.string(forKey: "openai_model") ?? "gpt-4o-mini"
        self.geminiModel = UserDefaults.standard.string(forKey: "gemini_model") ?? "gemini-2.5-flash"
        self.customBaseURL = UserDefaults.standard.string(forKey: "custom_base_url") ?? "https://api.deepseek.com/v1"
        self.customModel = UserDefaults.standard.string(forKey: "custom_model") ?? "deepseek-chat"
    }

    func apiKey(for provider: AIProviderType) -> String {
        KeychainHelper.read(for: provider.rawValue)
    }

    func setAPIKey(_ key: String, for provider: AIProviderType) {
        KeychainHelper.save(key, for: provider.rawValue)
    }

    func analyze(transcript: String, template: AnalysisTemplate) async throws -> String {
        try await sendPrompt(system: template.systemPrompt, user: transcript)
    }

    func askQuestion(_ question: String, context: String) async throws -> String {
        let system = "你是用户的个人记忆库助手「闻声 AI」。请仅基于提供的历史录音记录回答问题，并在结论后标注引用的录音标题与时间点。"
        return try await sendPrompt(system: system, user: "【历史记录】\n\(context)\n\n【问题】\n\(question)")
    }

    func sendPrompt(system: String, user: String) async throws -> String {
        let key = apiKey(for: selectedProvider)
        guard !key.isEmpty else {
            throw NSError(domain: "AIService", code: 401, userInfo: [NSLocalizedDescriptionKey: "请先在设置中配置 \(selectedProvider.rawValue) API Key"])
        }

        switch selectedProvider {
        case .openai:
            return try await callOpenAICompatible(
                baseURL: "https://api.openai.com/v1",
                apiKey: key,
                model: openaiModel,
                system: system,
                user: user
            )
        case .custom:
            return try await callOpenAICompatible(
                baseURL: customBaseURL,
                apiKey: key,
                model: customModel,
                system: system,
                user: user
            )
        case .gemini:
            return try await callGeminiNative(apiKey: key, model: geminiModel, system: system, user: user)
        }
    }

    private func callOpenAICompatible(baseURL: String, apiKey: String, model: String, system: String, user: String) async throws -> String {
        let url = try Self.chatCompletionsURL(from: baseURL)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw NSError(domain: "AIService", code: 401, userInfo: [NSLocalizedDescriptionKey: "API Key 为空，请在设置里填好 Key 再测试"])
        }
        guard !trimmedModel.isEmpty else {
            throw NSError(domain: "AIService", code: 400, userInfo: [NSLocalizedDescriptionKey: "模型名称为空，请填模型名（如 deepseek-chat）"])
        }
        var req = URLRequest(url: url, timeoutInterval: 60)
        req.httpMethod = "POST"
        req.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let payload: [String: Any] = [
            "model": trimmedModel,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user]
            ],
            "stream": false
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]

        if let choices = json?["choices"] as? [[String: Any]],
           let msg = choices.first?["message"] as? [String: Any] {
            if let content = msg["content"] as? String, !content.isEmpty {
                return content
            }
            // 有些兼容接口把 content 返回成 parts 数组。
            if let parts = msg["content"] as? [[String: Any]] {
                let text = parts.compactMap { $0["text"] as? String }.joined()
                if !text.isEmpty { return text }
            }
            if let reasoning = msg["reasoning_content"] as? String, !reasoning.isEmpty {
                return reasoning
            }
        }
        throw Self.httpError(status: status, data: data, json: json)
    }

    /// Base URL 归一化：去空格/尾斜杠；填了完整 /chat/completions 就不重复拼；
    /// 没写 https:// 自动补。DeepSeek 填 https://api.deepseek.com/v1 即可。
    static func chatCompletionsURL(from baseURL: String) throws -> URL {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard !base.isEmpty else {
            throw NSError(domain: "AIService", code: 400, userInfo: [NSLocalizedDescriptionKey: "Base URL 为空，请填接口地址（如 https://api.deepseek.com/v1）"])
        }
        if !base.lowercased().hasPrefix("http://"), !base.lowercased().hasPrefix("https://") {
            base = "https://" + base
        }
        let full = base.lowercased().hasSuffix("/chat/completions") ? base : base + "/chat/completions"
        guard let url = URL(string: full), url.host != nil else {
            throw NSError(domain: "AIService", code: 400, userInfo: [NSLocalizedDescriptionKey: "Base URL 格式不对：\(baseURL)"])
        }
        return url
    }

    /// 把真实失败原因带出来：状态码 + 接口 error.message，没有就带返回片段。
    static func httpError(status: Int, data: Data, json: [String: Any]?) -> NSError {
        var detail = ""
        if let err = json?["error"] as? [String: Any], let msg = err["message"] as? String {
            detail = msg
        } else if let msg = json?["message"] as? String {
            detail = msg
        } else {
            detail = String(data: data.prefix(300), encoding: .utf8) ?? ""
        }
        let hint: String
        switch status {
        case 401, 403: hint = "（多半是 API Key 不对或没填）"
        case 404: hint = "（多半是 Base URL 或模型名不对）"
        case 402: hint = "（多半是账户余额不足）"
        case 429: hint = "（请求太频繁或额度受限）"
        default: hint = ""
        }
        let text = status > 0
            ? "接口返回 HTTP \(status)\(hint)：\(detail.isEmpty ? "无返回内容" : detail)"
            : "接口返回无法解析：\(detail.isEmpty ? "无返回内容" : detail)"
        return NSError(domain: "AIService", code: status, userInfo: [NSLocalizedDescriptionKey: text])
    }

    private func callGeminiNative(apiKey: String, model: String, system: String, user: String) async throws -> String {
        let urlStr = "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent?key=\(apiKey)"
        guard let url = URL(string: urlStr) else { throw URLError(.badURL) }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let payload: [String: Any] = [
            "system_instruction": ["parts": [["text": system]]],
            "contents": [["parts": [["text": user]]]]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
           let candidates = json["candidates"] as? [[String: Any]],
           let content = candidates.first?["content"] as? [String: Any],
           let parts = content["parts"] as? [[String: Any]],
           let text = parts.first?["text"] as? String {
            return text
        }
        throw Self.httpError(status: status, data: data, json: try? JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
