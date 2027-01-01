import SwiftUI
import SwiftData

struct SongRowView: View {
    let song: Song
    var showSourceBadge: Bool = true
    var isActive: Bool = false
    var onTap: () -> Void

    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var player: AudioPlayerService
    @EnvironmentObject private var downloads: DownloadManager
    @Query private var favorites: [FavoriteSong]
    @Query private var playlists: [UserPlaylist]
    @State private var showPlaylistPicker = false

    private var isFavorite: Bool {
        favorites.contains(where: { $0.uid == song.uid })
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                coverArt
                    .frame(width: 50, height: 50)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(alignment: .center) {
                        if isActive {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.black.opacity(0.45))
                            Image(systemName: "waveform")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.white)
                                .symbolEffect(.variableColor.iterative.dimInactiveLayers)
                        }
                    }

                VStack(alignment: .leading, spacing: 3) {
                    Text(song.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text(song.artist)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        if !song.album.isEmpty {
                            Text("· \(song.album)")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }

                    HStack(spacing: 5) {
                        if showSourceBadge {
                            Text(song.sourceDisplayName)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.14), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                        Text(song.qualityBadge)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                song.isLossless
                                    ? Color.accentColor.opacity(0.16)
                                    : Color.secondary.opacity(0.10),
                                in: Capsule()
                            )
                            .foregroundStyle(song.isLossless ? Color.accentColor : .secondary)

                        if downloads.isDownloaded(song.uid) {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer(minLength: 4)

                if let progress = downloads.activeDownloads[song.uid] {
                    ProgressView(value: progress)
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                } else {
                    Menu {
                        Button {
                            player.playNextInsert(song)
                        } label: {
                            Label("下一首播放", systemImage: "text.insert")
                        }
                        Button {
                            player.appendToQueue(song)
                        } label: {
                            Label("加入待播清单", systemImage: "text.append")
                        }
                        Divider()
                        Button {
                            toggleFavorite()
                        } label: {
                            Label(isFavorite ? "取消喜欢" : "喜欢", systemImage: isFavorite ? "heart.slash" : "heart")
                        }
                        Button {
                            showPlaylistPicker = true
                        } label: {
                            Label("添加到歌单…", systemImage: "text.badge.plus")
                        }
                        Button {
                            Task { await downloads.download(song: song) }
                        } label: {
                            Label("离线下载", systemImage: "arrow.down.circle")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                }
            }
            .contentShape(Rectangle())
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showPlaylistPicker) {
            NavigationStack {
                List {
                    if playlists.isEmpty {
                        ContentUnavailableView("还没有歌单", systemImage: "music.note.list", description: Text("可在「资料库」中创建歌单"))
                    } else {
                        ForEach(playlists) { pl in
                            Button {
                                addToPlaylist(pl)
                                showPlaylistPicker = false
                            } label: {
                                Label(pl.name, systemImage: "music.note.list")
                            }
                        }
                    }
                }
                .navigationTitle("添加到歌单")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showPlaylistPicker = false }
                    }
                }
            }
            .presentationDetents([.medium])
        }
    }

    @ViewBuilder
    private var coverArt: some View {
        if let url = URL(string: song.coverURL), !song.coverURL.isEmpty {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    placeholderCover
                }
            }
        } else {
            placeholderCover
        }
    }

    private var placeholderCover: some View {
        ZStack {
            LinearGradient(
                colors: [Color.accentColor.opacity(0.35), Color.purple.opacity(0.25)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "music.note")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
        }
    }

    private func toggleFavorite() {
        let uid = song.uid
        let desc = FetchDescriptor<FavoriteSong>(predicate: #Predicate { $0.uid == uid })
        if let existing = try? modelContext.fetch(desc).first {
            modelContext.delete(existing)
        } else {
            modelContext.insert(FavoriteSong(song: song))
        }
        try? modelContext.save()
    }

    private func addToPlaylist(_ playlist: UserPlaylist) {
        let nextOrder = (playlist.tracks.map(\.orderIndex).max() ?? -1) + 1
        let track = PlaylistTrack(song: song, orderIndex: nextOrder, playlist: playlist)
        modelContext.insert(track)
        try? modelContext.save()
    }
}
