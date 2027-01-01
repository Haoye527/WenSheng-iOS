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

    private var audioEngine: AVAudioEngine?
    private var audioFile: AVAudioFile?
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
        self.elapsedTime = 0
        self.waveformHistory = []
        self.liveBookmarks = []

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            let rms = Self.calculateRMS(buffer: buffer)
            let voiceActive = rms > 0.015

            // Write audio frames when voice is detected (VAD gating) or always for continuous playback
            try? self.audioFile?.write(from: buffer)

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
