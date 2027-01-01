import Foundation
import SwiftData
import Combine

@MainActor
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()

    @Published private(set) var activeDownloads: [String: Double] = [:] // uid -> 0..1
    @Published var toastMessage: String?

    private var modelContext: ModelContext?

    private var musicDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("Music", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private init() {}

    func attachModelContext(_ context: ModelContext) {
        self.modelContext = context
    }

    func localAudioURL(for uid: String) -> URL? {
        guard let ctx = modelContext else { return nil }
        let desc = FetchDescriptor<DownloadedTrack>(predicate: #Predicate { $0.uid == uid })
        guard let track = try? ctx.fetch(desc).first else { return nil }
        let url = musicDir.appendingPathComponent(track.relativeAudioPath)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func localLyricText(for uid: String) -> String? {
        guard let ctx = modelContext else { return nil }
        let desc = FetchDescriptor<DownloadedTrack>(predicate: #Predicate { $0.uid == uid })
        guard let track = try? ctx.fetch(desc).first, let rel = track.relativeLyricPath else { return nil }
        let url = musicDir.appendingPathComponent(rel)
        return try? String(contentsOf: url, encoding: .utf8)
    }

    func isDownloaded(_ uid: String) -> Bool {
        localAudioURL(for: uid) != nil
    }

    func download(song: Song, lyricMode: LyricMode = .both) async {
        guard activeDownloads[song.uid] == nil else { return }
        activeDownloads[song.uid] = 0.05
        toastMessage = "正在下载「\(song.name)」"

        defer { activeDownloads.removeValue(forKey: song.uid) }

        guard let url = await LenoSourceService.shared.resolveDirectURL(for: song) else {
            toastMessage = "下载失败：未获取到「\(song.name)」直链"
            return
        }

        let headers = await LenoSourceService.shared.headers(for: song.source)
        var req = URLRequest(url: url, timeoutInterval: 60)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }

        do {
            activeDownloads[song.uid] = 0.25
            let (tempURL, resp) = try await URLSession.shared.download(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                toastMessage = "下载失败：服务器拒绝访问"
                return
            }

            let safeBase = sanitizeFilename("\(song.name) - \(song.artist)")
            let audioFile = "\(safeBase)_\(song.source).\(song.ext)"
            let destAudio = musicDir.appendingPathComponent(audioFile)
            let fm = FileManager.default
            try? fm.removeItem(at: destAudio)
            try fm.moveItem(at: tempURL, to: destAudio)

            activeDownloads[song.uid] = 0.85
            let lyricBase = musicDir.appendingPathComponent("\(safeBase)_\(song.source).lrc")
            let savedLyric = await LenoSourceService.shared.saveLyricFile(for: song, destinationBase: lyricBase, mode: lyricMode)

            let size = (try? fm.attributesOfItem(atPath: destAudio.path)[.size] as? Int64) ?? 0
            if let ctx = modelContext {
                let uid = song.uid
                let desc = FetchDescriptor<DownloadedTrack>(predicate: #Predicate { $0.uid == uid })
                if let old = try? ctx.fetch(desc).first { ctx.delete(old) }
                ctx.insert(DownloadedTrack(song: song, relativeAudioPath: audioFile, relativeLyricPath: savedLyric, fileSize: size))
                try? ctx.save()
            }
            activeDownloads[song.uid] = 1.0
            toastMessage = "已离线保存「\(song.name)」"
        } catch {
            toastMessage = "下载失败：\(error.localizedDescription)"
        }
    }

    func delete(track: DownloadedTrack) {
        let fm = FileManager.default
        try? fm.removeItem(at: musicDir.appendingPathComponent(track.relativeAudioPath))
        if let lrc = track.relativeLyricPath {
            try? fm.removeItem(at: musicDir.appendingPathComponent(lrc))
        }
        modelContext?.delete(track)
        try? modelContext?.save()
    }

    func totalCacheBytes() -> Int64 {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: musicDir, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        return files.reduce(0) { sum, url in
            let s = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return sum + Int64(s)
        }
    }

    private func sanitizeFilename(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let cleaned = name.components(separatedBy: invalid).joined(separator: "_")
        return String(cleaned.prefix(80))
    }
}
