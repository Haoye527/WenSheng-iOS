import SwiftUI
import AVFoundation
import EventKit

struct RecordingDetailView: View {
    @Bindable var recording: RecordingItem
    @EnvironmentObject private var aiService: AIService
    @EnvironmentObject private var modelManager: ModelDownloadManager
    @EnvironmentObject private var queueManager: TranscriptionQueueManager

    @State private var selectedSection = 1
    @State private var selectedTemplate: AnalysisTemplate = .meeting
    @State private var isAnalyzing = false
    @State private var streamingMarkdown = ""
    @State private var analysisTask: Task<Void, Never>?
    @State private var aiError: String?
    @State private var editingSegment: TranscriptSegment?
    @State private var editBuffer = ""
    @State private var scrubPreviewTime: TimeInterval?

    @State private var showRenameAlert = false
    @State private var renameBuffer = ""
    @State private var showAddTodoAlert = false
    @State private var newTodoTitle = ""
    @State private var remindersStatus: String?
    @State private var isSyncingReminders = false

    @StateObject private var player = AudioPlayerService()

    private var sortedSegments: [TranscriptSegment] {
        recording.segments.sorted { $0.startTime < $1.startTime }
    }

    private var sortedBookmarks: [BookmarkMarker] {
        recording.bookmarks.sorted { $0.timestamp < $1.timestamp }
    }

    private var effectiveDuration: TimeInterval {
        max(player.duration > 0 ? player.duration : recording.duration, 0.01)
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

    private var exportMarkdownText: String {
        var parts = ["# \(recording.title)", ""]
        if !recording.analyses.isEmpty {
            for record in recording.analyses {
                parts.append("## \(record.templateRaw)")
                parts.append(record.contentMarkdown)
                parts.append("")
            }
        }
        if !recording.fullTranscript.isEmpty {
            parts.append("## 逐字稿")
            parts.append(recording.fullTranscript)
        }
        return parts.joined(separator: "\n")
    }

    var body: some View {
        VStack(spacing: 12) {
            compactPlayerHeader

            if !sortedBookmarks.isEmpty {
                bookmarksStrip
            }

            if recording.transcriptEdited {
                HStack {
                    Text("逐字稿已修订，建议重新生成 AI 摘要")
                        .font(.caption)
                    Spacer()
                    Button("重新分析") { runAIAnalysis() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                }
                .padding(10)
                .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            }

            Picker("视图", selection: $selectedSection) {
                Text("AI 摘要").tag(0)
                Text("逐字稿").tag(1)
                Text("待办 (\(recording.todos.count))").tag(2)
            }
            .pickerStyle(.segmented)

            if selectedSection == 0 {
                ScrollView {
                    aiSummarySection
                        .padding(.bottom, 84)
                }
            } else if selectedSection == 1 {
                transcriptWithLeftProgressBar
            } else {
                ScrollView {
                    todoSection
                        .padding(.bottom, 84)
                }
            }
        }
        .padding([.horizontal, .top])
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(.systemGroupedBackground))
        .navigationTitle(recording.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    recording.isStarred.toggle()
                    try? recording.modelContext?.save()
                } label: {
                    Image(systemName: recording.isStarred ? "star.fill" : "star")
                        .foregroundStyle(recording.isStarred ? .yellow : .secondary)
                }

                Menu {
                    Button {
                        renameBuffer = recording.title
                        showRenameAlert = true
                    } label: {
                        Label("重命名", systemImage: "pencil")
                    }

                    if !recording.segments.isEmpty {
                        Button {
                            generateAITitle()
                        } label: {
                            Label("AI 智能起名", systemImage: "sparkles")
                        }
                    }

                    Divider()

                    ShareLink(item: exportMarkdownText, subject: Text(recording.title)) {
                        Label("分享全文与摘要", systemImage: "doc.text")
                    }

                    if let audioURL = recording.audioFileURL, audioExists {
                        ShareLink(item: audioURL) {
                            Label("导出原音频", systemImage: "waveform")
                        }
                    }

                    if audioExists {
                        Divider()
                        Menu {
                            Button("自动识别（TinyLID）") {
                                retranscribe(languageCode: "auto")
                            }
                            Divider()
                            ForEach(OfflineModelID.allLanguages) { lang in
                                Button("\(lang.name)（\(lang.code)）") {
                                    retranscribe(languageCode: lang.code)
                                }
                            }
                        } label: {
                            Label("切换语种重新转写", systemImage: "arrow.clockwise")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .onAppear {
            if audioExists, recording.isAudioCleaned {
                recording.isAudioCleaned = false
            }
            player.load(url: audioExists ? recording.audioFileURL : nil, title: recording.title)
            player.updateSpeechRanges(from: recording.segments, fallbackDuration: recording.duration)
        }
        .onChange(of: recording.segments.count) { _, _ in
            player.updateSpeechRanges(from: recording.segments, fallbackDuration: recording.duration)
        }
        .onDisappear {
            analysisTask?.cancel()
            player.stop()
        }
        .alert("编辑逐字稿", isPresented: Binding(
            get: { editingSegment != nil },
            set: { if !$0 { editingSegment = nil } }
        )) {
            TextField("修正文字", text: $editBuffer)
            Button("保存") {
                editingSegment?.text = editBuffer
                recording.transcriptEdited = true
                try? recording.modelContext?.save()
                editingSegment = nil
            }
            Button("取消", role: .cancel) { editingSegment = nil }
        }
        .alert("重命名录音", isPresented: $showRenameAlert) {
            TextField("输入标题", text: $renameBuffer)
            Button("保存") {
                let clean = renameBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty {
                    recording.title = clean
                    try? recording.modelContext?.save()
                }
            }
            Button("取消", role: .cancel) {}
        }
        .alert("添加待办事项", isPresented: $showAddTodoAlert) {
            TextField("输入待办内容", text: $newTodoTitle)
            Button("添加") {
                let clean = newTodoTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty {
                    recording.todos.append(ActionItem(title: clean))
                    try? recording.modelContext?.save()
                }
                newTodoTitle = ""
            }
            Button("取消", role: .cancel) { newTodoTitle = "" }
        }
    }

    // MARK: - 顶部紧凑播放控制条（进度条移到逐字稿左侧）

    private var compactPlayerHeader: some View {
        HStack(spacing: 10) {
            if audioExists {
                Button {
                    player.toggle()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(Color.accentColor)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("\(formatTime(scrubPreviewTime ?? player.currentTime)) / \(formatTime(effectiveDuration))")
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                    if let loadError = player.loadError {
                        Text(loadError)
                            .font(.caption2)
                            .foregroundStyle(.red)
                    } else {
                        Text(player.skipSilence && !player.speechRanges.isEmpty ? "自动跳过中间静音段" : "完整连续播放")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Menu {
                    ForEach([Float(1.0), 1.25, 1.5, 2.0], id: \.self) { rate in
                        Button {
                            player.setRate(rate)
                        } label: {
                            Label(rateLabel(rate), systemImage: player.playbackRate == rate ? "checkmark" : "speedometer")
                        }
                    }
                } label: {
                    Text(rateLabel(player.playbackRate))
                        .font(.caption.monospacedDigit().weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                        .foregroundStyle(.primary)
                }

                Button {
                    player.skipSilence.toggle()
                } label: {
                    Label(player.skipSilence ? "跳静音" : "全播", systemImage: player.skipSilence ? "forward.end.fill" : "waveform")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(
                            (player.skipSilence ? Color.accentColor : Color.secondary).opacity(0.14),
                            in: Capsule()
                        )
                        .foregroundStyle(player.skipSilence ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
            } else {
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
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func rateLabel(_ rate: Float) -> String {
        rate == floor(rate) ? String(format: "%.0fx", rate) : String(format: "%.2gx", rate)
    }

    // MARK: - 左侧纵向音频进度条 + 右侧逐字稿文字

    private var transcriptWithLeftProgressBar: some View {
        HStack(alignment: .top, spacing: 10) {
            leftVerticalProgressRail
                .frame(width: 46)
                .padding(.bottom, 84)

            ScrollViewReader { scrollProxy in
                ScrollView {
                    LazyVStack(spacing: 10) {
                        if sortedSegments.isEmpty {
                            Text("等待离线转写...")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding()
                        } else {
                            ForEach(sortedSegments) { seg in
                                segmentCard(seg)
                                    .id(seg.id)
                            }
                        }
                    }
                    .padding(.bottom, 84)
                }
                .onChange(of: currentSegmentID) { _, newID in
                    guard player.isPlaying, let newID else { return }
                    withAnimation(.easeInOut(duration: 0.25)) {
                        scrollProxy.scrollTo(newID, anchor: .center)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var leftVerticalProgressRail: some View {
        let total = effectiveDuration
        let displayTime = scrubPreviewTime ?? player.currentTime
        let ratio = min(max(displayTime / total, 0), 1)

        return VStack(spacing: 6) {
            Text(formatTime(displayTime))
                .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(Color.accentColor)

            GeometryReader { geo in
                let h = max(geo.size.height, 40)
                let thumbY = min(max(ratio * h, 8), h - 8)

                ZStack(alignment: .top) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.18))
                        .frame(width: 6, height: h)

                    ForEach(Array(player.speechRanges.enumerated()), id: \.offset) { _, range in
                        let startY = CGFloat(range.start / total) * h
                        let blockH = max(3, CGFloat((range.end - range.start) / total) * h)
                        Capsule()
                            .fill(Color.accentColor.opacity(0.32))
                            .frame(width: 10, height: min(blockH, h - startY))
                            .offset(y: startY)
                    }

                    if audioExists {
                        Capsule()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: max(4, ratio * h))
                    }

                    ForEach(sortedBookmarks) { marker in
                        let markerY = min(max(CGFloat(marker.timestamp / total) * h, 4), h - 4)
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 8, height: 8)
                            .offset(y: markerY - 4)
                    }

                    if audioExists {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 16, height: 16)
                            .overlay(Circle().stroke(Color.accentColor, lineWidth: 3))
                            .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                            .offset(y: thumbY - 8)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard audioExists else { return }
                            player.isScrubbing = true
                            let clampedY = min(max(value.location.y, 0), h)
                            scrubPreviewTime = (Double(clampedY / h)) * total
                        }
                        .onEnded { value in
                            guard audioExists else { return }
                            let clampedY = min(max(value.location.y, 0), h)
                            let target = (Double(clampedY / h)) * total
                            player.isScrubbing = false
                            scrubPreviewTime = nil
                            player.seek(to: target)
                        }
                )
            }

            Text(formatTime(total))
                .font(.system(size: 10, weight: .regular, design: .rounded).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 4)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func segmentCard(_ seg: TranscriptSegment) -> some View {
        let isCurrent = seg.id == currentSegmentID
        let hasBookmark = hasBookmarkNear(segment: seg)

        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(formatTime(seg.startTime))
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(isCurrent ? Color.accentColor : .blue)
                    if hasBookmark {
                        Image(systemName: "bookmark.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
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
        .contentShape(Rectangle())
        .onTapGesture {
            if audioExists {
                player.play(from: seg.startTime)
            }
        }
    }

    private var bookmarksStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(sortedBookmarks) { marker in
                    Button {
                        if audioExists {
                            player.play(from: marker.timestamp)
                        }
                    } label: {
                        Label(formatTime(marker.timestamp), systemImage: "bookmark.fill")
                            .font(.caption.monospacedDigit())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.orange.opacity(0.15), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                    .buttonStyle(.plain)
                }
            }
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

            if isAnalyzing {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在流式生成「\(selectedTemplate.rawValue)」...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("停止", role: .destructive) {
                            analysisTask?.cancel()
                            analysisTask = nil
                            isAnalyzing = false
                        }
                        .font(.caption)
                    }
                    if !streamingMarkdown.isEmpty {
                        Text.markdown(streamingMarkdown)
                            .font(.body)
                            .textSelection(.enabled)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            } else if let record = recording.analyses.first(where: { $0.templateRaw == selectedTemplate.rawValue }) {
                Text.markdown(record.contentMarkdown)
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
                if let aiError {
                    Text(aiError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            } else {
                VStack(spacing: 12) {
                    Button("使用 \(aiService.selectedProfile?.name ?? aiService.selectedProvider.rawValue) 生成「\(selectedTemplate.rawValue)」") {
                        runAIAnalysis()
                    }
                    .buttonStyle(.borderedProminent)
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

    private func hasBookmarkNear(segment: TranscriptSegment) -> Bool {
        recording.bookmarks.contains { marker in
            marker.timestamp >= segment.startTime - 1.0 && marker.timestamp <= max(segment.endTime, segment.startTime) + 1.0
        }
    }

    private var todoSection: some View {
        VStack(spacing: 10) {
            HStack {
                Button {
                    newTodoTitle = ""
                    showAddTodoAlert = true
                } label: {
                    Label("添加待办", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                if !recording.todos.isEmpty {
                    Button {
                        syncTodosToReminders()
                    } label: {
                        Label(isSyncingReminders ? "同步中..." : "同步到提醒事项", systemImage: "checklist")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isSyncingReminders)
                }
            }

            if let remindersStatus {
                Text(remindersStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if recording.todos.isEmpty {
                VStack(spacing: 12) {
                    Text("暂无待办事项，可从逐字稿自动提取或手动添加。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("从逐字稿提取待办清单") {
                        selectedTemplate = .todo
                        selectedSection = 0
                        runAIAnalysis()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isAnalyzing || recording.segments.isEmpty)
                }
                .padding()
            } else {
                ForEach(recording.todos) { todo in
                    HStack(spacing: 10) {
                        Button {
                            todo.isCompleted.toggle()
                            try? recording.modelContext?.save()
                        } label: {
                            Image(systemName: todo.isCompleted ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(todo.isCompleted ? .green : .secondary)
                        }
                        Text(todo.title)
                            .strikethrough(todo.isCompleted)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if todo.syncedToReminders {
                            Text("已同步")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.15), in: Capsule())
                                .foregroundStyle(.green)
                        }

                        Button(role: .destructive) {
                            recording.todos.removeAll { $0.id == todo.id }
                            try? recording.modelContext?.save()
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }

    private func runAIAnalysis() {
        let transcript = recording.fullTranscript
        guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            aiError = "当前还没有可用逐字稿，请等待离线转写完成后再分析。"
            return
        }
        analysisTask?.cancel()
        isAnalyzing = true
        streamingMarkdown = ""
        aiError = nil
        let targetTemplate = selectedTemplate

        analysisTask = Task {
            do {
                let finalResult = try await aiService.streamAnalyze(transcript: transcript, template: targetTemplate) { delta in
                    streamingMarkdown += delta
                }
                let content = finalResult.isEmpty ? streamingMarkdown : finalResult
                guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

                recording.analyses.removeAll { $0.templateRaw == targetTemplate.rawValue }
                recording.analyses.append(AIAnalysisRecord(template: targetTemplate, contentMarkdown: content))
                if targetTemplate == .todo {
                    let titles = AnalysisTemplate.extractTodoTitles(from: content)
                    if !titles.isEmpty {
                        recording.todos = titles.map { ActionItem(title: $0) }
                    }
                }
                recording.transcriptEdited = false
                try? recording.modelContext?.save()
            } catch is CancellationError {
                aiError = nil
            } catch {
                aiError = error.localizedDescription
            }
            isAnalyzing = false
            analysisTask = nil
        }
    }

    private func generateAITitle() {
        let transcript = recording.fullTranscript
        guard !transcript.isEmpty else { return }
        Task {
            do {
                let title = try await aiService.suggestTitle(for: transcript)
                if !title.isEmpty {
                    recording.title = title
                    try? recording.modelContext?.save()
                    player.load(url: audioExists ? recording.audioFileURL : nil, title: title)
                }
            } catch {
                aiError = "智能命名失败：\(error.localizedDescription)"
            }
        }
    }

    private func retranscribe(languageCode: String) {
        player.stop()
        recording.languageCode = languageCode
        recording.segments = []
        recording.transcriptEdited = false
        try? recording.modelContext?.save()
        queueManager.enqueue(item: recording, modelManager: modelManager)
    }

    private func syncTodosToReminders() {
        let pending = recording.todos.filter { !$0.syncedToReminders }
        guard !pending.isEmpty else {
            remindersStatus = "全部待办都已同步到系统提醒事项"
            return
        }
        isSyncingReminders = true
        remindersStatus = nil
        Task {
            let store = EKEventStore()
            do {
                let granted = try await store.requestFullAccessToReminders()
                guard granted else {
                    remindersStatus = "未授予提醒事项访问权限，请在系统设置中允许闻声访问提醒事项"
                    isSyncingReminders = false
                    return
                }
                guard let calendar = store.defaultCalendarForNewReminders() else {
                    remindersStatus = "找不到默认提醒事项列表"
                    isSyncingReminders = false
                    return
                }
                var synced = 0
                for todo in pending {
                    let reminder = EKReminder(eventStore: store)
                    reminder.title = todo.title
                    reminder.notes = "来自闻声录音：\(recording.title)"
                    reminder.calendar = calendar
                    try store.save(reminder, commit: false)
                    todo.syncedToReminders = true
                    synced += 1
                }
                try store.commit()
                try? recording.modelContext?.save()
                remindersStatus = "已将 \(synced) 条待办同步到系统「提醒事项」"
            } catch {
                remindersStatus = "同步提醒事项失败：\(error.localizedDescription)"
            }
            isSyncingReminders = false
        }
    }
}
