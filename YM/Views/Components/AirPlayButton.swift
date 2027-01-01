import SwiftUI
import AVKit

struct AirPlayButton: UIViewRepresentable {
    var tintColor: UIColor = .white

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = tintColor.withAlphaComponent(0.85)
        picker.activeTintColor = UIColor(red: 0.98, green: 0.24, blue: 0.36, alpha: 1.0)
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = tintColor.withAlphaComponent(0.85)
    }
}
