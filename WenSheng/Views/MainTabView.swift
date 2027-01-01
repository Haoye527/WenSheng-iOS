import SwiftUI

struct MainTabView: View {
    @EnvironmentObject private var queueManager: TranscriptionQueueManager
    @EnvironmentObject private var modelManager: ModelDownloadManager
    @State private var selectedTab = 0
    @State private var showRecorderSheet = false

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                RecordingsListView(showRecorderSheet: $showRecorderSheet)
                    .tabItem { Label("记录", systemImage: "waveform") }
                    .tag(0)

                InsightsView()
                    .tabItem { Label("洞察", systemImage: "sparkles") }
                    .tag(1)

                SettingsView()
                    .tabItem { Label("设置", systemImage: "gearshape") }
                    .tag(2)
            }

            // v2.0 Non-blocking mini transcription bar above TabBar
            if queueManager.isBusy {
                MiniTranscriptionBar()
                    .padding(.horizontal, 12)
                    .padding(.bottom, 56)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .fullScreenCover(isPresented: $showRecorderSheet) {
            RecordingSessionView()
        }
    }
}

struct MiniTranscriptionBar: View {
    @EnvironmentObject private var queueManager: TranscriptionQueueManager
    @EnvironmentObject private var modelManager: ModelDownloadManager

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: queueManager.missingModel != nil ? "arrow.down.circle.fill" : "waveform.circle.fill")
                .font(.title2)
                .foregroundStyle(queueManager.missingModel != nil ? .orange : .blue)

            VStack(alignment: .leading, spacing: 2) {
                Text(queueManager.activeTitle ?? "正在转写")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let missing = queueManager.missingModel {
                    Text("缺少 \(missing.title)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView(value: queueManager.progress)
                        .tint(.blue)
                }
            }

            Spacer()

            if let missing = queueManager.missingModel {
                Button("下载 \(String(format: "%.0fMB", missing.sizeMB))") {
                    queueManager.downloadMissingAndResume(modelManager: modelManager)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else {
                Text("\(Int(queueManager.progress * 100))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
    }
}
