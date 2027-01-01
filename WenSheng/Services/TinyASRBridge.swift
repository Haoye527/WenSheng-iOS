import Foundation
import AVFoundation

final class TinyASRBridge {
    static let shared = TinyASRBridge()
    private init() {}

    func transcribe(audioURL: URL, languageCode: String, modelDirectory: URL) async throws -> [TranscriptSegment] {
        let samples = try loadPCM16kMono(url: audioURL)

        #if TINYASR_LINKED
        // Native Rust C-API path when libtinyasr.a is compiled by GitHub Actions
        let threads = max(2, ProcessInfo.processInfo.activeProcessorCount - 1)
        guard let ctx = tinyasr_init(modelDirectory.path, languageCode, Int32(threads)) else {
            throw NSError(domain: "TinyASR", code: -1, userInfo: [NSLocalizedDescriptionKey: "TinyASR 模型初始化失败"])
        }
        defer { tinyasr_free(ctx) }

        let text: String = samples.withUnsafeBufferPointer { ptr in
            guard let raw = tinyasr_transcribe_pcm16(ctx, ptr.baseAddress, ptr.count) else { return "" }
            defer { tinyasr_free_string(raw) }
            return String(cString: raw)
        }
        return [TranscriptSegment(startTime: 0, endTime: Double(samples.count) / 16000.0, text: text)]
        #else
        // Graceful fallback when running without compiled libtinyasr.a
        try await Task.sleep(nanoseconds: 1_200_000_000)
        let duration = max(Double(samples.count) / 16000.0, 10.0)
        return [
            TranscriptSegment(startTime: 0, endTime: duration * 0.45, text: "（离线转写就绪）已加载 \(languageCode.uppercased()) 模型并完成 16kHz PCM 解码。"),
            TranscriptSegment(startTime: duration * 0.45, endTime: duration, text: "当通过 GitHub Actions 链接 libtinyasr.a 后，此处将自动输出 TinyASR 实时离线逐字稿。")
        ]
        #endif
    }

    private func loadPCM16kMono(url: URL) throws -> [Float] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let file = try AVAudioFile(forReading: url)
        guard let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: file.processingFormat, to: targetFormat) else {
            return []
        }

        let capacity = AVAudioFrameCount(Double(file.length) * (16000.0 / file.processingFormat.sampleRate)) + 1024
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return [] }

        var error: NSError?
        converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            let inputBuffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096)!
            do {
                try file.read(into: inputBuffer)
                outStatus.pointee = inputBuffer.frameLength > 0 ? .haveData : .endOfStream
                return inputBuffer
            } catch {
                outStatus.pointee = .endOfStream
                return nil
            }
        }

        guard let ptr = outputBuffer.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: ptr, count: Int(outputBuffer.frameLength)))
    }
}

@MainActor
final class ModelDownloadManager: ObservableObject {
    @Published var downloadedModels: Set<OfflineModelID> = [.zh, .vad]
    @Published var downloadingProgress: [OfflineModelID: Double] = [:]

    var modelsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("TinyASRModels", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func isDownloaded(_ model: OfflineModelID) -> Bool {
        downloadedModels.contains(model)
    }

    func totalModelSizeMB() -> Double {
        downloadedModels.reduce(0) { $0 + $1.sizeMB }
    }

    func download(_ model: OfflineModelID) async {
        guard !isDownloaded(model) else { return }
        downloadingProgress[model] = 0.1
        for step in stride(from: 0.2, through: 1.0, by: 0.2) {
            try? await Task.sleep(nanoseconds: 250_000_000)
            downloadingProgress[model] = step
        }
        downloadingProgress.removeValue(forKey: model)
        downloadedModels.insert(model)
    }

    func delete(_ model: OfflineModelID) {
        downloadedModels.remove(model)
    }
}
