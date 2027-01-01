import SwiftUI

/// 120Hz ProMotion Apple Music-style synced lyrics view.
/// Performance guarantees:
/// - Constant font size across active/inactive rows (uses GPU `scaleEffect` only — ZERO layout thrash/jump).
/// - `VStack` instead of `LazyVStack` so all row heights are pre-measured for jitter-free scrolling.
/// - Per-row `Equatable` isolation so only the newly active / previous rows animate when a line changes.
/// - Word-by-word `.lrcx` sweep runs inside a single `TimelineView(.animation)` leaf on the active row only.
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
                        VStack(alignment: .leading, spacing: 26) {
                            Spacer().frame(height: 90)

                            ForEach(Array(player.lyrics.enumerated()), id: \.element.id) { idx, line in
                                let activeIdx = player.activeLyricIndex ?? -1
                                let distance = abs(idx - activeIdx)
                                let isActive = idx == activeIdx

                                LyricRowView(
                                    line: line,
                                    isActive: isActive,
                                    distance: min(distance, 4),
                                    showTranslation: player.lyricMode == .both,
                                    userScrolling: userScrolling,
                                    isPlaying: player.isPlaying,
                                    anchorTime: player.syncAnchorTime,
                                    anchorDate: player.syncAnchorDate
                                )
                                .id(line.id)
                                .onTapGesture {
                                    let gen = UIImpactFeedbackGenerator(style: .light)
                                    gen.impactOccurred()
                                    userScrolling = false
                                    player.seek(to: line.time)
                                }
                            }

                            Spacer().frame(height: 240)
                        }
                        .padding(.horizontal, 28)
                    }
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .black, location: 0.09),
                                .init(color: .black, location: 0.86),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 6).onChanged { _ in
                            if !userScrolling { userScrolling = true }
                            resumeScrollTask?.cancel()
                            resumeScrollTask = Task {
                                try? await Task.sleep(for: .seconds(3.5))
                                guard !Task.isCancelled else { return }
                                await MainActor.run {
                                    withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.5)) {
                                        userScrolling = false
                                    }
                                }
                            }
                        }
                    )
                    .onChange(of: player.activeLyricIndex) { _, newIdx in
                        guard !userScrolling, let newIdx, player.lyrics.indices.contains(newIdx) else { return }
                        withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.62)) {
                            proxy.scrollTo(player.lyrics[newIdx].id, anchor: UnitPoint(x: 0.5, y: 0.32))
                        }
                    }
                    .onAppear {
                        if let idx = player.activeLyricIndex, player.lyrics.indices.contains(idx) {
                            proxy.scrollTo(player.lyrics[idx].id, anchor: UnitPoint(x: 0.5, y: 0.32))
                        }
                    }
                }
            }
        }
    }
}

private struct LyricRowView: View, Equatable {
    let line: LyricLine
    let isActive: Bool
    let distance: Int
    let showTranslation: Bool
    let userScrolling: Bool
    let isPlaying: Bool
    let anchorTime: TimeInterval
    let anchorDate: Date

    static func == (lhs: LyricRowView, rhs: LyricRowView) -> Bool {
        // Inactive rows ignore anchorTime/anchorDate completely -> zero re-renders during playback!
        if lhs.line.id != rhs.line.id ||
            lhs.isActive != rhs.isActive ||
            lhs.distance != rhs.distance ||
            lhs.showTranslation != rhs.showTranslation ||
            lhs.userScrolling != rhs.userScrolling {
            return false
        }
        if lhs.isActive && lhs.line.hasWordTiming {
            return lhs.isPlaying == rhs.isPlaying &&
                lhs.anchorTime == rhs.anchorTime &&
                lhs.anchorDate == rhs.anchorDate
        }
        return true
    }

    var body: some View {
        let opacity: Double = userScrolling
            ? (isActive ? 1.0 : 0.62)
            : (isActive ? 1.0 : max(0.22, 0.56 - Double(distance) * 0.11))
        let blurRadius: CGFloat = userScrolling ? 0 : (isActive ? 0 : (distance == 1 ? 0.6 : (distance == 2 ? 1.2 : 1.8)))
        let scale: CGFloat = isActive ? 1.04 : 0.94

        VStack(alignment: .leading, spacing: 6) {
            if isActive && line.hasWordTiming {
                WordSyncedText(
                    line: line,
                    isPlaying: isPlaying,
                    anchorTime: anchorTime,
                    anchorDate: anchorDate
                )
                .font(.system(size: 28, weight: .heavy, design: .rounded))
            } else {
                Text(line.text)
                    .font(.system(size: 28, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white.opacity(opacity))
            }

            if showTranslation, let trans = line.translation, !trans.isEmpty {
                Text(trans)
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(isActive ? 0.80 : opacity * 0.78))
            }
        }
        .scaleEffect(scale, anchor: .leading)
        .blur(radius: blurRadius)
        .animation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.45), value: isActive)
        .animation(.easeOut(duration: 0.28), value: userScrolling)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// Smooth 60/120fps word-by-word fill scoped strictly to the single active lyric row.
private struct WordSyncedText: View {
    let line: LyricLine
    let isPlaying: Bool
    let anchorTime: TimeInterval
    let anchorDate: Date

    var body: some View {
        TimelineView(.animation(paused: !isPlaying)) { context in
            let elapsed = isPlaying ? max(0, context.date.timeIntervalSince(anchorDate)) : 0
            let now = anchorTime + elapsed
            let progress = computeLineProgress(at: now)

            Text(line.text)
                .foregroundStyle(
                    LinearGradient(
                        stops: [
                            .init(color: .white, location: 0.0),
                            .init(color: .white, location: max(0.0, progress - 0.035)),
                            .init(color: .white.opacity(0.38), location: min(1.0, progress + 0.035)),
                            .init(color: .white.opacity(0.38), location: 1.0)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
        }
    }

    private func computeLineProgress(at currentTime: TimeInterval) -> Double {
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
