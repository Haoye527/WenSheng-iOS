import Foundation
import Combine

@MainActor
final class TranscriptionQueueManager: ObservableObject {
    @Published var activeTitle: String?
    @Published var progress: Double = 0
    @Published var missingModel: OfflineModelID?
    @Published var pendingItem: RecordingItem?

    var isBusy: Bool { activeTitle != nil }

    func enqueue(item: RecordingItem, modelManager: ModelDownloadManager) {
        // 当前只接入中文模型 + VAD，英文等中文跑通再加。
        let requiredModel: OfflineModelID = .zh
        if !modelManager.isDownloaded(requiredModel) || !modelManager.isDownloaded(.vad) {
            self.activeTitle = item.title
            self.missingModel = modelManager.isDownloaded(requiredModel) ? .vad : requiredModel
            self.pendingItem = item
            self.progress = 0
            return
        }
        startTranscription(item: item, modelManager: modelManager)
    }

    func downloadMissingAndResume(modelManager: ModelDownloadManager) {
        guard let item = pendingItem else { return }
        Task {
            // 中文模型和 VAD 缺一不可，一起下齐再转。
            await modelManager.download(.zh)
            await modelManager.download(.vad)
            self.missingModel = nil
            self.startTranscription(item: item, modelManager: modelManager)
        }
    }

    private func startTranscription(item: RecordingItem, modelManager: ModelDownloadManager) {
        self.activeTitle = item.title
        self.progress = 0.15

        Task {
            guard let url = item.audioFileURL else {
                self.activeTitle = nil
                return
            }
            self.progress = 0.45
            do {
                let segments = try await TinyASRBridge.shared.transcribe(
                    audioURL: url,
                    languageCode: item.languageCode,
                    modelDirectory: modelManager.modelsDirectory
                )
                self.progress = 0.9
                item.segments = segments
                try? await Task.sleep(nanoseconds: 300_000_000)
            } catch {
                item.segments = [TranscriptSegment(startTime: 0, endTime: item.duration, text: "转写失败：\(error.localizedDescription)")]
            }
            self.progress = 1.0
            self.activeTitle = nil
            self.pendingItem = nil
        }
    }
}
