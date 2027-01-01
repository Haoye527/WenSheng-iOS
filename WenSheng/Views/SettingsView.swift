import SwiftUI
import SwiftData

struct SettingsView: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var modelManager: ModelDownloadManager
    @EnvironmentObject private var aiService: AIService
    @Query private var recordings: [RecordingItem]

    @State private var apiKeyInput = ""
    @State private var testStatus = ""
    @State private var cleanupStatus = ""
    @State private var showUndownloadedModels = false
    @State private var modelSearch = ""
    @State private var showAddProfileSheet = false
    @FocusState private var focusedField: String?

    private var estimatedAudioMB: Double {
        recordings.reduce(0) { sum, item in
            guard let url = item.audioFileURL,
                  let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.doubleValue
            else { return sum }
            return sum + size / 1_000_000
        }
    }

    private var activeLanguagePacks: [OfflineModelID] {
        OfflineModelID.languagePacks.filter {
            modelManager.isDownloaded($0) || modelManager.downloadingProgress[$0] != nil
        }
    }

    private var undownloadedLanguagePacks: [OfflineModelID] {
        let base = OfflineModelID.languagePacks.filter {
            !modelManager.isDownloaded($0) && modelManager.downloadingProgress[$0] == nil
        }
        let query = modelSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return base }
        return base.filter { pack in
            pack.title.localizedCaseInsensitiveContains(query)
                || pack.languages.contains {
                    $0.name.localizedCaseInsensitiveContains(query)
                        || $0.code.localizedCaseInsensitiveContains(query)
                }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                storageSection
                modelsSection
                aiProfilesSection

                // 底部留白避免悬浮 TabBar 遮挡最后一行操作
                Section {
                    EmptyView()
                }
                .listRowBackground(Color.clear)
                .frame(height: 36)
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
                if let active = aiService.selectedProfile {
                    apiKeyInput = aiService.apiKey(for: active.id)
                }
            }
            .onChange(of: aiService.selectedProfileID) { _, newID in
                apiKeyInput = newID.map { aiService.apiKey(for: $0) } ?? ""
                testStatus = ""
            }
            .sheet(isPresented: $showAddProfileSheet) {
                AddAIProfileSheet { name, provider, baseURL, model, key in
                    let created = aiService.addProfile(
                        name: name,
                        provider: provider,
                        baseURL: baseURL,
                        model: model,
                        apiKey: key
                    )
                    apiKeyInput = aiService.apiKey(for: created.id)
                    testStatus = ""
                }
            }
        }
    }

    // MARK: - 存储管理

    private var storageSection: some View {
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
            if !cleanupStatus.isEmpty {
                Text(cleanupStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 模型管理（折叠未下载模型，支持搜索与按需下载）

    @ViewBuilder
    private var modelsSection: some View {
        Section("辅助模型") {
            Toggle("使用国内镜像加速下载 (hf-mirror)", isOn: $modelManager.useMirror)
            modelRow(.vad)
            modelRow(.lid)
        }

        Section("TinyASR 语言模型") {
            if activeLanguagePacks.isEmpty {
                Text("尚未下载任何语言模型，可在下方展开选择需要的语种下载。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(activeLanguagePacks) { model in
                    modelRow(model)
                }
            }

            let totalUndownloaded = OfflineModelID.languagePacks.count - activeLanguagePacks.count
            if totalUndownloaded > 0 {
                DisclosureGroup(
                    "未下载语言模型（\(totalUndownloaded) 个，点此展开按需下载）",
                    isExpanded: $showUndownloadedModels
                ) {
                    TextField("搜索语种（如 英语、日语、粤语）", text: $modelSearch)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: "modelSearch")

                    ForEach(undownloadedLanguagePacks) { model in
                        modelRow(model)
                    }
                }
            }

            if let lastError = modelManager.lastError {
                Text(lastError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    // MARK: - AI 接口管理（切换、新增、编辑、删除）

    @ViewBuilder
    private var aiProfilesSection: some View {
        Section("AI 分析接口（点击切换，支持新增与删除）") {
            if aiService.profiles.isEmpty {
                Text("暂无 AI 接口配置，点击下方按钮添加。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(aiService.profiles) { profile in
                    let isSelected = profile.id == aiService.selectedProfile?.id
                    HStack(spacing: 10) {
                        Button {
                            aiService.selectProfile(profile)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(profile.name)
                                        .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                        .foregroundStyle(.primary)
                                    Text("\(profile.provider.rawValue) · \(profile.model)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button(role: .destructive) {
                            aiService.deleteProfile(profile)
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundStyle(.red)
                                .padding(6)
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .onDelete { indexSet in
                    for idx in indexSet {
                        aiService.deleteProfile(aiService.profiles[idx])
                    }
                }
            }

            Button {
                showAddProfileSheet = true
            } label: {
                Label("添加 AI 接口", systemImage: "plus.circle.fill")
            }
        }

        if let active = aiService.selectedProfile {
            Section("当前接口参数（\(active.name)）") {
                TextField("接口名称", text: profileBinding(\.name, for: active))
                    .focused($focusedField, equals: "profileName")

                if active.provider != .gemini {
                    TextField("Base URL", text: profileBinding(\.baseURL, for: active))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .focused($focusedField, equals: "baseURL")
                }

                TextField("模型名称", text: profileBinding(\.model, for: active))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: "modelName")

                SecureField("输入 API Key（存入 iOS Keychain）", text: $apiKeyInput)
                    .focused($focusedField, equals: "apiKey")
                    .onChange(of: apiKeyInput) { _, val in
                        aiService.setAPIKey(val, for: active.id)
                    }

                HStack {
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
                    Spacer()
                    if !apiKeyInput.isEmpty {
                        Button("清空 Key", role: .destructive) {
                            apiKeyInput = ""
                            aiService.setAPIKey("", for: active.id)
                        }
                        .font(.caption)
                    }
                }

                if !testStatus.isEmpty {
                    Text(testStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func profileBinding(_ keyPath: WritableKeyPath<AIProfile, String>, for profile: AIProfile) -> Binding<String> {
        Binding(
            get: {
                aiService.profiles.first(where: { $0.id == profile.id })?[keyPath: keyPath] ?? profile[keyPath: keyPath]
            },
            set: { newValue in
                guard var current = aiService.profiles.first(where: { $0.id == profile.id }) else { return }
                current[keyPath: keyPath] = newValue
                aiService.updateProfile(current)
            }
        )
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
                    .frame(width: 56)
                Text("\(Int(prog * 100))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button {
                    modelManager.cancelDownload(model)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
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
        var cleanedCount = 0
        var freedBytes: Double = 0
        for item in recordings where !item.isStarred && !item.isAudioCleaned && !item.segments.isEmpty {
            if let url = item.audioFileURL {
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.doubleValue ?? 0
                try? FileManager.default.removeItem(at: url)
                freedBytes += size
            }
            item.isAudioCleaned = true
            cleanedCount += 1
        }
        try? modelContext.save()
        if cleanedCount > 0 {
            cleanupStatus = "已清理 \(cleanedCount) 条已转写音频，释放 \(String(format: "%.1f", freedBytes / 1_000_000)) MB"
        } else {
            cleanupStatus = "没有可清理的已转写非标星音频"
        }
    }
}

private struct AddAIProfileSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var provider: AIProviderType = .custom
    @State private var name = ""
    @State private var baseURL = AIProviderType.custom.defaultBaseURL
    @State private var model = AIProviderType.custom.defaultModel
    @State private var apiKey = ""

    let onAdd: (_ name: String, _ provider: AIProviderType, _ baseURL: String, _ model: String, _ apiKey: String) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Picker("接口类型", selection: $provider) {
                    ForEach(AIProviderType.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .onChange(of: provider) { _, newProvider in
                    baseURL = newProvider.defaultBaseURL
                    model = newProvider.defaultModel
                }

                TextField("显示名称（如 DeepSeek / Kimi / 公司接口）", text: $name)
                if provider != .gemini {
                    TextField("Base URL", text: $baseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                }
                TextField("模型名称", text: $model)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("API Key", text: $apiKey)
            }
            .navigationTitle("添加 AI 接口")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        onAdd(name, provider, baseURL, model, apiKey)
                        dismiss()
                    }
                }
            }
        }
    }
}
