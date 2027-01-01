import SwiftUI
import SwiftData

struct NowPlayingView: View {
    @EnvironmentObject private var player: AudioPlayerService
    @EnvironmentObject private var downloads: DownloadManager
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Query private var favorites: [FavoriteSong]

    @State private var showLyrics = false
    @State private var showQueue = false
    @State private var artworkDragOffset: CGFloat = 0

    private var song: Song? { player.currentSong }
    private var isFavorite: Bool {
        guard let uid = song?.uid else { return false }
        return favorites.contains(where: { $0.uid == uid })
    }

    var body: some View {
        ZStack {
            AnimatedMeshBackground(palette: player.palette)

            VStack(spacing: 0) {
                // Grabber
                Capsule()
                    .fill(Color.white.opacity(0.38))
                    .frame(width: 40, height: 5)
                    .padding(.top, 10)
                    .padding(.bottom, 6)

                if let banner = player.errorBanner {
                    Text(banner)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Color.red.opacity(0.58), in: Capsule())
                        .padding(.bottom, 6)
                        .transition(.move(edge: .top).combined(with: .opacity))
                } else if let info = player.infoBanner {
                    Text(info)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.20), in: Capsule())
                        .padding(.bottom, 6)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                if sizeClass == .regular {
                    // iPad Apple Music Split Layout: Artwork + Controls on left, Lyrics on right
                    HStack(spacing: 36) {
                        controlsPane
                            .frame(maxWidth: 440)
                        LyricsView()
                            .frame(maxWidth: .infinity)
                    }
                    .padding(.horizontal, 36)
                    .padding(.bottom, 24)
                } else {
                    // iPhone Layout: Smooth toggle between Artwork and Full-Screen Lyrics
                    if showLyrics {
                        miniHeader
                            .padding(.horizontal, 24)
                            .padding(.top, 4)
                        LyricsView()
                            .transition(.opacity.combined(with: .scale(scale: 0.97)))
                        compactControls
                            .padding(.horizontal, 26)
                            .padding(.bottom, 16)
                    } else {
                        controlsPane
                            .padding(.horizontal, 26)
                            .padding(.bottom, 18)
                    }
                }
            }
            .animation(.easeInOut(duration: 0.25), value: player.errorBanner)
            .animation(.easeInOut(duration: 0.25), value: player.infoBanner)
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showQueue) {
            queueSheet
        }
    }

    private var miniHeader: some View {
        HStack(spacing: 12) {
            artworkImageView
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .shadow(color: .black.opacity(0.28), radius: 6, y: 3)
                .onTapGesture {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                        showLyrics = false
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(song?.name ?? "")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(song?.artist ?? "")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
            }
            Spacer()
            Button { toggleFavorite() } label: {
                Image(systemName: isFavorite ? "star.fill" : "star")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 34, height: 34)
                    .background(Color.white.opacity(0.14), in: Circle())
            }
        }
    }

    private var controlsPane: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 12)

            artworkImageView
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .shadow(color: .black.opacity(player.isPlaying ? 0.48 : 0.25), radius: player.isPlaying ? 30 : 12, y: player.isPlaying ? 18 : 6)
                .scaleEffect(player.isPlaying ? 1.0 : 0.86)
                .offset(x: artworkDragOffset)
                .animation(.spring(response: 0.46, dampingFraction: 0.74), value: player.isPlaying)
                .animation(.spring(response: 0.35, dampingFraction: 0.8), value: artworkDragOffset)
                .gesture(
                    DragGesture(minimumDistance: 24)
                        .onChanged { val in
                            if abs(val.translation.width) > abs(val.translation.height) {
                                artworkDragOffset = val.translation.width * 0.35
                            }
                        }
                        .onEnded { val in
                            let dx = val.translation.width
                            artworkDragOffset = 0
                            if dx < -65 {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                player.playNext()
                            } else if dx > 65 {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                player.playPrevious()
                            }
                        }
                )
                .padding(.horizontal, 4)

            Spacer(minLength: 24)

            // Title, Artist, Favorite, Download
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(song?.name ?? "未在播放")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(song?.artist ?? "")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                }
                Spacer()
                Button { toggleFavorite() } label: {
                    Image(systemName: isFavorite ? "star.fill" : "star")
                        .font(.title3)
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Color.white.opacity(0.14), in: Circle())
                }
                if let song {
                    Button {
                        Task { await downloads.download(song: song) }
                    } label: {
                        Image(systemName: downloads.isDownloaded(song.uid) ? "arrow.down.circle.fill" : "arrow.down")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(Color.white.opacity(0.14), in: Circle())
                    }
                }
            }

            // Quality pill
            if let song {
                HStack(spacing: 8) {
                    Label(song.qualityBadge, systemImage: song.isLossless ? "waveform.circle.fill" : "music.note")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.88))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.14), in: Capsule())
                    Text(song.sourceDisplayName)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.68))
                    if StreamCacheManager.shared.cachedFileURL(for: song) != nil || downloads.isDownloaded(song.uid) {
                        Label("已缓存", systemImage: "bolt.fill")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white.opacity(0.68))
                    }
                    Spacer()
                }
                .padding(.top, 8)
            }

            // Apple Music elastic scrubber
            AppleMusicScrubber(
                currentTime: player.currentTime,
                duration: player.duration,
                isBuffering: player.isBuffering,
                onSeek: { player.seek(to: $0) }
            )
            .padding(.top, 16)

            // Playback Buttons
            transportButtons
                .padding(.top, 18)

            // Bottom utility bar
            bottomToolbar
                .padding(.top, 20)
        }
    }

    private var compactControls: some View {
        VStack(spacing: 12) {
            AppleMusicScrubber(
                currentTime: player.currentTime,
                duration: player.duration,
                isBuffering: player.isBuffering,
                onSeek: { player.seek(to: $0) }
            )
            transportButtons
            bottomToolbar
        }
    }

    private var transportButtons: some View {
        HStack(spacing: 42) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.playPrevious()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
            }
            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                player.togglePlayPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 58, height: 58)
            }
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.playNext()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
            }
        }
    }

    private var bottomToolbar: some View {
        HStack {
            if sizeClass != .regular {
                Button {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                        showLyrics.toggle()
                    }
                } label: {
                    Image(systemName: showLyrics ? "quote.bubble.fill" : "quote.bubble")
                        .font(.title3)
                        .foregroundStyle(showLyrics ? .white : .white.opacity(0.65))
                        .frame(width: 44, height: 44)
                        .background(showLyrics ? Color.white.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            } else {
                Button {
                    player.isShuffle.toggle()
                } label: {
                    Image(systemName: "shuffle")
                        .font(.title3)
                        .foregroundStyle(player.isShuffle ? .white : .white.opacity(0.5))
                        .frame(width: 44, height: 44)
                        .background(player.isShuffle ? Color.white.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }

            Spacer()

            AirPlayButton()
                .frame(width: 44, height: 44)

            Spacer()

            Button { player.cycleRepeatMode() } label: {
                Image(systemName: player.repeatMode.systemImage)
                    .font(.title3)
                    .foregroundStyle(player.repeatMode == .off ? .white.opacity(0.45) : .white)
                    .frame(width: 44, height: 44)
                    .background(player.repeatMode != .off ? Color.white.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            Spacer()

            Button { showQueue = true } label: {
                Image(systemName: "list.bullet")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 44, height: 44)
            }
        }
    }

    @ViewBuilder
    private var artworkImageView: some View {
        if let img = player.artworkImage {
            Image(uiImage: img)
                .resizable()
                .scaledToFill()
        } else {
            ZStack {
                LinearGradient(
                    colors: [Color.white.opacity(0.18), Color.black.opacity(0.35)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Image(systemName: "music.note")
                    .font(.system(size: 72, weight: .light))
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
    }

    private var queueSheet: some View {
        NavigationStack {
            List {
                Section("播放模式") {
                    HStack(spacing: 12) {
                        Button {
                            player.isShuffle.toggle()
                        } label: {
                            Label("随机播放", systemImage: "shuffle")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(player.isShuffle ? Color.accentColor : Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                                .foregroundStyle(player.isShuffle ? .white : .primary)
                        }
                        .buttonStyle(.plain)

                        Button {
                            player.cycleRepeatMode()
                        } label: {
                            Label(repeatTitle, systemImage: player.repeatMode.systemImage)
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(player.repeatMode != .off ? Color.accentColor : Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                                .foregroundStyle(player.repeatMode != .off ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                }

                Section("待播清单（\(player.queue.count)）") {
                    ForEach(player.queue) { s in
                        SongRowView(song: s, isActive: s.uid == player.currentSong?.uid) {
                            player.play(song: s)
                            showQueue = false
                        }
                    }
                    .onMove { player.moveQueue(from: $0, to: $1) }
                    .onDelete { player.removeFromQueue(at: $0) }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("待播清单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if player.queue.count > 1 {
                        Button("清空", role: .destructive) {
                            player.clearUpcomingQueue()
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack {
                        EditButton()
                        Button("完成") { showQueue = false }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var repeatTitle: String {
        switch player.repeatMode {
        case .off: return "顺序播放"
        case .all: return "列表循环"
        case .one: return "单曲循环"
        }
    }

    private func toggleFavorite() {
        guard let song else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let uid = song.uid
        let desc = FetchDescriptor<FavoriteSong>(predicate: #Predicate { $0.uid == uid })
        if let existing = try? modelContext.fetch(desc).first {
            modelContext.delete(existing)
        } else {
            modelContext.insert(FavoriteSong(song: song))
        }
        try? modelContext.save()
    }
}
