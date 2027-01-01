import Foundation
import AVFoundation
import Compression

/// TinyASR 桥接层。TINYASR_LINKED 时走上游真实 C API（dkaraush/tinyasr）：
/// tinyasr_load_file 加载解压后的 zh.tzf + silero_vad.onnx，
/// tinyasr_file_new 单语言识别，push 16kHz 单声道 float，
/// finish 后用 tinyasr_file_next 逐段读 JSON。
/// 没链接 libtinyasr.a 时保留备用引擎，保证界面能先跑起来。
final class TinyASRBridge {
    static let shared = TinyASRBridge()
    private init() {}

    private struct RawSegment: Sendable {
        var start: Double
        var end: Double
        var text: String
    }

    /// 返回逐字稿和实际使用的语言代码（自动识别时是 TinyLID 定下的语种）。
    func transcribe(audioURL: URL, languageCode: String, modelDirectory: URL) async throws -> (segments: [TranscriptSegment], detectedLanguage: String?) {
        let samples = try loadPCM16kMono(url: audioURL)
        guard !samples.isEmpty else {
            throw NSError(domain: "TinyASR", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: "音频解码为空，无法转写"])
        }

        #if TINYASR_LINKED
        // 定语种：具体代码直接用对应语言包；auto 先用 TinyLID 在已下载语言里选。
        var effectiveCode = Self.tinyASRLanguageCode(for: languageCode)
        var detected: String? = nil
        if languageCode == "auto" {
            let downloadedPacks = OfflineModelID.languagePacks.filter {
                FileManager.default.fileExists(atPath: modelDirectory.appendingPathComponent($0.localFileName).path)
            }
            guard !downloadedPacks.isEmpty else {
                throw NSError(domain: "TinyASR", code: -3,
                              userInfo: [NSLocalizedDescriptionKey: "还没有已下载的语言模型，请先在设置下载"])
            }
            let candidates = downloadedPacks.flatMap { $0.languages.map { $0.code } }
            let lidSamples = Array(samples.prefix(16000 * 30))
            let found = await Task.detached(priority: .userInitiated) {
                Self.detectLanguage(samples: lidSamples, candidates: candidates, modelDirectory: modelDirectory)
            }.value
            effectiveCode = found ?? downloadedPacks[0].languages[0].code
            detected = effectiveCode
        }
        guard let pack = OfflineModelID.pack(forLanguageCode: effectiveCode) else {
            throw NSError(domain: "TinyASR", code: -3,
                          userInfo: [NSLocalizedDescriptionKey: "语种 \(effectiveCode) 没有对应语言包"])
        }
        let lang = effectiveCode
        let modelPath = modelDirectory.appendingPathComponent(pack.localFileName).path
        let vadPath = modelDirectory.appendingPathComponent(OfflineModelID.vad.localFileName).path
        for path in [modelPath, vadPath] where !FileManager.default.fileExists(atPath: path) {
            throw NSError(domain: "TinyASR", code: -3,
                          userInfo: [NSLocalizedDescriptionKey: "模型文件缺失：\((path as NSString).lastPathComponent)，请先在设置里下载「\(pack.title)」和 VAD"])
        }

        // 原生调用会阻塞，放到后台线程，别卡主线程和界面。
        let raw = try await Task.detached(priority: .userInitiated) { () throws -> [RawSegment] in
            try Self.transcribeNative(samples: samples, lang: lang, modelPath: modelPath, vadPath: vadPath)
        }.value

        if raw.isEmpty {
            return ([TranscriptSegment(startTime: 0,
                                      endTime: Double(samples.count) / 16000.0,
                                      text: "（未识别到语音）")], detected)
        }
        return (raw.map { TranscriptSegment(startTime: $0.start, endTime: $0.end, text: $0.text) }, detected)
        #else
        // 备用引擎：没链接 libtinyasr.a 时的占位，界面联调用。
        try await Task.sleep(nanoseconds: 1_200_000_000)
        let duration = max(Double(samples.count) / 16000.0, 10.0)
        return ([
            TranscriptSegment(startTime: 0, endTime: duration * 0.45, text: "（备用引擎）已完成 16kHz PCM 解码，真转写未链接。"),
            TranscriptSegment(startTime: duration * 0.45, endTime: duration, text: "链接 libtinyasr.a 并下载语言模型后，这里输出 TinyASR 离线逐字稿。")
        ], nil)
        #endif
    }

    /// App 内语言代码 → TinyASR 语言代码。一次识别只能一个，中文简体是 zh-Hans。
    static func tinyASRLanguageCode(for code: String) -> String {
        switch code.lowercased() {
        case "zh", "zh-hans", "zh-cn", "cmn":
            return "zh-Hans"
        case "zh-hant", "zh-tw", "zh-hk":
            return "zh-Hant"
        case "ku":
            return "ku-Kurmanji"
        case "uz":
            return "uz-Latn"
        default:
            return code
        }
    }

    /// TinyLID 语种识别：在候选语言里选最像的。模型/VAD 缺失或没人声返回 nil。
    /// samples 为 16kHz 单声道 float；阻塞调用，放后台线程跑。
    static func detectLanguage(samples: [Float], candidates: [String], modelDirectory: URL) -> String? {
        #if TINYASR_LINKED
        let lidPath = modelDirectory.appendingPathComponent(OfflineModelID.lid.localFileName)
        let vadPath = modelDirectory.appendingPathComponent(OfflineModelID.vad.localFileName)
        guard let lidData = try? Data(contentsOf: lidPath), !lidData.isEmpty,
              let vadData = try? Data(contentsOf: vadPath), !vadData.isEmpty,
              !samples.isEmpty else {
            return nil
        }
        let lid: OpaquePointer? = lidData.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            return tinylid_load(base.assumingMemoryBound(to: UInt8.self), lidData.count)
        }
        guard let lid else { return nil }
        defer { tinylid_free(lid) }
        vadData.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                _ = tinylid_set_vad(lid, base.assumingMemoryBound(to: UInt8.self), vadData.count)
            }
        }
        tinylid_set_threads(lid, UInt32(min(4, max(2, ProcessInfo.processInfo.activeProcessorCount / 2))))
        var lang = [CChar](repeating: 0, count: 64)
        var prob: Float = 0
        let candidateString = candidates.isEmpty ? nil : candidates.joined(separator: ",")
        let ok: Int32 = samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return 0 }
            if let candidateString {
                return tinylid_detect(lid, base, buffer.count, candidateString, &lang, lang.count, &prob)
            }
            return tinylid_detect(lid, base, buffer.count, nil, &lang, lang.count, &prob)
        }
        guard ok == 1 else { return nil }
        let code = String(cString: lang)
        return code.isEmpty ? nil : tinyASRLanguageCode(for: code)
        #else
        return nil
        #endif
    }

    #if TINYASR_LINKED
    private static func transcribeNative(samples: [Float], lang: String, modelPath: String, vadPath: String) throws -> [RawSegment] {
        var err = [CChar](repeating: 0, count: 512)
        guard let models = tinyasr_load_file(modelPath, vadPath, &err, err.count) else {
            throw NSError(domain: "TinyASR", code: -4,
                          userInfo: [NSLocalizedDescriptionKey: "模型加载失败：\(String(cString: err))"])
        }
        defer { tinyasr_free(models) }

        // 性能核大致一半，夹在 2...4 之间；混大小核反而慢（上游头文件说明）。
        let threads = UInt32(min(4, max(2, ProcessInfo.processInfo.activeProcessorCount / 2)))
        tinyasr_set_threads(models, threads)

        var fileErr = [CChar](repeating: 0, count: 512)
        guard let file = tinyasr_file_new(models, lang, 0, &fileErr, fileErr.count) else {
            throw NSError(domain: "TinyASR", code: -5,
                          userInfo: [NSLocalizedDescriptionKey: "转写初始化失败（\(lang)）：\(String(cString: fileErr))"])
        }
        defer { tinyasr_file_free(file) }

        var words: [(text: String, start: Double, end: Double, join: Bool)] = []

        func drain() {
            while let raw = tinyasr_file_next(file) {
                // 返回的字符串归对象所有，下一次调用就失效，立刻拷贝。
                let json = String(cString: raw)
                words.append(contentsOf: parseWords(json))
            }
        }

        // 分块喂音频（每块 1 秒），边喂边取已就绪的段。
        let chunkSize = 16000
        samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let count = min(chunkSize, buffer.count - offset)
                tinyasr_file_push(file, base + offset, count)
                offset += count
                drain()
            }
        }
        tinyasr_file_finish(file)
        drain()

        return groupWords(words)
    }

    /// tinyasr_file_next 返回 JSON 数组：[{"text":"你","start":0.52,"end":0.9,"join":true}, ...]
    private static func parseWords(_ json: String) -> [(text: String, start: Double, end: Double, join: Bool)] {
        guard let data = json.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return array.compactMap { item in
            guard let text = item["text"] as? String, !text.isEmpty else { return nil }
            let start = (item["start"] as? NSNumber)?.doubleValue ?? 0
            let end = (item["end"] as? NSNumber)?.doubleValue ?? start
            let join = (item["join"] as? NSNumber)?.boolValue ?? false
            return (text: text, start: start, end: end, join: join)
        }
    }

    /// 把逐字/逐词结果并成段：句末标点、停顿超过 1.5 秒或段长超过 20 秒就断段。
    private static func groupWords(_ words: [(text: String, start: Double, end: Double, join: Bool)]) -> [RawSegment] {
        var segments: [RawSegment] = []
        var currentText = ""
        var currentStart: Double?
        var currentEnd: Double = 0
        var previousEnd: Double?

        func flush() {
            let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if let start = currentStart, !text.isEmpty {
                segments.append(RawSegment(start: start, end: max(currentEnd, start), text: text))
            }
            currentText = ""
            currentStart = nil
        }

        for word in words {
            if let prev = previousEnd, word.start - prev > 1.5, currentStart != nil {
                flush()
            }
            if currentStart == nil { currentStart = word.start }

            if !currentText.isEmpty, !word.join,
               let last = currentText.last, last.isASCII, last.isLetter || last.isNumber,
               let first = word.text.first, first.isASCII, first.isLetter || first.isNumber {
                currentText += " "
            }
            currentText += word.text
            currentEnd = word.end
            previousEnd = word.end

            let sentenceEnd = word.text.hasSuffix("。") || word.text.hasSuffix("！") || word.text.hasSuffix("？")
                || word.text.hasSuffix(".") || word.text.hasSuffix("!") || word.text.hasSuffix("?")
            if sentenceEnd || (currentStart != nil && word.end - currentStart! > 20) {
                flush()
            }
        }
        flush()
        return segments
    }
    #endif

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

/// 模型真下载：从 Hugging Face 拉 .gz，gzip 解压后落盘。
/// 状态只看文件在不在，不再默认假装已下载，也不再 sleep 走假进度。
@MainActor
final class ModelDownloadManager: ObservableObject {
    @Published var downloadedModels: Set<OfflineModelID> = []
    @Published var downloadingProgress: [OfflineModelID: Double] = [:]
    @Published var lastError: String?

    init() {
        refreshDownloadedModels()
    }

    var modelsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("TinyASRModels", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func localURL(for model: OfflineModelID) -> URL {
        modelsDirectory.appendingPathComponent(model.localFileName)
    }

    func isDownloaded(_ model: OfflineModelID) -> Bool {
        let url = localURL(for: model)
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        return size > 0
    }

    func refreshDownloadedModels() {
        downloadedModels = Set(OfflineModelID.allCases.filter { isDownloaded($0) })
    }

    func totalModelSizeMB() -> Double {
        OfflineModelID.allCases.reduce(0) { sum, model in
            let size = (try? FileManager.default.attributesOfItem(atPath: localURL(for: model).path)[.size] as? NSNumber)?.doubleValue ?? 0
            return sum + size / 1_000_000
        }
    }

    func download(_ model: OfflineModelID) async {
        guard model.isAvailable, let url = model.downloadURL else {
            lastError = "\(model.title) 下载地址缺失"
            return
        }
        guard !isDownloaded(model), downloadingProgress[model] == nil else { return }
        lastError = nil
        downloadingProgress[model] = 0

        do {
            let gzData = try await Self.downloadData(from: url) { [weak self] fraction in
                Task { @MainActor in
                    // 下载占 0...0.9，解压落盘占最后 0.1。
                    self?.downloadingProgress[model] = fraction * 0.9
                }
            }
            downloadingProgress[model] = 0.92
            let rawData = try await Task.detached(priority: .userInitiated) {
                try Self.gunzip(gzData)
            }.value
            guard !rawData.isEmpty else {
                throw NSError(domain: "ModelDownload", code: -1,
                              userInfo: [NSLocalizedDescriptionKey: "解压后文件为空"])
            }
            try rawData.write(to: localURL(for: model), options: [.atomic])
            downloadingProgress.removeValue(forKey: model)
            refreshDownloadedModels()
        } catch {
            downloadingProgress.removeValue(forKey: model)
            lastError = "\(model.title) 下载失败：\(error.localizedDescription)"
            refreshDownloadedModels()
        }
    }

    func delete(_ model: OfflineModelID) {
        try? FileManager.default.removeItem(at: localURL(for: model))
        refreshDownloadedModels()
    }

    // MARK: - 下载（带真实进度）

    private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate {
        var onProgress: ((Double) -> Void)?
        var continuation: CheckedContinuation<URL, Error>?

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            guard totalBytesExpectedToWrite > 0 else { return }
            onProgress?(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {
            // 临时文件回调返回后会被系统删掉，先挪到自己的临时路径。
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("wensheng-model-\(UUID().uuidString).gz")
            do {
                try FileManager.default.moveItem(at: location, to: dest)
                continuation?.resume(returning: dest)
            } catch {
                continuation?.resume(throwing: error)
            }
            continuation = nil
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error {
                continuation?.resume(throwing: error)
                continuation = nil
            }
        }
    }

    private nonisolated static func downloadData(from url: URL, onProgress: @escaping (Double) -> Void) async throws -> Data {
        let delegate = DownloadDelegate()
        delegate.onProgress = onProgress
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let fileURL = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
            delegate.continuation = cont
            session.downloadTask(with: url).resume()
        }
        defer { try? FileManager.default.removeItem(at: fileURL) }
        return try Data(contentsOf: fileURL)
    }

    // MARK: - gzip 解压（Compression 框架，COMPRESSION_ZLIB 吃的是裸 deflate 流）

    private nonisolated static func gunzip(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count > 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else {
            throw NSError(domain: "ModelDownload", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: "下载到的不是 gzip 文件"])
        }
        let flags = bytes[3]
        var offset = 10
        if flags & 0x04 != 0 { // FEXTRA
            guard offset + 2 <= bytes.count else { throw gunzipError() }
            let extraLen = Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
            offset += 2 + extraLen
        }
        if flags & 0x08 != 0 { // FNAME
            while offset < bytes.count, bytes[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 0x10 != 0 { // FCOMMENT
            while offset < bytes.count, bytes[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 0x02 != 0 { offset += 2 } // FHCRC

        // 尾部 8 字节：CRC32 + ISIZE（解压后大小，小端）。
        let trailerStart = bytes.count - 8
        guard offset < trailerStart else { throw gunzipError() }
        let isize = Int(bytes[trailerStart + 4])
            | (Int(bytes[trailerStart + 5]) << 8)
            | (Int(bytes[trailerStart + 6]) << 16)
            | (Int(bytes[trailerStart + 7]) << 24)
        guard isize > 0 else { throw gunzipError() }

        let deflate = Array(bytes[offset..<trailerStart])
        var output = [UInt8](repeating: 0, count: isize)
        let decoded = deflate.withUnsafeBufferPointer { src in
            output.withUnsafeMutableBufferPointer { dst in
                compression_decode_buffer(dst.baseAddress!, isize,
                                          src.baseAddress!, deflate.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard decoded == isize else {
            throw NSError(domain: "ModelDownload", code: -3,
                          userInfo: [NSLocalizedDescriptionKey: "gzip 解压失败（\(decoded)/\(isize) 字节）"])
        }
        return Data(output)
    }

    private nonisolated static func gunzipError() -> NSError {
        NSError(domain: "ModelDownload", code: -2,
                userInfo: [NSLocalizedDescriptionKey: "gzip 文件头损坏"])
    }
}
