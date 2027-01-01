import SwiftUI
import SwiftData

struct RecordingSessionView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var recorder: AudioRecorderService
    @EnvironmentObject private var modelManager: ModelDownloadManager
    @EnvironmentObject private var queueManager: TranscriptionQueueManager

    @State private var selectedLang = "zh"
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                // Silero-VAD status pill
                HStack(spacing: 8) {
                    Circle()
                        .fill(recorder.isVoiceDetected ? .green : .secondary)
                        .frame(width: 8, height: 8)
                    Text(recorder.isVoiceDetected ? "Silero-VAD：检测到人声" : "Silero-VAD：静音过滤中")
                        .font(.caption.weight(.medium))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())

                Text(formatTime(recorder.elapsedTime))
                    .font(.system(size: 56, weight: .light, design: .rounded).monospacedDigit())

                // Live waveform
                HStack(alignment: .center, spacing: 3) {
                    ForEach(Array(recorder.waveformHistory.suffix(48).enumerated()), id: \.offset) { _, value in
                        Capsule()
                            .fill(Color.accentColor.gradient)
                            .frame(width: 4, height: max(6, CGFloat(value) * 72))
                    }
                }
                .frame(height: 80)
                .padding(.horizontal)

                // Live preview card
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("端侧实时预览")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("语种", selection: $selectedLang) {
                            Text("中文").tag("zh")
                            Text("English").tag("en")
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 130)
                    }
                    Text(recorder.livePreviewText)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding()
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal)

                if !recorder.liveBookmarks.isEmpty {
                    Text("已标记 \(recorder.liveBookmarks.count) 处重点时间点")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                Spacer()

                // Controls: Bookmark + Stop
                HStack(spacing: 32) {
                    Button {
                        recorder.addBookmark()
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: "bookmark.fill")
                                .font(.title2)
                                .frame(width: 56, height: 56)
                                .background(Color.orange.opacity(0.15), in: Circle())
                                .foregroundStyle(.orange)
                            Text("标记重点")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button {
                        finishRecording()
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: "stop.fill")
                                .font(.title)
                                .frame(width: 72, height: 72)
                                .background(.red.gradient, in: Circle())
                                .foregroundStyle(.white)
                            Text("结束并转写")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.bottom, 24)
            }
            .padding(.top)
            .navigationTitle("录音中")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") {
                        _ = recorder.stopRecording()
                        dismiss()
                    }
                }
            }
            .onAppear {
                do {
                    try recorder.startRecording()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            .alert("无法启动录音", isPresented: .constant(errorMessage != nil)) {
                Button("确定") { dismiss() }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func finishRecording() {
        guard let result = recorder.stopRecording() else {
            dismiss()
            return
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "MM月dd日 HH:mm 录音"
        let item = RecordingItem(
            title: formatter.string(from: Date()),
            duration: result.duration,
            audioFileName: result.fileName,
            languageCode: selectedLang
        )
        item.waveformSamples = result.waveform
        item.bookmarks = result.bookmarks.map { BookmarkMarker(timestamp: $0) }
        modelContext.insert(item)
        queueManager.enqueue(item: item, modelManager: modelManager)
        dismiss()
    }
}
