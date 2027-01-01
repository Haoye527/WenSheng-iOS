import SwiftUI
import AVFoundation

struct RecordingDetailView: View {
    @Bindable var recording: RecordingItem
    @EnvironmentObject private var aiService: AIService

    @State private var selectedSection = 0
    @State private var selectedTemplate: AnalysisTemplate = .meeting
    @State private var isAnalyzing = false
    @State private var aiError: String?
    @State private var editingSegment: TranscriptSegment?
    @State private var editBuffer = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                // v2.0 VAD Waveform Scrubber with bookmark dots
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(recording.isAudioCleaned ? "原音频已清理（仅保留文字）" : "VAD 声波缩略轴")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(formatTime(recording.duration))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            HStack(spacing: 2) {
                                let bars = recording.waveformSamples.isEmpty ? Array(repeating: Float(0.35), count: 40) : Array(recording.waveformSamples.prefix(40))
                                ForEach(Array(bars.enumerated()), id: \.offset) { _, level in
                                    Capsule()
                                        .fill(Color.accentColor.opacity(0.6))
                                        .frame(maxWidth: .infinity)
                                        .frame(height: max(6, CGFloat(level) * 36))
                                }
                            }
                            ForEach(recording.bookmarks) { mark in
                                let ratio = recording.duration > 0 ? min(max(mark.timestamp / recording.duration, 0), 1) : 0
                                Circle()
                                    .fill(.yellow)
                                    .frame(width: 8, height: 8)
                                    .offset(x: geo.size.width * ratio)
                            }
                        }
                    }
                    .frame(height: 40)
                }
                .padding()
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))

                if recording.transcriptEdited {
                    HStack {
                        Text("逐字稿已修订，建议重新生成 AI 摘要")
                            .font(.caption)
                        Spacer()
                        Button("重新分析") { runAIAnalysis() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                    }
                    .padding(12)
                    .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                }

                Picker("视图", selection: $selectedSection) {
                    Text("AI 摘要").tag(0)
                    Text("逐字稿").tag(1)
                    Text("待办").tag(2)
                }
                .pickerStyle(.segmented)

                if selectedSection == 0 {
                    aiSummarySection
                } else if selectedSection == 1 {
                    transcriptSection
                } else {
                    todoSection
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(recording.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    recording.isStarred.toggle()
                } label: {
                    Image(systemName: recording.isStarred ? "star.fill" : "star")
                        .foregroundStyle(recording.isStarred ? .yellow : .secondary)
                }
            }
        }
        .alert("编辑逐字稿", isPresented: .constant(editingSegment != nil)) {
            TextField("修正文字", text: $editBuffer)
            Button("保存") {
                editingSegment?.text = editBuffer
                recording.transcriptEdited = true
                editingSegment = nil
            }
            Button("取消", role: .cancel) { editingSegment = nil }
        }
    }

    private var aiSummarySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                ForEach(AnalysisTemplate.allCases) { tpl in
                    Button(tpl.rawValue) {
                        selectedTemplate = tpl
                    }
                    .buttonStyle(.bordered)
                    .tint(selectedTemplate == tpl ? .blue : .secondary)
                    .controlSize(.small)
                }
                Spacer()
            }

            if let record = recording.analyses.first(where: { $0.templateRaw == selectedTemplate.rawValue }) {
                Text(record.contentMarkdown)
                    .font(.body)
                    .textSelection(.enabled)
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))

                HStack {
                    Button {
                        UIPasteboard.general.string = record.contentMarkdown
                    } label: {
                        Label("复制 Markdown", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                    Button("重新生成") { runAIAnalysis() }
                        .buttonStyle(.bordered)
                }
            } else {
                VStack(spacing: 12) {
                    if isAnalyzing {
                        ProgressView("正在调用 \(aiService.selectedProvider.rawValue) 分析...")
                    } else {
                        Button("使用 \(aiService.selectedProvider.rawValue) 生成「\(selectedTemplate.rawValue)」") {
                            runAIAnalysis()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    if let aiError {
                        Text(aiError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private var transcriptSection: some View {
        VStack(spacing: 10) {
            ForEach(recording.segments.sorted { $0.startTime < $1.startTime }) { seg in
                HStack(alignment: .top, spacing: 10) {
                    Text(formatTime(seg.startTime))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.blue)
                        .frame(width: 44, alignment: .leading)
                    Text(seg.text)
                        .font(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        editBuffer = seg.text
                        editingSegment = seg
                    } label: {
                        Image(systemName: "pencil")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private var todoSection: some View {
        VStack(spacing: 10) {
            if recording.todos.isEmpty {
                Text("暂无待办事项，可在 AI 摘要中选择「待办清单」自动提取。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding()
            } else {
                ForEach(recording.todos) { todo in
                    HStack {
                        Button {
                            todo.isCompleted.toggle()
                        } label: {
                            Image(systemName: todo.isCompleted ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(todo.isCompleted ? .green : .secondary)
                        }
                        Text(todo.title)
                            .strikethrough(todo.isCompleted)
                        Spacer()
                    }
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }

    private func runAIAnalysis() {
        isAnalyzing = true
        aiError = nil
        Task {
            do {
                let result = try await aiService.analyze(transcript: recording.fullTranscript, template: selectedTemplate)
                recording.analyses.removeAll { $0.templateRaw == selectedTemplate.rawValue }
                recording.analyses.append(AIAnalysisRecord(template: selectedTemplate, contentMarkdown: result))
                recording.transcriptEdited = false
            } catch {
                aiError = error.localizedDescription
            }
            isAnalyzing = false
        }
    }
}
