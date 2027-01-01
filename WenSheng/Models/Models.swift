import Foundation
import SwiftData

enum AIProviderType: String, CaseIterable, Codable, Identifiable {
    case openai = "OpenAI"
    case gemini = "Gemini 原生"
    case custom = "第三方兼容"

    var id: String { rawValue }
}

enum AnalysisTemplate: String, CaseIterable, Codable, Identifiable {
    case meeting = "会议纪要"
    case interview = "访谈整理"
    case todo = "待办清单"

    var id: String { rawValue }

    var systemPrompt: String {
        switch self {
        case .meeting:
            return "你是一个专业的中文会议记录助手。请根据提供的录音转写文本，提炼出：1) 核心结论（3-5条）；2) 关键讨论点；3) 后续行动项（含负责人与时间）。使用清晰的 Markdown 格式输出。"
        case .interview:
            return "你是一个深度访谈整理助手。请根据录音文本，提炼受访者的核心观点、金句摘录以及主题脉络，使用清晰的 Markdown 格式输出。"
        case .todo:
            return "请从以下录音文本中提取所有明确的承诺、待办事项和下一步计划，每行以 '- [ ] ' 开头列出。"
        }
    }
}

enum OfflineModelID: String, CaseIterable, Identifiable {
    case zh = "tinyasr-zh-int4"
    case en = "tinyasr-en-int4"
    case vad = "silero-vad"
    case lid = "tinylid"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .zh: return "简体中文 (TinyASR INT4)"
        case .en: return "English (未接入)"
        case .vad: return "Silero-VAD 人声检测"
        case .lid: return "TinyLID 自动语种识别 (未接入)"
        }
    }

    var sizeMB: Double {
        switch self {
        case .zh: return 35.5
        case .en: return 34.8
        case .vad: return 2.1
        case .lid: return 4.0
        }
    }

    /// 是否已接入真下载。当前只做中文 + VAD；英文是 en-ru-uk 合包，等中文跑通再加。
    var isAvailable: Bool {
        self == .zh || self == .vad
    }

    /// 官方模型地址（Hugging Face TelegramMessenger/TinyASR 的 models.json，version 10）。
    /// 下载的是 .gz，落盘前要解压。
    var downloadURL: URL? {
        switch self {
        case .zh:
            return URL(string: "https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models/zh.tzf.gz")
        case .vad:
            return URL(string: "https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models/silero_vad.onnx.gz")
        case .en, .lid:
            return nil
        }
    }

    /// 解压后在 TinyASRModels 目录里的文件名，桥接层按这个名字加载。
    var localFileName: String {
        switch self {
        case .zh: return "zh.tzf"
        case .en: return "en-ru-uk.tzf"
        case .vad: return "silero_vad.onnx"
        case .lid: return "tinylid.bin"
        }
    }
}

@Model
final class RecordingItem {
    var id: UUID
    var title: String
    var createdAt: Date
    var duration: TimeInterval
    var audioFileName: String?
    var languageCode: String
    var isStarred: Bool
    var isAudioCleaned: Bool
    var transcriptEdited: Bool
    var waveformSamples: [Float]

    @Relationship(deleteRule: .cascade) var segments: [TranscriptSegment]
    @Relationship(deleteRule: .cascade) var bookmarks: [BookmarkMarker]
    @Relationship(deleteRule: .cascade) var analyses: [AIAnalysisRecord]
    @Relationship(deleteRule: .cascade) var todos: [ActionItem]

    init(
        title: String,
        createdAt: Date = Date(),
        duration: TimeInterval = 0,
        audioFileName: String? = nil,
        languageCode: String = "zh",
        isStarred: Bool = false
    ) {
        self.id = UUID()
        self.title = title
        self.createdAt = createdAt
        self.duration = duration
        self.audioFileName = audioFileName
        self.languageCode = languageCode
        self.isStarred = isStarred
        self.isAudioCleaned = false
        self.transcriptEdited = false
        self.waveformSamples = []
        self.segments = []
        self.bookmarks = []
        self.analyses = []
        self.todos = []
    }

    var fullTranscript: String {
        segments
            .sorted { $0.startTime < $1.startTime }
            .map { "[\(formatTime($0.startTime))] \($0.text)" }
            .joined(separator: "\n")
    }

    var audioFileURL: URL? {
        guard let name = audioFileName else { return nil }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("Recordings", isDirectory: true).appendingPathComponent(name)
    }
}

@Model
final class TranscriptSegment {
    var id: UUID
    var startTime: TimeInterval
    var endTime: TimeInterval
    var text: String
    var isMarked: Bool

    init(startTime: TimeInterval, endTime: TimeInterval, text: String, isMarked: Bool = false) {
        self.id = UUID()
        self.startTime = startTime
        self.endTime = endTime
        self.text = text
        self.isMarked = isMarked
    }
}

@Model
final class BookmarkMarker {
    var id: UUID
    var timestamp: TimeInterval
    var note: String

    init(timestamp: TimeInterval, note: String = "重点标记") {
        self.id = UUID()
        self.timestamp = timestamp
        self.note = note
    }
}

@Model
final class AIAnalysisRecord {
    var id: UUID
    var templateRaw: String
    var contentMarkdown: String
    var updatedAt: Date

    init(template: AnalysisTemplate, contentMarkdown: String) {
        self.id = UUID()
        self.templateRaw = template.rawValue
        self.contentMarkdown = contentMarkdown
        self.updatedAt = Date()
    }
}

@Model
final class ActionItem {
    var id: UUID
    var title: String
    var isCompleted: Bool
    var syncedToReminders: Bool

    init(title: String, isCompleted: Bool = false, syncedToReminders: Bool = false) {
        self.id = UUID()
        self.title = title
        self.isCompleted = isCompleted
        self.syncedToReminders = syncedToReminders
    }
}

func formatTime(_ seconds: TimeInterval) -> String {
    let mins = Int(seconds) / 60
    let secs = Int(seconds) % 60
    return String(format: "%02d:%02d", mins, secs)
}
