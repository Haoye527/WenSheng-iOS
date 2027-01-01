import SwiftUI
import SwiftData

struct InsightsView: View {
    private struct InsightMessage: Identifiable, Equatable {
        enum Role: Equatable {
            case user
            case assistant
        }
        let id = UUID()
        let role: Role
        var content: String
    }

    @EnvironmentObject private var aiService: AIService
    @Query(sort: \RecordingItem.createdAt, order: .reverse) private var recordings: [RecordingItem]

    @State private var scope = 0 // 0: 今天, 1: 近 7 天, 2: 仅看标星
    @State private var question = ""
    @State private var messages: [InsightMessage] = []
    @State private var isLoading = false
    @State private var activeTask: Task<Void, Never>?

    private let quickPrompts = [
        "总结今天的核心结论与高频词",
        "提取本周所有未完成的承诺与待办",
        "整理最近标星录音中的关键决策"
    ]

    private var scopedRecordings: [RecordingItem] {
        let now = Date()
        switch scope {
        case 0:
            return recordings.filter { Calendar.current.isDateInToday($0.createdAt) }
        case 1:
            let weekAgo = Calendar.current.date(byAdding: .day, value: -7, to: now) ?? now
            return recordings.filter { $0.createdAt >= weekAgo }
        default:
            return recordings.filter { $0.isStarred }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Picker("范围", selection: $scope) {
                    Text("今天").tag(0)
                    Text("近 7 天").tag(1)
                    Text("仅看标星").tag(2)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(quickPrompts, id: \.self) { chip in
                            Button(chip) {
                                question = chip
                                askAI()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isLoading)
                        }
                    }
                    .padding(.horizontal)
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        if messages.isEmpty {
                            ContentUnavailableView(
                                "向你的语音记忆库提问",
                                systemImage: "sparkles",
                                description: Text("当前范围包含 \(scopedRecordings.count) 条录音记录，支持连续追问")
                            )
                            .padding(.top, 36)
                        } else {
                            LazyVStack(alignment: .leading, spacing: 12) {
                                ForEach(messages) { msg in
                                    messageBubble(msg)
                                }
                                Color.clear.frame(height: 1).id("insights_bottom")
                            }
                            .padding(.horizontal)
                        }
                    }
                    .onChange(of: messages) { _, _ in
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo("insights_bottom", anchor: .bottom)
                        }
                    }
                }

                HStack(spacing: 8) {
                    TextField("问问闻声 AI（支持多轮追问）...", text: $question)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.send)
                        .onSubmit {
                            if !isLoading { askAI() }
                        }

                    if isLoading {
                        Button {
                            activeTask?.cancel()
                            activeTask = nil
                            isLoading = false
                        } label: {
                            Image(systemName: "stop.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.red)
                        }
                    } else {
                        Button {
                            askAI()
                        } label: {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.title2)
                        }
                        .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 72)
            }
            .navigationTitle("洞察")
            .toolbar {
                if !messages.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("清空") {
                            activeTask?.cancel()
                            activeTask = nil
                            isLoading = false
                            messages = []
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func messageBubble(_ msg: InsightMessage) -> some View {
        HStack {
            if msg.role == .user { Spacer(minLength: 36) }
            VStack(alignment: .leading, spacing: 4) {
                if msg.role == .assistant && msg.content.isEmpty && isLoading {
                    ProgressView("正在思考...")
                        .controlSize(.small)
                } else if msg.role == .assistant {
                    Text.markdown(msg.content)
                        .font(.body)
                        .textSelection(.enabled)
                } else {
                    Text(msg.content)
                        .font(.body)
                }
            }
            .padding(12)
            .background(
                msg.role == .user ? Color.accentColor.opacity(0.16) : Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 14)
            )
            if msg.role == .assistant { Spacer(minLength: 16) }
        }
    }

    private func buildBoundedContext(maxCharacters: Int = 32_000) -> String {
        var chunks: [String] = []
        var total = 0
        for item in scopedRecordings where !item.segments.isEmpty {
            let block = "【\(item.title)】\n\(item.fullTranscript)"
            if total + block.count > maxCharacters {
                let remaining = maxCharacters - total
                if remaining > 200 {
                    chunks.append(String(block.prefix(remaining)) + "\n...(后续内容因长度限制截断)")
                }
                break
            }
            chunks.append(block)
            total += block.count + 2
        }
        return chunks.joined(separator: "\n\n")
    }

    private func askAI() {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }

        let context = buildBoundedContext()
        guard !context.isEmpty else {
            messages.append(InsightMessage(role: .user, content: q))
            messages.append(InsightMessage(role: .assistant, content: "当前筛选范围内没有已转写的录音记录。"))
            question = ""
            return
        }

        let priorHistory = messages.map { (role: $0.role == .user ? "user" : "assistant", content: $0.content) }
        messages.append(InsightMessage(role: .user, content: q))
        let assistantMsg = InsightMessage(role: .assistant, content: "")
        let assistantID = assistantMsg.id
        messages.append(assistantMsg)
        question = ""
        isLoading = true

        activeTask = Task {
            do {
                let final = try await aiService.streamAskQuestion(
                    q,
                    history: priorHistory,
                    context: context
                ) { delta in
                    if let idx = messages.firstIndex(where: { $0.id == assistantID }) {
                        messages[idx].content += delta
                    }
                }
                if let idx = messages.firstIndex(where: { $0.id == assistantID }),
                   messages[idx].content.isEmpty {
                    messages[idx].content = final
                }
            } catch is CancellationError {
                if let idx = messages.firstIndex(where: { $0.id == assistantID }),
                   messages[idx].content.isEmpty {
                    messages[idx].content = "（已停止生成）"
                }
            } catch {
                if let idx = messages.firstIndex(where: { $0.id == assistantID }) {
                    messages[idx].content = "请求失败：\(error.localizedDescription)"
                }
            }
            isLoading = false
            activeTask = nil
        }
    }
}
