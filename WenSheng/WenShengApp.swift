import SwiftUI
import SwiftData

@main
struct WenShengApp: App {
    @StateObject private var recorder = AudioRecorderService()
    @StateObject private var modelManager = ModelDownloadManager()
    @StateObject private var queueManager = TranscriptionQueueManager()
    @StateObject private var aiService = AIService()

    var sharedModelContainer: ModelContainer = {
        let schema = Schema([
            RecordingItem.self,
            TranscriptSegment.self,
            ActionItem.self,
            AIAnalysisRecord.self,
            BookmarkMarker.self
        ])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
        do {
            return try ModelContainer(for: schema, configurations: [config])
        } catch {
            fatalError("Could not create ModelContainer: \(error)")
        }
    }()

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(recorder)
                .environmentObject(modelManager)
                .environmentObject(queueManager)
                .environmentObject(aiService)
        }
        .modelContainer(sharedModelContainer)
    }
}
