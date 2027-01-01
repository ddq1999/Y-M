import SwiftUI

struct MiniPlayerBar: View {
    @EnvironmentObject private var player: AudioPlayerService
    @ObservedObject private var clock = PlaybackClock.shared
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var progress: Double {
        guard clock.duration > 0 else { return 0 }
        return min(max(clock.currentTime / clock.duration, 0), 1)
    }

    var body: some View {
        if let song = player.currentSong {
            Button {
                player.isNowPlayingPresented = true
            } label: {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        artwork
                            .frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .shadow(color: .black.opacity(0.22), radius: 4, y: 2)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(song.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(song.artist)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        if player.isBuffering {
                            ProgressView()
                                .controlSize(.small)
                                .padding(.horizontal, 8)
                        } else {
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                player.togglePlayPause()
                            } label: {
                                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.title3)
                                    .foregroundStyle(.primary)
                                    .contentTransition(.symbolEffect(.replace))
                                    .frame(width: 36, height: 36)
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            player.playNext()
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.body)
                                .foregroundStyle(.primary)
                                .frame(width: 34, height: 36)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)

                    // Subtle bottom progress hairline
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Color.primary.opacity(0.08)
                            Color.accentColor.opacity(0.85)
                                .frame(width: geo.size.width * progress)
                                .animation(.linear(duration: 0.2), value: progress)
                        }
                    }
                    .frame(height: 2.2)
                }
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6)
                )
                .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
            }
            .buttonStyle(.plain)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .frame(maxWidth: sizeClass == .regular ? 540 : .infinity)
            .padding(.horizontal, 12)
        }
    }

    @ViewBuilder
    private var artwork: some View {
        if let img = player.artworkImage {
            Image(uiImage: img).resizable().scaledToFill()
        } else {
            ZStack {
                LinearGradient(
                    colors: [Color.accentColor.opacity(0.55), Color.purple.opacity(0.45)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Image(systemName: "music.note")
                    .foregroundStyle(.white)
            }
        }
    }
}
