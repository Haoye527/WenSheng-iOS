import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct RecordingsListView: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var recorder: AudioRecorderService
    @EnvironmentObject private var modelManager: ModelDownloadManager
    @EnvironmentObject private var queueManager: TranscriptionQueueManager

    @Query(sort: \RecordingItem.createdAt, order: .reverse) private var recordings: [RecordingItem]
    @Binding var showRecorderSheet: Bool

    @State private var searchText = ""
    @State private var showImporter = false

    private var filteredRecordings: [RecordingItem] {
        guard !searchText.isEmpty else { return recordings }
        return recordings.filter {
            $0.title.localizedCaseInsensitiveContains(searchText) ||
            $0.fullTranscript.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottomTrailing) {
                List {
                    if filteredRecordings.isEmpty {
                        ContentUnavailableView(
                            "还没有语音记录",
                            systemImage: "waveform",
                            description: Text("点击右下角「开始录音」或右上角导入音频文件")
                        )
                    } else {
                        ForEach(filteredRecordings) { item in
                            NavigationLink(destination: RecordingDetailView(recording: item)) {
                                RecordingRowCard(item: item)
                            }
                            .swipeActions(edge: .leading) {
                                Button {
                                    item.isStarred.toggle()
                                } label: {
                                    Label(item.isStarred ? "取消标星" : "标星", systemImage: item.isStarred ? "star.slash" : "star.fill")
                                }
                                .tint(.yellow)
                            }
                            .swipeActions(edge: .trailing, role: .destructive) {
                                Button(role: .destructive) {
                                    modelContext.delete(item)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                            .contextMenu {
                                Button {
                                    UIPasteboard.general.string = item.fullTranscript
                                } label: {
                                    Label("复制全文", systemImage: "doc.on.doc")
                                }
                                Button {
                                    item.isStarred.toggle()
                                } label: {
                                    Label(item.isStarred ? "取消标星" : "标星重点", systemImage: "star")
                                }
                                Button(role: .destructive) {
                                    modelContext.delete(item)
                                } label: {
                                    Label("删除记录", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .searchable(text: $searchText, prompt: "搜索标题或原话...")

                // v2.0 Thumb-zone floating record capsule
                Button {
                    showRecorderSheet = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "mic.fill")
                        Text("开始录音")
                            .fontWeight(.semibold)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 13)
                    .background(.red.gradient, in: Capsule())
                    .foregroundStyle(.white)
                    .shadow(color: .red.opacity(0.35), radius: 10, y: 5)
                }
                .padding(.trailing, 20)
                .padding(.bottom, queueManager.isBusy ? 82 : 20)
            }
            .navigationTitle("闻声")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showImporter = true
                    } label: {
                        Label("导入", systemImage: "square.and.arrow.down")
                    }
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.audio],
                allowsMultipleSelection: false
            ) { result in
                guard case .success(let urls) = result, let url = urls.first else { return }
                if let imported = try? recorder.importAudio(from: url) {
                    let title = url.deletingPathExtension().lastPathComponent
                    let item = RecordingItem(
                        title: title,
                        duration: imported.duration,
                        audioFileName: imported.fileName,
                        languageCode: "zh"
                    )
                    modelContext.insert(item)
                    queueManager.enqueue(item: item, modelManager: modelManager)
                }
            }
        }
    }
}

struct RecordingRowCard: View {
    let item: RecordingItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(item.title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                if item.isStarred {
                    Image(systemName: "star.fill")
                        .font(.caption)
                        .foregroundStyle(.yellow)
                }
                Text(formatTime(item.duration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Text(item.segments.first?.text ?? "等待离线转写...")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            HStack(spacing: 8) {
                Text(item.createdAt, style: .date)
                Text("·")
                Text(item.languageCode.uppercased())
                if !item.bookmarks.isEmpty {
                    Label("\(item.bookmarks.count) 处标记", systemImage: "bookmark.fill")
                        .foregroundStyle(.orange)
                }
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
    }
}
