import SwiftUI
import SwiftData

struct LibraryView: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var player: AudioPlayerService
    @EnvironmentObject private var downloads: DownloadManager

    @Query(sort: \FavoriteSong.addedAt, order: .reverse) private var favorites: [FavoriteSong]
    @Query(sort: \UserPlaylist.createdAt, order: .reverse) private var playlists: [UserPlaylist]
    @Query(sort: \DownloadedTrack.downloadedAt, order: .reverse) private var downloaded: [DownloadedTrack]
    @Query(sort: \PlayHistoryItem.playedAt, order: .reverse) private var history: [PlayHistoryItem]

    @State private var showNewPlaylistAlert = false
    @State private var newPlaylistName = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        songListPage(title: "我喜欢的音乐", songs: favorites.compactMap(\.song))
                    } label: {
                        Label("我喜欢的音乐（\(favorites.count)）", systemImage: "heart.fill")
                    }

                    NavigationLink {
                        downloadsPage
                    } label: {
                        Label("已下载（\(downloaded.count)）", systemImage: "arrow.down.circle.fill")
                    }

                    NavigationLink {
                        songListPage(title: "最近播放", songs: history.compactMap(\.song))
                    } label: {
                        Label("最近播放（\(history.count)）", systemImage: "clock.fill")
                    }
                }

                Section {
                    if playlists.isEmpty {
                        Text("还没有自建歌单，点击右上角「+」创建")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(playlists) { pl in
                            NavigationLink {
                                playlistDetailPage(pl)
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
                        .onDelete { offsets in
                            for idx in offsets { modelContext.delete(playlists[idx]) }
                            try? modelContext.save()
                        }
                    }
                } header: {
                    Text("我的歌单")
                }

                Section { Color.clear.frame(height: 80) }
                    .listRowBackground(Color.clear)
            }
            .navigationTitle("资料库")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        newPlaylistName = ""
                        showNewPlaylistAlert = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .alert("新建歌单", isPresented: $showNewPlaylistAlert) {
                TextField("歌单名称", text: $newPlaylistName)
                Button("取消", role: .cancel) {}
                Button("创建") {
                    let trimmed = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    modelContext.insert(UserPlaylist(name: trimmed))
                    try? modelContext.save()
                }
            }
        }
    }

    private func songListPage(title: String, songs: [Song]) -> some View {
        List {
            if songs.isEmpty {
                ContentUnavailableView("暂无歌曲", systemImage: "music.note")
            } else {
                ForEach(songs) { song in
                    SongRowView(song: song, isActive: player.currentSong?.uid == song.uid) {
                        player.play(song: song, inQueue: songs)
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(title)
    }

    private func playlistDetailPage(_ playlist: UserPlaylist) -> some View {
        let sortedTracks = playlist.tracks.sorted { $0.orderIndex < $1.orderIndex }
        let songs = sortedTracks.compactMap(\.song)
        return List {
            if songs.isEmpty {
                ContentUnavailableView("歌单还是空的", systemImage: "music.note.list", description: Text("在搜索结果点击「⋯」添加到此歌单"))
            } else {
                ForEach(sortedTracks) { track in
                    if let song = track.song {
                        SongRowView(song: song, isActive: player.currentSong?.uid == song.uid) {
                            player.play(song: song, inQueue: songs)
                        }
                    }
                }
                .onDelete { offsets in
                    for idx in offsets { modelContext.delete(sortedTracks[idx]) }
                    try? modelContext.save()
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(playlist.name)
    }

    private var downloadsPage: some View {
        let songs = downloaded.compactMap(\.song)
        return List {
            if downloaded.isEmpty {
                ContentUnavailableView("还没有离线歌曲", systemImage: "arrow.down.circle")
            } else {
                ForEach(downloaded) { item in
                    if let song = item.song {
                        SongRowView(song: song, isActive: player.currentSong?.uid == song.uid) {
                            player.play(song: song, inQueue: songs)
                        }
                    }
                }
                .onDelete { offsets in
                    for idx in offsets { downloads.delete(track: downloaded[idx]) }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("已下载")
    }
}
