import SwiftUI
import SwiftData

struct InsightsView: View {
    @EnvironmentObject private var aiService: AIService
    @Query(sort: \RecordingItem.createdAt, order: .reverse) private var recordings: [RecordingItem]

    @State private var scope = 0 // 0: 今天, 1: 近 7 天, 2: 仅看标星
    @State private var question = ""
    @State private var answer = ""
    @State private var isLoading = false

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
            VStack(spacing: 14) {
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
                        }
                    }
                    .padding(.horizontal)
                }

                ScrollView {
                    if isLoading {
                        ProgressView("正在检索 \(scopedRecordings.count) 条录音并生成洞察...")
                            .padding(.top, 40)
                    } else if !answer.isEmpty {
                        Text(answer)
                            .font(.body)
                            .textSelection(.enabled)
                            .padding()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                            .padding(.horizontal)
                    } else {
                        ContentUnavailableView(
                            "向你的语音记忆库提问",
                            systemImage: "sparkles",
                            description: Text("当前范围包含 \(scopedRecordings.count) 条录音记录")
                        )
                    }
                }

                HStack(spacing: 8) {
                    TextField("问问闻声 AI...", text: $question)
                        .textFieldStyle(.roundedBorder)
                    Button {
                        askAI()
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                    }
                    .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty || isLoading)
                }
                .padding()
            }
            .navigationTitle("洞察")
        }
    }

    private func askAI() {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isLoading = true
        let context = scopedRecordings.map { "【\($0.title)】\n\($0.fullTranscript)" }.joined(separator: "\n\n")
        Task {
            do {
                answer = try await aiService.askQuestion(q, context: context.isEmpty ? "暂无录音内容" : context)
            } catch {
                answer = "请求失败：\(error.localizedDescription)"
            }
            isLoading = false
        }
    }
}
