import Foundation
import Combine
import SwiftData

@MainActor
final class TranscriptionQueueManager: ObservableObject {
    @Published var activeTitle: String?
    @Published var progress: Double = 0
    @Published var missingModel: OfflineModelID?
    @Published var pendingItem: RecordingItem?
    @Published var queuedCount: Int = 0

    private var waitingQueue: [RecordingItem] = []
    private var isRunningTask = false

    var isBusy: Bool { activeTitle != nil || pendingItem != nil }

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
        if pendingItem?.id == item.id || waitingQueue.contains(where: { $0.id == item.id }) {
            return
        }
        waitingQueue.append(item)
        queuedCount = waitingQueue.count
        processNextIfNeeded(modelManager: modelManager)
    }

    func importAudioURL(
        _ url: URL,
        recorder: AudioRecorderService,
        modelManager: ModelDownloadManager,
        modelContext: ModelContext
    ) async throws {
        let imported = try await recorder.importAudio(from: url)
        let title = url.deletingPathExtension().lastPathComponent
        let item = RecordingItem(
            title: title.isEmpty ? "导入音频" : title,
            duration: imported.duration,
            audioFileName: imported.fileName,
            languageCode: "auto"
        )
        item.waveformSamples = imported.waveform
        modelContext.insert(item)
        try? modelContext.save()
        enqueue(item: item, modelManager: modelManager)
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

    /// 跳过当前因缺模型暂停的任务，继续队列中的下一条。
    func skipCurrentMissing(modelManager: ModelDownloadManager) {
        pendingItem = nil
        missingModel = nil
        activeTitle = nil
        progress = 0
        processNextIfNeeded(modelManager: modelManager)
    }

    private func processNextIfNeeded(modelManager: ModelDownloadManager) {
        guard !isRunningTask, missingModel == nil, pendingItem == nil else { return }
        guard !waitingQueue.isEmpty else {
            activeTitle = nil
            queuedCount = 0
            return
        }
        let next = waitingQueue.removeFirst()
        queuedCount = waitingQueue.count

        let missing = missingModels(for: next, modelManager: modelManager)
        if let first = missing.first {
            self.activeTitle = next.title
            self.missingModel = first
            self.pendingItem = next
            self.progress = 0
            return
        }
        startTranscription(item: next, modelManager: modelManager)
    }

    private func startTranscription(item: RecordingItem, modelManager: ModelDownloadManager) {
        isRunningTask = true
        pendingItem = item
        activeTitle = item.title
        progress = 0.15

        Task {
            guard let url = item.audioFileURL else {
                item.segments = [TranscriptSegment(startTime: 0, endTime: item.duration, text: "转写失败：找不到音频文件")]
                finishCurrentItem(item, modelManager: modelManager)
                return
            }
            self.progress = 0.45
            do {
                let result = try await TinyASRBridge.shared.transcribe(
                    audioURL: url,
                    languageCode: item.languageCode,
                    modelDirectory: modelManager.modelsDirectory
                )
                self.progress = 0.85
                item.segments = result.segments
                if let detected = result.detectedLanguage {
                    item.languageCode = detected
                }
                if url.pathExtension.lowercased() == "caf",
                   let m4aURL = await AudioRecorderService.compressCAFToM4A(at: url) {
                    item.audioFileName = m4aURL.lastPathComponent
                }
                self.progress = 0.95
            } catch {
                item.segments = [TranscriptSegment(startTime: 0, endTime: item.duration, text: "转写失败：\(error.localizedDescription)")]
            }
            try? item.modelContext?.save()
            finishCurrentItem(item, modelManager: modelManager)
        }
    }

    private func finishCurrentItem(_ item: RecordingItem, modelManager: ModelDownloadManager) {
        self.progress = 1.0
        self.isRunningTask = false
        self.pendingItem = nil
        self.activeTitle = nil
        self.processNextIfNeeded(modelManager: modelManager)
    }
}
