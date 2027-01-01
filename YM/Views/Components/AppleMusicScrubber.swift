import SwiftUI

/// Apple Music-inspired minimal elastic scrubber bar.
/// - Rest state: sleek 6pt translucent track with pure-white fill (no bulky thumb knob).
/// - Active drag: expands smoothly to 12pt with haptic feedback and live time preview.
/// - Supports both dragging and direct tap-to-seek anywhere along the track.
struct AppleMusicScrubber: View {
    let currentTime: TimeInterval
    let duration: TimeInterval
    let isBuffering: Bool
    let onSeek: (TimeInterval) -> Void

    @State private var isDragging = false
    @State private var dragProgress: Double = 0

    private var safeDuration: TimeInterval { max(duration, 1) }

    private var displayedProgress: Double {
        if isDragging { return dragProgress }
        return min(max(currentTime / safeDuration, 0), 1)
    }

    private var displayedTime: TimeInterval {
        displayedProgress * safeDuration
    }

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                let fillWidth = max(0, min(width, width * displayedProgress))
                let trackHeight: CGFloat = isDragging ? 11 : 6

                ZStack(alignment: .leading) {
                    // Expanded invisible hit area for effortless thumb touch
                    Color.clear.frame(height: 30)

                    // Background track
                    Capsule()
                        .fill(Color.white.opacity(isDragging ? 0.28 : 0.20))
                        .frame(height: trackHeight)

                    // Filled progress bar
                    Capsule()
                        .fill(Color.white.opacity(isDragging ? 1.0 : 0.88))
                        .frame(width: max(trackHeight, fillWidth), height: trackHeight)
                        .shadow(color: isDragging ? .white.opacity(0.35) : .clear, radius: 6, y: 0)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !isDragging {
                                isDragging = true
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            }
                            let p = Double(value.location.x / width)
                            dragProgress = min(max(p, 0), 1)
                        }
                        .onEnded { value in
                            let p = min(max(Double(value.location.x / width), 0), 1)
                            dragProgress = p
                            let target = p * safeDuration
                            isDragging = false
                            onSeek(target)
                        }
                )
            }
            .frame(height: 26)
            .animation(.spring(response: 0.28, dampingFraction: 0.78), value: isDragging)

            HStack {
                Text(formatTime(displayedTime))
                    .scaleEffect(isDragging ? 1.08 : 1.0, anchor: .leading)
                Spacer()
                if isBuffering && !isDragging {
                    HStack(spacing: 5) {
                        ProgressView()
                            .tint(.white.opacity(0.8))
                            .scaleEffect(0.65)
                        Text("缓冲中")
                            .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(.white.opacity(0.72))
                    .transition(.opacity)
                }
                Spacer()
                Text("-" + formatTime(max(0, safeDuration - displayedTime)))
                    .scaleEffect(isDragging ? 1.08 : 1.0, anchor: .trailing)
            }
            .font(.caption.monospacedDigit().weight(isDragging ? .semibold : .regular))
            .foregroundStyle(.white.opacity(isDragging ? 0.95 : 0.68))
            .animation(.easeOut(duration: 0.18), value: isDragging)
        }
    }

    private func formatTime(_ sec: TimeInterval) -> String {
        guard sec.isFinite && sec >= 0 else { return "0:00" }
        let total = Int(sec)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
