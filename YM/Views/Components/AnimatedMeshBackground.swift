import SwiftUI

/// Fluid Apple Music-style animated background using iOS 18 `MeshGradient`.
struct AnimatedMeshBackground: View {
    let palette: [Color]
    @State private var phase = false

    var body: some View {
        let c0 = palette[safe: 0] ?? ArtworkColorExtractor.defaultPalette[0]
        let c1 = palette[safe: 1] ?? ArtworkColorExtractor.defaultPalette[1]
        let c2 = palette[safe: 2] ?? ArtworkColorExtractor.defaultPalette[2]
        let c3 = palette[safe: 3] ?? ArtworkColorExtractor.defaultPalette[3]

        MeshGradient(
            width: 3,
            height: 3,
            points: [
                .init(0, 0), .init(phase ? 0.62 : 0.38, 0), .init(1, 0),
                .init(0, phase ? 0.36 : 0.64),
                .init(phase ? 0.60 : 0.40, phase ? 0.58 : 0.42),
                .init(1, phase ? 0.62 : 0.38),
                .init(0, 1), .init(phase ? 0.38 : 0.62, 1), .init(1, 1)
            ],
            colors: [
                c0, c1, c2,
                c3, c0.opacity(0.95), c1,
                c2, c3, c0
            ],
            smoothsColors: true
        )
        .overlay(Color.black.opacity(0.20))
        .drawingGroup()
        .ignoresSafeArea()
        .onAppear {
            withAnimation(.easeInOut(duration: 9.0).repeatForever(autoreverses: true)) {
                phase.toggle()
            }
        }
    }
}
