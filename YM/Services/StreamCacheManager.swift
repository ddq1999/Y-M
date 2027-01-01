import Foundation

/// Background LRU audio stream cache (`Library/Caches/StreamCache`).
/// Enables instant replay and near-zero-latency seeking on remote FLAC/MP3 tracks
/// without blocking initial playback.
@MainActor
final class StreamCacheManager: ObservableObject {
    static let shared = StreamCacheManager()

    private let maxCacheBytes: Int64 = 400 * 1024 * 1024 // 400 MB
    private var activeTasks: [String: Task<URL?, Never>] = [:]

    private var cacheDir: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("StreamCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private init() {}

    func cachedFileURL(for song: Song) -> URL? {
        // Match any known audio extension cached for this UID (handles lossless -> mp3 fallback)
        let candidates = Array(Set([song.ext.lowercased(), "flac", "mp3", "m4a", "aac", "wav"]))
        for ext in candidates where !ext.isEmpty {
            let url = fileURL(forUID: song.uid, ext: ext)
            if FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
                return url
            }
        }
        return nil
    }

    /// Starts downloading the full track in the background so seeking becomes instantaneous.
    func startPreCache(song: Song, streamURL: URL, headers: [String: String]) {
        if cachedFileURL(for: song) != nil { return }
        if activeTasks[song.uid] != nil { return }

        let urlExt = streamURL.pathExtension.lowercased()
        let realExt = ["flac", "mp3", "m4a", "aac", "wav", "ogg", "opus"].contains(urlExt) ? urlExt : song.ext
        let dest = fileURL(forUID: song.uid, ext: realExt)
        let uid = song.uid

        let task = Task<URL?, Never> { [weak self] in
            var req = URLRequest(url: streamURL, timeoutInterval: 90)
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }

            do {
                let (tempURL, resp) = try await URLSession.shared.download(for: req)
                try Task.checkCancellation()
                guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    try? FileManager.default.removeItem(at: tempURL)
                    await self?.finishTask(uid: uid)
                    return nil
                }
                let size = (try? FileManager.default.attributesOfItem(atPath: tempURL.path)[.size] as? Int64) ?? 0
                guard size > 16 * 1024 else {
                    try? FileManager.default.removeItem(at: tempURL)
                    await self?.finishTask(uid: uid)
                    return nil
                }
                let fm = FileManager.default
                try? fm.removeItem(at: dest)
                try fm.moveItem(at: tempURL, to: dest)
                await self?.trimCacheIfNeeded()
                await self?.finishTask(uid: uid)
                return dest
            } catch {
                await self?.finishTask(uid: uid)
                return nil
            }
        }
        activeTasks[uid] = task
    }

    func cancelPreCache(exceptUID: String?) {
        for (uid, task) in activeTasks where uid != exceptUID {
            task.cancel()
            activeTasks.removeValue(forKey: uid)
        }
    }

    func totalCacheBytes() -> Int64 {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        return files.reduce(0) { sum, url in
            let s = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return sum + Int64(s)
        }
    }

    func clearCache() {
        for (_, task) in activeTasks { task.cancel() }
        activeTasks.removeAll()
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil) {
            for f in files { try? fm.removeItem(at: f) }
        }
    }

    private func finishTask(uid: String) {
        activeTasks.removeValue(forKey: uid)
    }

    private func trimCacheIfNeeded() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: cacheDir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
        ) else { return }

        var entries: [(url: URL, size: Int64, date: Date)] = files.compactMap { url in
            guard let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
            return (url, Int64(vals.fileSize ?? 0), vals.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.size }
        guard total > maxCacheBytes else { return }

        entries.sort { $0.date < $1.date } // Oldest first
        let target = Int64(Double(maxCacheBytes) * 0.75)
        for item in entries {
            guard total > target else { break }
            try? fm.removeItem(at: item.url)
            total -= item.size
        }
    }

    private func fileURL(forUID uid: String, ext: String) -> URL {
        let safeUID = uid
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        let cleanExt = ext.isEmpty ? "mp3" : ext.lowercased()
        return cacheDir.appendingPathComponent("\(safeUID).\(cleanExt)")
    }
}
