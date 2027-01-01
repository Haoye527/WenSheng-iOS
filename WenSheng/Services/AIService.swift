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
        let trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(trimmed)/chat/completions") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let payload: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user]
            ]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, _) = try await URLSession.shared.data(for: req)
        if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
           let choices = json["choices"] as? [[String: Any]],
           let msg = choices.first?["message"] as? [String: Any],
           let content = msg["content"] as? String {
            return content
        }
        throw NSError(domain: "AIService", code: -2, userInfo: [NSLocalizedDescriptionKey: "接口返回格式异常"])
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

        let (data, _) = try await URLSession.shared.data(for: req)
        if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
           let candidates = json["candidates"] as? [[String: Any]],
           let content = candidates.first?["content"] as? [String: Any],
           let parts = content["parts"] as? [[String: Any]],
           let text = parts.first?["text"] as? String {
            return text
        }
        throw NSError(domain: "AIService", code: -3, userInfo: [NSLocalizedDescriptionKey: "Gemini 接口返回格式异常"])
    }
}
