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
    @State private var isScrubbing = false
    @State private var scrubValue: TimeInterval = 0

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
                    .fill(Color.white.opacity(0.35))
                    .frame(width: 40, height: 5)
                    .padding(.top, 10)
                    .padding(.bottom, 6)

                if let banner = player.errorBanner {
                    Text(banner)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Color.red.opacity(0.55), in: Capsule())
                        .padding(.bottom, 6)
                }

                if sizeClass == .regular {
                    // iPad Apple Music Split Layout: Artwork + Controls on left, Lyrics on right
                    HStack(spacing: 32) {
                        controlsPane
                            .frame(maxWidth: 440)
                        LyricsView()
                            .frame(maxWidth: .infinity)
                    }
                    .padding(.horizontal, 36)
                    .padding(.bottom, 24)
                } else {
                    // iPhone Layout: Toggle between Artwork and Full-Screen Lyrics
                    if showLyrics {
                        miniHeader
                            .padding(.horizontal, 24)
                            .padding(.top, 4)
                        LyricsView()
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        compactControls
                            .padding(.horizontal, 28)
                            .padding(.bottom, 16)
                    } else {
                        controlsPane
                            .padding(.horizontal, 28)
                            .padding(.bottom, 18)
                    }
                }
            }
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
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(song?.name ?? "")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(song?.artist ?? "")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            }
            Spacer()
            Button { toggleFavorite() } label: {
                Image(systemName: isFavorite ? "star.fill" : "star")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.9))
            }
        }
    }

    private var controlsPane: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 12)

            artworkImageView
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .shadow(color: .black.opacity(player.isPlaying ? 0.45 : 0.25), radius: player.isPlaying ? 28 : 12, y: player.isPlaying ? 16 : 6)
                .scaleEffect(player.isPlaying ? 1.0 : 0.86)
                .animation(.spring(response: 0.48, dampingFraction: 0.72), value: player.isPlaying)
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
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.14), in: Capsule())
                    Text(song.sourceDisplayName)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.65))
                    Spacer()
                }
                .padding(.top, 8)
            }

            // Scrubber
            scrubberBar
                .padding(.top, 16)

            // Playback Buttons
            transportButtons
                .padding(.top, 20)

            // Bottom utility bar
            bottomToolbar
                .padding(.top, 22)
        }
    }

    private var compactControls: some View {
        VStack(spacing: 12) {
            scrubberBar
            transportButtons
            bottomToolbar
        }
    }

    private var scrubberBar: some View {
        let displayed = isScrubbing ? scrubValue : player.currentTime
        let total = max(player.duration, 1)

        return VStack(spacing: 6) {
            Slider(
                value: Binding(
                    get: { min(max(0, displayed), total) },
                    set: { newVal in
                        scrubValue = min(max(0, newVal), total)
                        if !isScrubbing {
                            // Handles single-tap jumps where onEditingChanged may not wrap the set call
                            player.seek(to: scrubValue)
                        }
                    }
                ),
                in: 0...total,
                onEditingChanged: { editing in
                    if editing {
                        scrubValue = player.currentTime
                        isScrubbing = true
                    } else {
                        let target = scrubValue
                        isScrubbing = false
                        player.seek(to: target)
                    }
                }
            )
            .tint(.white)

            HStack {
                Text(formatTime(displayed))
                Spacer()
                Text("-" + formatTime(max(0, total - displayed)))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white.opacity(0.68))
        }
    }

    private var transportButtons: some View {
        HStack(spacing: 42) {
            Button { player.playPrevious() } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.white)
            }
            Button { player.togglePlayPause() } label: {
                if player.isBuffering {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(1.3)
                        .frame(width: 56, height: 56)
                } else {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(.white)
                        .frame(width: 56, height: 56)
                }
            }
            Button { player.playNext() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.white)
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
                }
            } else {
                Button {
                    player.isShuffle.toggle()
                } label: {
                    Image(systemName: "shuffle")
                        .font(.title3)
                        .foregroundStyle(player.isShuffle ? .white : .white.opacity(0.5))
                        .frame(width: 44, height: 44)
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
            }

            Spacer()

            Button { showQueue = true } label: {
                Image(systemName: "list.bullet")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.75))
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
                ForEach(player.queue) { s in
                    SongRowView(song: s, isActive: s.uid == player.currentSong?.uid) {
                        player.play(song: s)
                        showQueue = false
                    }
                }
                .onDelete { player.removeFromQueue(at: $0) }
            }
            .navigationTitle("待播清单（\(player.queue.count)）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showQueue = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func toggleFavorite() {
        guard let song else { return }
        let uid = song.uid
        let desc = FetchDescriptor<FavoriteSong>(predicate: #Predicate { $0.uid == uid })
        if let existing = try? modelContext.fetch(desc).first {
            modelContext.delete(existing)
        } else {
            modelContext.insert(FavoriteSong(song: song))
        }
        try? modelContext.save()
    }

    private func formatTime(_ sec: TimeInterval) -> String {
        guard sec.isFinite && sec >= 0 else { return "0:00" }
        let total = Int(sec)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
