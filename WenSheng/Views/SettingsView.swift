import SwiftUI
import SwiftData

struct SettingsView: View {
    @EnvironmentObject private var modelManager: ModelDownloadManager
    @EnvironmentObject private var aiService: AIService
    @Query private var recordings: [RecordingItem]

    @State private var apiKeyInput = ""
    @State private var testStatus = ""
    @FocusState private var focusedField: String?

    private var estimatedAudioMB: Double {
        recordings.reduce(0) { sum, item in
            guard let url = item.audioFileURL,
                  let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.doubleValue
            else { return sum }
            return sum + size / 1_000_000
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                // v2.0 Segmented color storage bar
                Section("存储空间管理") {
                    let modelMB = modelManager.totalModelSizeMB()
                    let audioMB = estimatedAudioMB
                    let total = max(modelMB + audioMB, 1)

                    VStack(alignment: .leading, spacing: 8) {
                        GeometryReader { geo in
                            HStack(spacing: 2) {
                                Rectangle()
                                    .fill(.blue)
                                    .frame(width: geo.size.width * (modelMB / total))
                                Rectangle()
                                    .fill(.orange)
                                    .frame(width: geo.size.width * (audioMB / total))
                            }
                            .clipShape(Capsule())
                        }
                        .frame(height: 10)

                        HStack {
                            Label("离线模型 \(String(format: "%.1f", modelMB)) MB", systemImage: "circle.fill")
                                .foregroundStyle(.blue)
                            Spacer()
                            Label("原始音频 \(String(format: "%.1f", audioMB)) MB", systemImage: "circle.fill")
                                .foregroundStyle(.orange)
                        }
                        .font(.caption)
                    }

                    Button("一键清理已转写原音频（保留文字与标星）", role: .destructive) {
                        cleanNonStarredAudio()
                    }
                }

                Section("辅助模型") {
                    modelRow(.vad)
                    modelRow(.lid)
                }

                Section("TinyASR 语言模型（38 个包，自己选自己下载）") {
                    ForEach(OfflineModelID.languagePacks) { model in
                        modelRow(model)
                    }
                    if let lastError = modelManager.lastError {
                        Text(lastError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                Section("AI 分析接口 (BYOK)") {
                    Picker("服务商", selection: $aiService.selectedProvider) {
                        ForEach(AIProviderType.allCases) { provider in
                            Text(provider.rawValue).tag(provider)
                        }
                    }
                    .onChange(of: aiService.selectedProvider) { _, newVal in
                        apiKeyInput = aiService.apiKey(for: newVal)
                    }

                    if aiService.selectedProvider == .openai {
                        TextField("模型名称", text: $aiService.openaiModel)
                        .focused($focusedField, equals: "openaiModel")
                        .submitLabel(.done)
                        .onSubmit { focusedField = nil }
                    } else if aiService.selectedProvider == .gemini {
                        TextField("Gemini 模型", text: $aiService.geminiModel)
                        .focused($focusedField, equals: "geminiModel")
                        .submitLabel(.done)
                        .onSubmit { focusedField = nil }
                    } else {
                        TextField("Base URL", text: $aiService.customBaseURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .focused($focusedField, equals: "baseURL")
                            .submitLabel(.done)
                            .onSubmit { focusedField = nil }
                        TextField("模型名称", text: $aiService.customModel)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focusedField, equals: "customModel")
                            .submitLabel(.done)
                            .onSubmit { focusedField = nil }
                    }

                    SecureField("输入 API Key（存入 iOS Keychain）", text: $apiKeyInput)
                        .focused($focusedField, equals: "apiKey")
                        .submitLabel(.done)
                        .onSubmit { focusedField = nil }
                        .onChange(of: apiKeyInput) { _, val in
                            aiService.setAPIKey(val, for: aiService.selectedProvider)
                        }

                    Button("测试接口连通性") {
                        testStatus = "正在测试..."
                        Task {
                            do {
                                _ = try await aiService.sendPrompt(system: "Reply OK", user: "Ping")
                                testStatus = "✅ 连接成功"
                            } catch {
                                testStatus = "❌ \(error.localizedDescription)"
                            }
                        }
                    }
                    if !testStatus.isEmpty {
                        Text(testStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { focusedField = nil }
                }
            }
            .navigationTitle("设置")
            .onAppear {
                apiKeyInput = aiService.apiKey(for: aiService.selectedProvider)
            }
        }
    }

    @ViewBuilder
    private func modelRow(_ model: OfflineModelID) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title)
                    .font(.subheadline)
                Text(model.languages.isEmpty
                     ? "\(String(format: "%.1f", model.sizeMB)) MB"
                     : "\(model.languages.map { $0.name }.joined(separator: "、")) · \(String(format: "%.1f", model.sizeMB)) MB")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if modelManager.isDownloaded(model) {
                Text("已下载")
                    .font(.caption)
                    .foregroundStyle(.green)
                Button(role: .destructive) {
                    modelManager.delete(model)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else if let prog = modelManager.downloadingProgress[model] {
                ProgressView(value: prog)
                    .frame(width: 64)
                Text("\(Int(prog * 100))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else {
                Button("下载") {
                    Task { await modelManager.download(model) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
    }

    private func cleanNonStarredAudio() {
        for item in recordings where !item.isStarred && !item.isAudioCleaned {
            if let url = item.audioFileURL {
                try? FileManager.default.removeItem(at: url)
            }
            item.isAudioCleaned = true
        }
    }
}
