import Foundation
import AVFoundation
import Combine

@MainActor
final class AudioRecorderService: ObservableObject {
    @Published var isRecording = false
    @Published var isPaused = false
    @Published var elapsedTime: TimeInterval = 0
    @Published var isVoiceDetected = false
    @Published var currentLevel: Float = 0
    @Published var waveformHistory: [Float] = []
    @Published var liveBookmarks: [TimeInterval] = []
    @Published var livePreviewText: String = "正在聆听，Silero-VAD 静音自动过滤中..."

    /// 录音时把 16kHz 单声道 float 分块回调出去（实时转写预览用）。
    /// 在音频 tap 线程调用，接收方自己切队列，别阻塞。
    var onPCM16k: (([Float]) -> Void)?

    private var audioEngine: AVAudioEngine?
    private var audioFile: AVAudioFile?
    private var pcmConverter: AVAudioConverter?
    private var timer: Timer?
    private var currentFileName: String?

    var recordingsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func startRecording() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers])
        try session.setActive(true)

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)

        let fileName = "WS_\(Int(Date().timeIntervalSince1970)).caf"
        let fileURL = recordingsDirectory.appendingPathComponent(fileName)
        let file = try AVAudioFile(forWriting: fileURL, settings: format.settings)

        self.audioFile = file
        self.currentFileName = fileName
        if let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false) {
            self.pcmConverter = AVAudioConverter(from: format, to: target)
        }
        self.elapsedTime = 0
        self.waveformHistory = []
        self.liveBookmarks = []

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            let rms = Self.calculateRMS(buffer: buffer)
            let voiceActive = rms > 0.015

            // 原音频完整保留落盘（清理只走设置一键清理），不做 VAD 丢帧。
            try? self.audioFile?.write(from: buffer)

            // 同一份音频转 16kHz 单声道喂实时转写。
            if let handler = self.onPCM16k, let converter = self.pcmConverter {
                let ratio = 16000.0 / buffer.format.sampleRate
                let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
                if let out = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) {
                    var fed = false
                    var convError: NSError?
                    converter.convert(to: out, error: &convError) { _, status in
                        if fed {
                            status.pointee = .noDataNow
                            return nil
                        }
                        fed = true
                        status.pointee = .haveData
                        return buffer
                    }
                    if out.frameLength > 0, let ptr = out.floatChannelData?[0] {
                        handler(Array(UnsafeBufferPointer(start: ptr, count: Int(out.frameLength))))
                    }
                }
            }

            Task { @MainActor in
                self.currentLevel = min(max(rms * 8, 0.05), 1.0)
                self.isVoiceDetected = voiceActive
                if self.waveformHistory.count > 120 {
                    self.waveformHistory.removeFirst()
                }
                self.waveformHistory.append(self.currentLevel)
            }
        }

        engine.prepare()
        try engine.start()
        self.audioEngine = engine
        self.isRecording = true
        self.isPaused = false

        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isRecording, !self.isPaused else { return }
                self.elapsedTime += 0.5
            }
        }
    }

    func addBookmark() {
        guard isRecording else { return }
        liveBookmarks.append(elapsedTime)
    }

    func stopRecording() -> (fileName: String, duration: TimeInterval, waveform: [Float], bookmarks: [TimeInterval])? {
        timer?.invalidate()
        timer = nil
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
        audioFile = nil
        pcmConverter = nil
        onPCM16k = nil
        isRecording = false
        isPaused = false

        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)

        guard let fileName = currentFileName else { return nil }
        return (fileName, elapsedTime, waveformHistory, liveBookmarks)
    }

    func importAudio(from sourceURL: URL) throws -> (fileName: String, duration: TimeInterval) {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }

        let ext = sourceURL.pathExtension.isEmpty ? "m4a" : sourceURL.pathExtension
        let fileName = "IMP_\(Int(Date().timeIntervalSince1970)).\(ext)"
        let destURL = recordingsDirectory.appendingPathComponent(fileName)
        try FileManager.default.copyItem(at: sourceURL, to: destURL)

        let asset = AVURLAsset(url: destURL)
        let duration = CMTimeGetSeconds(asset.duration)
        return (fileName, duration.isFinite ? duration : 0)
    }

    private static func calculateRMS(buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData?[0] else { return 0 }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<frameLength {
            let sample = channelData[i]
            sum += sample * sample
        }
        return sqrt(sum / Float(frameLength))
    }
}
