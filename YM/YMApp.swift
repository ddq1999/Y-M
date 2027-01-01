import SwiftUI
import SwiftData
import UIKit

final class YMAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        application.beginReceivingRemoteControlEvents()
        return true
    }
}

@main
struct YMApp: App {
    @UIApplicationDelegateAdaptor(YMAppDelegate.self) private var appDelegate
    @StateObject private var sourceService = LenoSourceService.shared
    @StateObject private var player = AudioPlayerService.shared
    @StateObject private var downloads = DownloadManager.shared
    @StateObject private var libraryStore = LibraryStateStore.shared

    var sharedModelContainer: ModelContainer = {
        let schema = Schema([
            FavoriteSong.self,
            PlayHistoryItem.self,
            UserPlaylist.self,
            PlaylistTrack.self,
            DownloadedTrack.self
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
            RootView()
                .environmentObject(sourceService)
                .environmentObject(player)
                .environmentObject(downloads)
                .environmentObject(libraryStore)
                .tint(Color(red: 0.98, green: 0.24, blue: 0.36))
                .onOpenURL { _ in
                    if player.currentSong != nil {
                        player.isNowPlayingPresented = true
                    }
                }
                .task {
                    let ctx = sharedModelContainer.mainContext
                    player.attachModelContext(ctx)
                    downloads.attachModelContext(ctx)
                    libraryStore.attachModelContext(ctx)
                    await sourceService.bootstrap()
                    // Silent background check for hot-updated sources.bin
                    await sourceService.checkForUpdates(autoInstall: false)
                }
        }
        .modelContainer(sharedModelContainer)
    }
}
