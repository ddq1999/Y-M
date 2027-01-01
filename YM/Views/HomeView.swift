import SwiftUI
import SwiftData

struct HomeView: View {
    var onGoSearch: () -> Void

    @EnvironmentObject private var sourceService: LenoSourceService
    @EnvironmentObject private var player: AudioPlayerService
    @Query(sort: \PlayHistoryItem.playedAt, order: .reverse) private var history: [PlayHistoryItem]
    @Query(sort: \FavoriteSong.addedAt, order: .reverse) private var favorites: [FavoriteSong]

    private let hotKeywords = ["周杰伦", "陈奕迅", "林俊杰", "Taylor Swift", "邓紫棋", "米津玄師"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    // Status / Hot update hero banner
                    engineStatusCard

                    // Quick search chips
                    VStack(alignment: .leading, spacing: 12) {
                        Text("发现好音乐")
                            .font(.title2.weight(.bold))
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(hotKeywords, id: \.self) { kw in
                                    Button {
                                        onGoSearch()
                                        NotificationCenter.default.post(name: .ymQuickSearch, object: kw)
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: "magnifyingglass")
                                                .font(.caption)
                                            Text(kw)
                                                .font(.subheadline.weight(.medium))
                                        }
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 9)
                                        .background(Color.secondary.opacity(0.12), in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    // Recently Played carousel
                    let recentSongs = history.prefix(12).compactMap(\.song)
                    if !recentSongs.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("最近播放")
                                .font(.title2.weight(.bold))
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 14) {
                                    ForEach(recentSongs) { song in
                                        Button {
                                            player.play(song: song, inQueue: recentSongs)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 6) {
                                                artworkCard(urlString: song.coverURL)
                                                    .frame(width: 148, height: 148)
                                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                                    .shadow(color: .black.opacity(0.14), radius: 8, y: 4)
                                                Text(song.name)
                                                    .font(.subheadline.weight(.semibold))
                                                    .lineLimit(1)
                                                Text(song.artist)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                            .frame(width: 148, alignment: .leading)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }

                    // Favorites Preview
                    let favSongs = favorites.prefix(10).compactMap(\.song)
                    if !favSongs.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("我的喜欢")
                                .font(.title2.weight(.bold))
                            ForEach(favSongs) { song in
                                SongRowView(song: song, isActive: player.currentSong?.uid == song.uid) {
                                    player.play(song: song, inQueue: favSongs)
                                }
                                Divider().padding(.leading, 62)
                            }
                        }
                    } else if recentSongs.isEmpty {
                        ContentUnavailableView(
                            "开始你的音乐之旅",
                            systemImage: "music.quarternote.3",
                            description: Text("点击底部「搜索」，聚合查找酷我、网易云、酷狗、QQ 音乐的无损歌曲。")
                        )
                        .padding(.top, 28)
                    }

                    Spacer().frame(height: 110)
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
            }
            .navigationTitle("现在就听")
        }
    }

    private var engineStatusCard: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.98, green: 0.24, blue: 0.36), Color(red: 0.56, green: 0.16, blue: 0.55)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 56, height: 56)
                Image(systemName: "waveform.and.magnifyingglass")
                    .font(.title2)
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Y M · 多源无损引擎")
                    .font(.headline)
                Text(sourceService.statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let newVer = sourceService.updateAvailableVersion {
                    Button {
                        Task { await sourceService.performUpdateNow() }
                    } label: {
                        Text("发现新音源 v\(newVer) · 点击热更新")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer()
        }
        .padding(14)
        .background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @ViewBuilder
    private func artworkCard(urlString: String) -> some View {
        if let url = URL(string: urlString), !urlString.isEmpty {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    placeholder
                }
            }
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [Color.accentColor.opacity(0.45), Color.indigo.opacity(0.35)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "music.note")
                .font(.largeTitle)
                .foregroundStyle(.white.opacity(0.8))
        }
    }
}

extension Notification.Name {
    static let ymQuickSearch = Notification.Name("ymQuickSearch")
}
