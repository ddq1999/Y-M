import SwiftUI

/// Ultra-lightweight song list row engineered for 120fps scrolling on 100+ search results.
/// - ZERO `@Query` per row (no SQLite fetch storm during scroll).
/// - ZERO `.sheet(...)` per row (single global sheet lives on `RootView`, eliminating presentation conflicts).
/// - ZERO `AudioPlayerService` / `PlaybackClock` subscription (immune to 4Hz progress ticks).
/// - Pure O(1) in-memory lookups for downloaded/favorite badges.
struct SongRowView: View {
    let song: Song
    var showSourceBadge: Bool = true
    var isActive: Bool = false
    var onTap: () -> Void

    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var libraryStore: LibraryStateStore

    private var isFavorite: Bool {
        libraryStore.isFavorite(song.uid)
    }

    var body: some View {
        HStack(spacing: 12) {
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
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let progress = downloads.activeDownloads[song.uid] {
                ProgressView(value: progress)
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                    .frame(width: 32, height: 32)
            } else {
                Menu {
                    Button {
                        AudioPlayerService.shared.playNextInsert(song)
                    } label: {
                        Label("下一首播放", systemImage: "text.insert")
                    }
                    Button {
                        AudioPlayerService.shared.appendToQueue(song)
                    } label: {
                        Label("加入待播清单", systemImage: "text.append")
                    }
                    Divider()
                    Button {
                        libraryStore.toggleFavorite(song)
                    } label: {
                        Label(isFavorite ? "取消喜欢" : "喜欢", systemImage: isFavorite ? "heart.slash" : "heart")
                    }
                    Button {
                        libraryStore.songForPlaylistPicker = song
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
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var coverArt: some View {
        if let url = URL(string: song.coverURL), !song.coverURL.isEmpty {
            AsyncImage(url: url, transaction: Transaction(animation: nil)) { phase in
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
}
