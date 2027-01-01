import Foundation
import Combine

@MainActor
final class TranscriptionQueueManager: ObservableObject {
    @Published var activeTitle: String?
    @Published var progress: Double = 0
    @Published var missingModel: OfflineModelID?
    @Published var pendingItem: RecordingItem?

    var isBusy: Bool { activeTitle != nil }

    /// 这条录音转写需要的模型：具体语种要对应语言包；自动识别要 TinyLID + 至少一个语言包；都要 VAD。
    private func missingModels(for item: RecordingItem, modelManager: ModelDownloadManager) -> [OfflineModelID] {
        var missing: [OfflineModelID] = []
        if item.languageCode == "auto" {
            if !modelManager.isDownloaded(.lid) { missing.append(.lid) }
            let anyPack = OfflineModelID.languagePacks.contains { modelManager.isDownloaded($0) }
            if !anyPack { missing.append(.zh) }
        } else if let pack = OfflineModelID.pack(forLanguageCode: item.languageCode) {
            if !modelManager.isDownloaded(pack) { missing.append(pack) }
        }
        if !modelManager.isDownloaded(.vad) { missing.append(.vad) }
        return missing
    }

    func enqueue(item: RecordingItem, modelManager: ModelDownloadManager) {
        let missing = missingModels(for: item, modelManager: modelManager)
        if let first = missing.first {
            self.activeTitle = item.title
            self.missingModel = first
            self.pendingItem = item
            self.progress = 0
            return
        }
        startTranscription(item: item, modelManager: modelManager)
    }

    func downloadMissingAndResume(modelManager: ModelDownloadManager) {
        guard let item = pendingItem else { return }
        Task {
            for model in missingModels(for: item, modelManager: modelManager) {
                await modelManager.download(model)
            }
            self.missingModel = nil
            // 下完还缺（下载失败）就停在缺模型状态，不硬转。
            if let first = missingModels(for: item, modelManager: modelManager).first {
                self.missingModel = first
                return
            }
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
                let result = try await TinyASRBridge.shared.transcribe(
                    audioURL: url,
                    languageCode: item.languageCode,
                    modelDirectory: modelManager.modelsDirectory
                )
                self.progress = 0.9
                item.segments = result.segments
                if let detected = result.detectedLanguage {
                    item.languageCode = detected
                }
                // 原音频保留，边听边看；清理只走设置一键清理。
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
