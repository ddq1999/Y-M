import Foundation
import SwiftData
import Combine

/// High-frequency playback clock separated from `AudioPlayerService`.
/// Keeping `currentTime` out of `AudioPlayerService` prevents `SearchView`, `HomeView`,
/// `LibraryView`, and `RootView` from re-rendering every 0.25s while audio is playing.
@MainActor
final class PlaybackClock: ObservableObject {
    static let shared = PlaybackClock()

    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var syncAnchorTime: TimeInterval = 0
    @Published var syncAnchorDate: Date = Date()

    private init() {}

    func reset() {
        currentTime = 0
        duration = 0
        syncAnchorTime = 0
        syncAnchorDate = Date()
    }

    func update(time: TimeInterval, duration newDuration: TimeInterval? = nil) {
        currentTime = time
        syncAnchorTime = time
        syncAnchorDate = Date()
        if let d = newDuration, d.isFinite && d > 0, abs(d - duration) > 0.35 {
            duration = d
        }
    }

    func anchor(at time: TimeInterval) {
        syncAnchorTime = time
        syncAnchorDate = Date()
    }
}

/// In-memory O(1) mirror of favorite UIDs + single global playlist-picker trigger.
/// Eliminates per-row `@Query` and per-row `.sheet(...)` inside `SongRowView`,
/// keeping 100+ item search lists locked at 120fps without blocking sheet presentation.
@MainActor
final class LibraryStateStore: ObservableObject {
    static let shared = LibraryStateStore()

    @Published private(set) var favoriteUIDs: Set<String> = []
    @Published var songForPlaylistPicker: Song?

    private var modelContext: ModelContext?

    private init() {}

    func attachModelContext(_ context: ModelContext) {
        self.modelContext = context
        reloadFavorites()
    }

    func reloadFavorites() {
        guard let ctx = modelContext else { return }
        let desc = FetchDescriptor<FavoriteSong>()
        if let rows = try? ctx.fetch(desc) {
            favoriteUIDs = Set(rows.map(\.uid))
        }
    }

    func isFavorite(_ uid: String) -> Bool {
        favoriteUIDs.contains(uid)
    }

    func toggleFavorite(_ song: Song) {
        guard let ctx = modelContext else { return }
        let uid = song.uid
        let desc = FetchDescriptor<FavoriteSong>(predicate: #Predicate { $0.uid == uid })
        if let existing = try? ctx.fetch(desc).first {
            ctx.delete(existing)
            favoriteUIDs.remove(uid)
        } else {
            ctx.insert(FavoriteSong(song: song))
            favoriteUIDs.insert(uid)
        }
        try? ctx.save()
    }

    func add(_ song: Song, to playlist: UserPlaylist) {
        guard let ctx = modelContext else { return }
        let nextOrder = (playlist.tracks.map(\.orderIndex).max() ?? -1) + 1
        let track = PlaylistTrack(song: song, orderIndex: nextOrder, playlist: playlist)
        ctx.insert(track)
        try? ctx.save()
        DownloadManager.shared.toastMessage = "已添加到歌单「\(playlist.name)」"
    }
}
