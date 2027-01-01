import Foundation
import AVFoundation
import Combine

/// 转写页播放器：边听原音频边看逐字稿，进度驱动当前句高亮。
@MainActor
final class AudioPlayerService: NSObject, ObservableObject {
    @Published var isPlaying = false
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var loadError: String?

    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var loadedURL: URL?

    var hasAudio: Bool { player != nil }

    func load(url: URL?) {
        guard let url, FileManager.default.fileExists(atPath: url.path) else {
            player = nil
            loadedURL = nil
            duration = 0
            currentTime = 0
            isPlaying = false
            loadError = nil
            return
        }
        if loadedURL == url, player != nil { return }
        stopTimer()
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
            let p = try AVAudioPlayer(contentsOf: url)
            p.delegate = self
            p.prepareToPlay()
            player = p
            loadedURL = url
            duration = p.duration
            currentTime = 0
            isPlaying = false
            loadError = nil
        } catch {
            player = nil
            loadedURL = nil
            loadError = "原音频打不开：\(error.localizedDescription)"
        }
    }

    func toggle() {
        guard let player else { return }
        if player.isPlaying {
            player.pause()
            isPlaying = false
            stopTimer()
        } else {
            if player.currentTime >= player.duration - 0.05 {
                player.currentTime = 0
                currentTime = 0
            }
            player.play()
            isPlaying = true
            startTimer()
        }
    }

    func play(from time: TimeInterval) {
        guard let player else { return }
        seek(to: time)
        if !player.isPlaying {
            player.play()
            isPlaying = true
            startTimer()
        }
    }

    func seek(to time: TimeInterval) {
        guard let player else { return }
        let clamped = min(max(time, 0), max(player.duration, 0))
        player.currentTime = clamped
        currentTime = clamped
    }

    func stop() {
        player?.pause()
        isPlaying = false
        stopTimer()
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let player = self.player else { return }
                self.currentTime = player.currentTime
                if !player.isPlaying {
                    self.isPlaying = false
                    self.stopTimer()
                }
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}

extension AudioPlayerService: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.isPlaying = false
            self.currentTime = self.duration
            self.stopTimer()
        }
    }
}
