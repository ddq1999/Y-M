import SwiftUI
import SwiftData

struct RootView: View {
    @EnvironmentObject private var player: AudioPlayerService
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var libraryStore: LibraryStateStore
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var selectedTab: Tab = .home

    enum Tab: Hashable {
        case home
        case search
        case library
        case settings
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                SwiftUI.Tab("现在就听", systemImage: "play.circle.fill", value: .home) {
                    HomeView(onGoSearch: { selectedTab = .search })
                }
                SwiftUI.Tab("搜索", systemImage: "magnifyingglass", value: .search, role: .search) {
                    SearchView()
                }
                SwiftUI.Tab("资料库", systemImage: "music.note.list", value: .library) {
                    LibraryView()
                }
                SwiftUI.Tab("设置", systemImage: "gearshape.fill", value: .settings) {
                    SettingsView()
                }
            }
            .tabViewStyle(.sidebarAdaptable)

            // Floating mini player bar positioned cleanly above tab bar on iPhone / centered on iPad
            VStack(spacing: 8) {
                if let toast = downloads.toastMessage {
                    Text(toast)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color.black.opacity(0.75), in: Capsule())
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .task(id: toast) {
                            try? await Task.sleep(for: .seconds(2.2))
                            withAnimation { downloads.toastMessage = nil }
                        }
                }
                MiniPlayerBar()
            }
            .padding(.bottom, sizeClass == .regular ? 18 : 58)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: player.currentSong != nil)
        }
        .sheet(isPresented: $player.isNowPlayingPresented) {
            NowPlayingView()
                .presentationDragIndicator(.hidden)
        }
        .sheet(item: $libraryStore.songForPlaylistPicker) { song in
            GlobalPlaylistPickerSheet(song: song)
        }
    }
}

private struct GlobalPlaylistPickerSheet: View {
    let song: Song
    @EnvironmentObject private var libraryStore: LibraryStateStore
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \UserPlaylist.createdAt, order: .reverse) private var playlists: [UserPlaylist]

    var body: some View {
        NavigationStack {
            List {
                if playlists.isEmpty {
                    ContentUnavailableView(
                        "还没有歌单",
                        systemImage: "music.note.list",
                        description: Text("可在「资料库」右上角「+」创建歌单")
                    )
                } else {
                    ForEach(playlists) { pl in
                        Button {
                            libraryStore.add(song, to: pl)
                            dismiss()
                        } label: {
                            Label {
                                VStack(alignment: .leading) {
                                    Text(pl.name)
                                    Text("\(pl.tracks.count) 首歌曲")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "music.note.list")
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                }
            }
            .navigationTitle("添加到歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
