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
    @StateObject private var player = AudioPlayerService()

    private var sortedSegments: [TranscriptSegment] {
        recording.segments.sorted { $0.startTime < $1.startTime }
    }

    /// 播放进度落在哪一句：最后一句 startTime <= 当前时间。
    private var currentSegmentID: UUID? {
        guard player.hasAudio else { return nil }
        return sortedSegments.last(where: { $0.startTime <= player.currentTime })?.id
    }

    private var audioExists: Bool {
        guard let url = recording.audioFileURL else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    var body: some View {
        ScrollViewReader { scrollProxy in
        ScrollView {
            VStack(spacing: 16) {
                // 播放器：边听原音频边看逐字稿（原音频保留，清理只走设置一键清理）
                playerBar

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
        .onChange(of: currentSegmentID) { _, newID in
            guard player.isPlaying, let newID else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                scrollProxy.scrollTo(newID, anchor: .center)
            }
        }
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
        .onAppear {
            // 文件还在就以文件为准，修正旧版误标的「已清理」。
            if audioExists, recording.isAudioCleaned {
                recording.isAudioCleaned = false
            }
            player.load(url: audioExists ? recording.audioFileURL : nil)
        }
        .onDisappear {
            player.stop()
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

    private var playerBar: some View {
        VStack(spacing: 10) {
            if audioExists {
                HStack(spacing: 14) {
                    Button {
                        player.toggle()
                    } label: {
                        Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 44))
                            .foregroundStyle(Color.accentColor)
                    }
                    VStack(spacing: 4) {
                        Slider(
                            value: Binding(
                                get: { min(player.currentTime, max(player.duration, 0.01)) },
                                set: { player.seek(to: $0) }
                            ),
                            in: 0...max(player.duration, 0.01)
                        )
                        HStack {
                            Text(formatTime(player.currentTime))
                            Spacer()
                            Text(formatTime(player.duration > 0 ? player.duration : recording.duration))
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                }
                if let loadError = player.loadError {
                    Text(loadError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "waveform.slash")
                        .foregroundStyle(.secondary)
                    Text(recording.isAudioCleaned ? "原音频已清理（仅保留文字）" : "原音频文件不在了（仅保留文字）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(formatTime(recording.duration))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    /// 左边竖向波形时间线（从上往下）+ 右边文字；当前播放句高亮，点句跳播。
    private var transcriptSection: some View {
        VStack(spacing: 0) {
            ForEach(Array(sortedSegments.enumerated()), id: \.element.id) { index, seg in
                let isCurrent = seg.id == currentSegmentID
                HStack(alignment: .top, spacing: 10) {
                    // 左侧竖向波形条 + 时间线
                    VStack(spacing: 0) {
                        Capsule()
                            .fill(isCurrent ? Color.accentColor : Color.accentColor.opacity(0.45))
                            .frame(width: waveformBarWidth(for: seg), height: 5)
                            .frame(width: 32, alignment: .leading)
                            .padding(.top, 6)
                        if index < sortedSegments.count - 1 {
                            Rectangle()
                                .fill(Color.secondary.opacity(0.25))
                                .frame(width: 2)
                                .frame(maxHeight: .infinity)
                                .padding(.leading, 2)
                                .frame(width: 32, alignment: .leading)
                        }
                    }
                    .frame(width: 32)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(formatTime(seg.startTime))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(isCurrent ? Color.accentColor : .blue)
                        Text(seg.text)
                            .font(.body)
                            .fontWeight(isCurrent ? .semibold : .regular)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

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
                .background(
                    isCurrent ? Color.accentColor.opacity(0.14) : Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 12)
                )
                .padding(.bottom, 10)
                .id(seg.id)
                .contentShape(Rectangle())
                .onTapGesture {
                    if audioExists {
                        player.play(from: seg.startTime)
                    }
                }
            }
        }
    }

    /// 该句中点位置的波形强度 → 左侧横条长度（竖向排列的波形）。
    private func waveformBarWidth(for seg: TranscriptSegment) -> CGFloat {
        let samples = recording.waveformSamples
        guard !samples.isEmpty, recording.duration > 0 else { return 14 }
        let mid = (seg.startTime + seg.endTime) / 2
        let idx = min(samples.count - 1, max(0, Int(mid / recording.duration * Double(samples.count))))
        return 6 + CGFloat(min(max(samples[idx], 0), 1)) * 26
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
