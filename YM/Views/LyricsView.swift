import SwiftUI

/// True Apple Music-style 120Hz synced lyrics view.
/// - Per-character/per-word `AttributedString` karaoke fill: works flawlessly across wrapped 2–3 line lyrics!
/// - Constant font size across all rows (GPU-only `scaleEffect` + `opacity` + subtle blur = zero layout jump).
/// - Strict `Equatable` row isolation: inactive rows never re-render while the active line sweeps at 120Hz.
/// - Instant in-memory bilingual mode toggle (双语 / 原文 / 译文) whenever translations exist.
struct LyricsView: View {
    @EnvironmentObject private var player: AudioPlayerService
    @EnvironmentObject private var sourceService: LenoSourceService
    @ObservedObject private var clock = PlaybackClock.shared
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var userScrolling = false
    @State private var showTimingAdjust = false
    @State private var resumeScrollTask: Task<Void, Never>?

    private var hasAnyTranslation: Bool {
        player.lyrics.contains(where: { !($0.translation ?? "").isEmpty })
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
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
                let baseFontSize: CGFloat = sizeClass == .regular ? 30 : 26

                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 26) {
                            Spacer().frame(height: 84)

                            ForEach(Array(player.lyrics.enumerated()), id: \.element.id) { idx, line in
                                let activeIdx = player.activeLyricIndex ?? -1
                                let distance = abs(idx - activeIdx)
                                let isActive = idx == activeIdx

                                LyricRowView(
                                    line: line,
                                    isActive: isActive,
                                    distance: min(distance, 4),
                                    lyricMode: player.lyricMode,
                                    baseFontSize: baseFontSize,
                                    userScrolling: userScrolling,
                                    isActuallyPlaying: player.isActuallyPlaying,
                                    anchorTime: clock.syncAnchorTime,
                                    anchorDate: clock.syncAnchorDate,
                                    lyricOffset: player.effectiveLyricOffset
                                )
                                .id(line.id)
                                .onTapGesture {
                                    let gen = UIImpactFeedbackGenerator(style: .light)
                                    gen.impactOccurred()
                                    resumeScrollTask?.cancel()
                                    userScrolling = false
                                    player.seek(to: line.time)
                                }
                            }

                            Spacer().frame(height: 240)
                        }
                        .padding(.horizontal, sizeClass == .regular ? 32 : 24)
                    }
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .black, location: 0.08),
                                .init(color: .black, location: 0.87),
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
                        withAnimation(.timingCurve(0.20, 1.0, 0.32, 1.0, duration: 0.40)) {
                            proxy.scrollTo(player.lyrics[newIdx].id, anchor: UnitPoint(x: 0.5, y: 0.30))
                        }
                    }
                    .onAppear {
                        if let idx = player.activeLyricIndex, player.lyrics.indices.contains(idx) {
                            proxy.scrollTo(player.lyrics[idx].id, anchor: UnitPoint(x: 0.5, y: 0.30))
                        }
                    }
                }
            }

            // Floating quick controls: per-song timing nudge, lyric source switcher, bilingual toggle
            HStack(spacing: 8) {
                if showTimingAdjust {
                    HStack(spacing: 4) {
                        nudgeBtn("-0.5s", delta: -0.5)
                        nudgeBtn("-0.1s", delta: -0.1)
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            player.songLyricOffset = 0.0
                        } label: {
                            Text(String(format: "%+.1fs", player.songLyricOffset))
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 4)
                        }
                        nudgeBtn("+0.1s", delta: 0.1)
                        nudgeBtn("+0.5s", delta: 0.5)
                    }
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6))
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }

                // Switch lyric source menu (helps when one platform's timing doesn't match the audio master)
                Menu {
                    ForEach(sourceService.sources.filter(\.available)) { src in
                        Button {
                            Task { await player.switchLyricSource(to: src.id) }
                        } label: {
                            Label(
                                src.name + (player.currentLyricSourceName == src.name ? "（当前）" : ""),
                                systemImage: player.currentLyricSourceName == src.name ? "checkmark.circle.fill" : "music.note"
                            )
                        }
                    }
                } label: {
                    if player.isSwitchingLyric {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(0.7)
                            .frame(width: 28, height: 28)
                            .background(.ultraThinMaterial, in: Circle())
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white.opacity(0.92))
                            .frame(width: 28, height: 28)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.2), lineWidth: 0.6))
                    }
                }

                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        showTimingAdjust.toggle()
                    }
                } label: {
                    Image(systemName: "timer")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(abs(player.songLyricOffset) > 0.01 ? Color.accentColor : .white.opacity(0.92))
                        .frame(width: 28, height: 28)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.2), lineWidth: 0.6))
                }
                .buttonStyle(.plain)

                if hasAnyTranslation {
                    Button {
                        let gen = UIImpactFeedbackGenerator(style: .soft)
                        gen.impactOccurred()
                        withAnimation(.easeInOut(duration: 0.2)) {
                            player.cycleLyricMode()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "translate")
                                .font(.caption2.weight(.bold))
                            Text(player.lyricMode.title)
                                .font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.2), lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.trailing, 20)
            .padding(.bottom, 12)
        }
    }

    private func nudgeBtn(_ title: String, delta: Double) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            let next = (player.songLyricOffset + delta).roundedToTenth
            player.songLyricOffset = min(max(next, -10.0), 10.0)
        } label: {
            Text(title)
                .font(.caption2.weight(.semibold).monospacedDigit())
                .padding(.horizontal, 5)
                .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
    }
}

private struct LyricRowView: View, Equatable {
    let line: LyricLine
    let isActive: Bool
    let distance: Int
    let lyricMode: LyricMode
    let baseFontSize: CGFloat
    let userScrolling: Bool
    let isActuallyPlaying: Bool
    let anchorTime: TimeInterval
    let anchorDate: Date
    let lyricOffset: TimeInterval

    static func == (lhs: LyricRowView, rhs: LyricRowView) -> Bool {
        if lhs.line.id != rhs.line.id ||
            lhs.isActive != rhs.isActive ||
            lhs.distance != rhs.distance ||
            lhs.lyricMode != rhs.lyricMode ||
            lhs.baseFontSize != rhs.baseFontSize ||
            lhs.userScrolling != rhs.userScrolling {
            return false
        }
        if lhs.isActive && lhs.line.hasWordTiming && lhs.lyricMode != .trans {
            return lhs.isActuallyPlaying == rhs.isActuallyPlaying &&
                lhs.anchorTime == rhs.anchorTime &&
                lhs.anchorDate == rhs.anchorDate &&
                lhs.lyricOffset == rhs.lyricOffset
        }
        return true
    }

    var body: some View {
        let opacity: Double = userScrolling
            ? (isActive ? 1.0 : 0.62)
            : (isActive ? 1.0 : max(0.22, 0.56 - Double(distance) * 0.11))
        let blurRadius: CGFloat = userScrolling ? 0 : (isActive ? 0 : (distance == 1 ? 0.6 : (distance == 2 ? 1.2 : 1.8)))
        let scale: CGFloat = isActive ? 1.03 : 0.94
        let transText = line.translation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        VStack(alignment: .leading, spacing: 6) {
            if lyricMode == .trans && !transText.isEmpty {
                // Translation-only mode: display translation as primary line
                Text(transText)
                    .font(.system(size: baseFontSize, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white.opacity(opacity))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                // Original line (with true multi-line word-by-word AttributedString sweep when active)
                if isActive && line.hasWordTiming {
                    WordSyncedText(
                        line: line,
                        fontSize: baseFontSize,
                        isActuallyPlaying: isActuallyPlaying,
                        anchorTime: anchorTime,
                        anchorDate: anchorDate,
                        lyricOffset: lyricOffset
                    )
                } else {
                    Text(line.text)
                        .font(.system(size: baseFontSize, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white.opacity(opacity))
                        .fixedSize(horizontal: false, vertical: true)
                }

                // Translation subtitle when bilingual mode is active
                if lyricMode == .both && !transText.isEmpty {
                    Text(transText)
                        .font(.system(size: max(15, baseFontSize * 0.58), weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(isActive ? 0.82 : opacity * 0.78))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .scaleEffect(scale, anchor: .leading)
        .blur(radius: blurRadius)
        .animation(.timingCurve(0.20, 1.0, 0.32, 1.0, duration: 0.28), value: isActive)
        .animation(.easeOut(duration: 0.22), value: userScrolling)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// True multi-line word-by-word karaoke renderer using `AttributedString`.
/// Handles wrapped 2–3 line lyrics smoothly without left-to-right gradient distortion.
private struct WordSyncedText: View {
    let line: LyricLine
    let fontSize: CGFloat
    let isActuallyPlaying: Bool
    let anchorTime: TimeInterval
    let anchorDate: Date
    let lyricOffset: TimeInterval

    var body: some View {
        TimelineView(.animation(paused: !isActuallyPlaying)) { context in
            let elapsed = isActuallyPlaying ? max(0, context.date.timeIntervalSince(anchorDate)) : 0
            let now = anchorTime + elapsed + lyricOffset

            Text(buildAttributedLine(at: now))
                .font(.system(size: fontSize, weight: .heavy, design: .rounded))
                .fixedSize(horizontal: false, vertical: true)
                .shadow(color: .white.opacity(0.18), radius: 6, y: 0)
        }
    }

    private func buildAttributedLine(at currentTime: TimeInterval) -> AttributedString {
        var result = AttributedString()
        let baseDim: Double = 0.36

        for word in line.words {
            if currentTime >= word.end {
                var part = AttributedString(word.text)
                part.foregroundColor = .white
                result.append(part)
            } else if currentTime <= word.start {
                var part = AttributedString(word.text)
                part.foregroundColor = .white.opacity(baseDim)
                result.append(part)
            } else {
                // Smoothly subdivide multi-character tokens (e.g. Korean/English words) for fluid sweep
                let dur = max(0.04, word.end - word.start)
                let progress = min(max((currentTime - word.start) / dur, 0.0), 1.0)
                let chars = Array(word.text)
                if chars.count <= 1 {
                    var part = AttributedString(word.text)
                    part.foregroundColor = .white.opacity(baseDim + (1.0 - baseDim) * progress)
                    result.append(part)
                } else {
                    let countD = Double(chars.count)
                    for (idx, ch) in chars.enumerated() {
                        let charStart = Double(idx) / countD
                        let charEnd = Double(idx + 1) / countD
                        let local = min(max((progress - charStart) / max(0.001, charEnd - charStart), 0.0), 1.0)
                        var part = AttributedString(String(ch))
                        part.foregroundColor = .white.opacity(baseDim + (1.0 - baseDim) * local)
                        result.append(part)
                    }
                }
            }
        }
        return result
    }
}

private extension Double {
    var roundedToTenth: Double {
        (self * 10.0).rounded() / 10.0
    }
}
