import Foundation
import Combine

/// 录音实时转写预览：tinyasr_session_* 流式识别，边录边出字。
/// 选「自动识别」时先攒约 3 秒音频用 TinyLID 定语种，再把攒的音频回放进会话。
/// 原生调用全部走一条串行队列，不阻塞录音 tap 和界面。
@MainActor
final class LiveTranscriptionService: ObservableObject {
    @Published var committedText = ""
    @Published var partialText = ""
    @Published var statusText = ""
    @Published var detectedLanguage: String?

    var displayText: String {
        let text = committedText + partialText
        return text.isEmpty ? statusText : text
    }

    private let core = LiveCore()

    /// languageCode 为具体代码（如 zh-Hans / en）或 "auto"。
    func start(languageCode: String, modelManager: ModelDownloadManager) {
        committedText = ""
        partialText = ""
        detectedLanguage = nil
        let downloaded = OfflineModelID.languagePacks.filter { modelManager.isDownloaded($0) }
        let vadReady = modelManager.isDownloaded(.vad)
        let lidReady = modelManager.isDownloaded(.lid)
        let dir = modelManager.modelsDirectory

        if languageCode == "auto" {
            guard lidReady else {
                statusText = "自动识别需要先在设置下载 TinyLID 语种识别模型；录音照常，结束后转写。"
                return
            }
            guard vadReady, !downloaded.isEmpty else {
                statusText = "还没有已下载的语言模型，请先在设置下载；录音照常，结束后转写。"
                return
            }
            statusText = "正在聆听，自动识别语种中…"
            core.startAuto(modelDirectory: dir, downloadedPacks: downloaded) { [weak self] event in
                Task { @MainActor in self?.apply(event) }
            }
            return
        }

        guard let pack = OfflineModelID.pack(forLanguageCode: languageCode) else {
            statusText = "这个语种还没有对应语言包；录音照常，结束后转写。"
            return
        }
        guard modelManager.isDownloaded(pack) else {
            statusText = "「\(pack.title)」还没下载，请先在设置下载；录音照常，结束后转写。"
            return
        }
        guard vadReady else {
            statusText = "Silero-VAD 还没下载，请先在设置下载；录音照常，结束后转写。"
            return
        }
        statusText = "正在聆听…"
        core.start(modelDirectory: dir, pack: pack, languageCode: languageCode) { [weak self] event in
            Task { @MainActor in self?.apply(event) }
        }
    }

    func feed(_ samples: [Float]) {
        core.feed(samples)
    }

    func finish() {
        core.finish { [weak self] event in
            Task { @MainActor in self?.apply(event) }
        }
    }

    private func apply(_ event: LiveCore.Event) {
        switch event {
        case .committed(let text):
            committedText += text
            partialText = ""
        case .replaceAll(let text):
            committedText = text
            partialText = ""
        case .partial(let text):
            partialText = text
        case .detected(let code):
            detectedLanguage = code
            statusText = "已识别语种：\(OfflineModelID.languageName(forCode: code))，正在聆听…"
        case .failed(let message):
            if committedText.isEmpty, partialText.isEmpty {
                statusText = message
            }
        }
    }
}

/// 原生会话核心（非主线程）。TINYASR_LINKED 时走真 C API，否则只报状态。
private final class LiveCore: @unchecked Sendable {
    enum Event: Sendable {
        case committed(String)
        case replaceAll(String)
        case partial(String)
        case detected(String)
        case failed(String)
    }

    private let queue = DispatchQueue(label: "wensheng.live-asr", qos: .userInitiated)
    private var pending: [Float] = []
    private var onEvent: ((Event) -> Void)?
    private var finished = false

    #if TINYASR_LINKED
    private var models: OpaquePointer?
    private var session: OpaquePointer?
    // 自动识别状态
    private var autoBuffer: [Float] = []
    private var autoContext: (dir: URL, packs: [OfflineModelID])?
    #endif

    func start(modelDirectory: URL, pack: OfflineModelID, languageCode: String,
               onEvent: @escaping (Event) -> Void) {
        queue.async {
            self.resetLocked()
            self.onEvent = onEvent
            #if TINYASR_LINKED
            self.openSessionLocked(dir: modelDirectory, pack: pack, languageCode: languageCode)
            #else
            onEvent(.failed("真转写引擎未链接，实时预览不可用；录音照常，结束后转写。"))
            #endif
        }
    }

    func startAuto(modelDirectory: URL, downloadedPacks: [OfflineModelID],
                   onEvent: @escaping (Event) -> Void) {
        queue.async {
            self.resetLocked()
            self.onEvent = onEvent
            #if TINYASR_LINKED
            self.autoBuffer = []
            self.autoContext = (modelDirectory, downloadedPacks)
            #else
            onEvent(.failed("真转写引擎未链接，实时预览不可用；录音照常，结束后转写。"))
            #endif
        }
    }

    func feed(_ samples: [Float]) {
        queue.async {
            guard !self.finished else { return }
            #if TINYASR_LINKED
            if self.autoContext != nil {
                self.autoBuffer.append(contentsOf: samples)
                // 攒够约 3 秒就定语种；太短 TinyLID 不可靠。
                if self.autoBuffer.count >= 16000 * 3 {
                    self.resolveAutoLocked()
                }
                return
            }
            guard self.session != nil else { return }
            self.pending.append(contentsOf: samples)
            // 约 320ms 一块喂给流式识别。
            while self.pending.count >= 5120 {
                let chunk = Array(self.pending.prefix(5120))
                self.pending.removeFirst(5120)
                self.pushLocked(chunk)
            }
            #endif
        }
    }

    func finish(onEvent: @escaping (Event) -> Void) {
        queue.async {
            self.onEvent = onEvent
            self.finished = true
            #if TINYASR_LINKED
            if self.autoContext != nil {
                // 录音太短没攒够 3 秒：有多少用多少定语种，再回放。
                self.resolveAutoLocked()
            }
            if let session = self.session {
                if !self.pending.isEmpty {
                    self.pushLocked(self.pending)
                    self.pending = []
                }
                if let raw = tinyasr_session_finish(session) {
                    self.emitLocked(String(cString: raw))
                }
            }
            self.teardownLocked()
            #endif
        }
    }

    private func resetLocked() {
        finished = false
        pending = []
        #if TINYASR_LINKED
        autoBuffer = []
        autoContext = nil
        teardownLocked()
        #endif
    }

    #if TINYASR_LINKED
    private func teardownLocked() {
        if let session { tinyasr_session_free(session) }
        session = nil
        if let models { tinyasr_free(models) }
        models = nil
    }

    private func openSessionLocked(dir: URL, pack: OfflineModelID, languageCode: String) {
        let modelPath = dir.appendingPathComponent(pack.localFileName).path
        let vadPath = dir.appendingPathComponent(OfflineModelID.vad.localFileName).path
        var err = [CChar](repeating: 0, count: 512)
        guard let loaded = tinyasr_load_file(modelPath, vadPath, &err, err.count) else {
            onEvent?(.failed("实时预览模型加载失败：\(String(cString: err))；录音照常，结束后转写。"))
            return
        }
        models = loaded
        let threads = UInt32(min(4, max(2, ProcessInfo.processInfo.activeProcessorCount / 2)))
        tinyasr_set_threads(loaded, threads)
        var sessionErr = [CChar](repeating: 0, count: 512)
        guard let opened = tinyasr_session_new(loaded, languageCode, nil, 0, 0, &sessionErr, sessionErr.count) else {
            onEvent?(.failed("实时预览启动失败（\(languageCode)）：\(String(cString: sessionErr))；录音照常，结束后转写。"))
            teardownLocked()
            return
        }
        session = opened
    }

    private func resolveAutoLocked() {
        guard let context = autoContext else { return }
        let buffer = autoBuffer
        autoBuffer = []
        autoContext = nil

        let candidates = context.packs.flatMap { $0.languages.map { $0.code } }
        let detected = TinyASRBridge.detectLanguage(
            samples: Array(buffer.prefix(16000 * 30)),
            candidates: candidates,
            modelDirectory: context.dir
        )
        // 识别不到就退回已下载的第一个语言（中文包排在最前）。
        let code = detected ?? context.packs.first?.languages.first?.code ?? "zh-Hans"
        guard let pack = OfflineModelID.pack(forLanguageCode: code),
              context.packs.contains(pack) else {
            onEvent?(.failed("自动识别的语种没有已下载语言包；录音照常，结束后转写。"))
            return
        }
        onEvent?(.detected(code))
        openSessionLocked(dir: context.dir, pack: pack, languageCode: code)
        // 把攒下的音频回放进会话，实时文字从头跟上。
        pending.append(contentsOf: buffer)
        while pending.count >= 5120 {
            let chunk = Array(pending.prefix(5120))
            pending.removeFirst(5120)
            pushLocked(chunk)
        }
    }

    private func pushLocked(_ chunk: [Float]) {
        guard let session else { return }
        let raw: UnsafePointer<CChar>? = chunk.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return nil }
            return tinyasr_session_push(session, base, buffer.count)
        }
        if let raw {
            emitLocked(String(cString: raw))
        }
    }

    /// JSON 事件数组：commit 定稿追加，partial（open+tail）替换未定稿，eou 忽略。
    private func emitLocked(_ json: String) {
        guard let data = json.data(using: .utf8),
              let events = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return
        }
        for event in events {
            switch event["type"] as? String {
            case "commit":
                let text = Self.joinWords(event["words"] as? [[String: Any]] ?? [])
                if !text.isEmpty { onEvent?(.committed(text)) }
            case "replace":
                let text = Self.joinWords(event["words"] as? [[String: Any]] ?? [])
                if !text.isEmpty { onEvent?(.replaceAll(text)) }
            case "partial":
                let open = Self.joinWords(event["open"] as? [[String: Any]] ?? [])
                let tail = Self.joinWords(event["tail"] as? [[String: Any]] ?? [])
                onEvent?(.partial(open + tail))
            default:
                break
            }
        }
    }

    private static func joinWords(_ words: [[String: Any]]) -> String {
        var text = ""
        for word in words {
            guard let piece = word["text"] as? String, !piece.isEmpty else { continue }
            let join = (word["join"] as? NSNumber)?.boolValue ?? false
            if !text.isEmpty, !join,
               let last = text.last, last.isASCII, last.isLetter || last.isNumber,
               let first = piece.first, first.isASCII, first.isLetter || first.isNumber {
                text += " "
            }
            text += piece
        }
        return text
    }
    #endif
}
