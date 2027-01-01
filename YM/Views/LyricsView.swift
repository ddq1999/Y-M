import SwiftUI

/// Apple Music-inspired depth-of-field synced lyrics view.
/// Supports word-by-word `.lrcx` progress fill, bilingual translations, and tap-to-seek.
struct LyricsView: View {
    @EnvironmentObject private var player: AudioPlayerService
    @State private var userScrolling = false
    @State private var resumeScrollTask: Task<Void, Never>?

    var body: some View {
        Group {
            if player.lyrics.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "quote.bubble")
                        .font(.system(size: 38))
                        .foregroundStyle(.white.opacity(0.45))
                    Text("暂无歌词")
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.6))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 26) {
                            Spacer().frame(height: 80)

                            ForEach(Array(player.lyrics.enumerated()), id: \.element.id) { idx, line in
                                let activeIdx = player.activeLyricIndex ?? -1
                                let distance = abs(idx - activeIdx)
                                let isActive = idx == activeIdx

                                lyricRow(line: line, isActive: isActive, distance: distance)
                                    .id(line.id)
                                    .onTapGesture {
                                        let gen = UIImpactFeedbackGenerator(style: .light)
                                        gen.impactOccurred()
                                        player.seek(to: line.time)
                                    }
                            }

                            Spacer().frame(height: 220)
                        }
                        .padding(.horizontal, 28)
                    }
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .black, location: 0.10),
                                .init(color: .black, location: 0.85),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .simultaneousGesture(
                        DragGesture().onChanged { _ in
                            userScrolling = true
                            resumeScrollTask?.cancel()
                            resumeScrollTask = Task {
                                try? await Task.sleep(for: .seconds(3.5))
                                await MainActor.run { userScrolling = false }
                            }
                        }
                    )
                    .onChange(of: player.activeLyricIndex) { _, newIdx in
                        guard !userScrolling, let newIdx, player.lyrics.indices.contains(newIdx) else { return }
                        withAnimation(.spring(response: 0.55, dampingFraction: 0.85)) {
                            proxy.scrollTo(player.lyrics[newIdx].id, anchor: UnitPoint(x: 0.5, y: 0.34))
                        }
                    }
                    .onAppear {
                        if let idx = player.activeLyricIndex, player.lyrics.indices.contains(idx) {
                            proxy.scrollTo(player.lyrics[idx].id, anchor: UnitPoint(x: 0.5, y: 0.34))
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func lyricRow(line: LyricLine, isActive: Bool, distance: Int) -> some View {
        let blurAmount: CGFloat = userScrolling ? 0 : (isActive ? 0 : min(CGFloat(distance) * 0.9, 3.6))
        let opacity: Double = userScrolling
            ? (isActive ? 1.0 : 0.65)
            : (isActive ? 1.0 : max(0.24, 0.62 - Double(distance) * 0.12))

        VStack(alignment: .leading, spacing: 6) {
            if isActive && line.hasWordTiming {
                WordSyncedText(line: line, currentTime: player.currentTime)
                    .font(.system(size: 30, weight: .heavy, design: .rounded))
            } else {
                Text(line.text)
                    .font(.system(size: isActive ? 30 : 25, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white.opacity(opacity))
            }

            if player.lyricMode == .both, let trans = line.translation, !trans.isEmpty {
                Text(trans)
                    .font(.system(size: isActive ? 18 : 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(isActive ? 0.82 : opacity * 0.8))
            }
        }
        .scaleEffect(isActive ? 1.02 : 0.98, anchor: .leading)
        .blur(radius: blurAmount)
        .animation(.spring(response: 0.42, dampingFraction: 0.84), value: isActive)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// Renders smooth word-by-word karaoke fill using `.lrcx` timings.
private struct WordSyncedText: View {
    let line: LyricLine
    let currentTime: TimeInterval

    var body: some View {
        // Compute character-weighted gradient stop across the line for silky wrapping support
        let totalProgress = computeLineProgress()
        Text(line.text)
            .foregroundStyle(
                LinearGradient(
                    stops: [
                        .init(color: .white, location: 0.0),
                        .init(color: .white, location: max(0.0, totalProgress - 0.03)),
                        .init(color: .white.opacity(0.40), location: min(1.0, totalProgress + 0.03)),
                        .init(color: .white.opacity(0.40), location: 1.0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .shadow(color: .white.opacity(0.28), radius: 8, y: 0)
    }

    private func computeLineProgress() -> Double {
        guard !line.words.isEmpty else { return 1.0 }
        let totalChars = max(1, line.words.reduce(0) { $0 + max(1, $1.text.count) })
        var elapsedChars: Double = 0

        for word in line.words {
            let weight = Double(max(1, word.text.count))
            if currentTime >= word.end {
                elapsedChars += weight
            } else if currentTime > word.start {
                let frac = (currentTime - word.start) / max(0.04, word.end - word.start)
                elapsedChars += weight * min(max(frac, 0), 1)
                break
            } else {
                break
            }
        }
        return min(max(elapsedChars / Double(totalChars), 0.0), 1.0)
    }
}
