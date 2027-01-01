import Foundation
import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit
import SwiftData

@MainActor
final class AudioPlayerService: ObservableObject {
    static let shared = AudioPlayerService()

    @Published var currentSong: Song?
    @Published var queue: [Song] = []
    @Published var currentIndex: Int = 0
    @Published var isPlaying = false
    @Published var isBuffering = false
    @Published var currentTime: TimeInterval = 0
    /// Anchor used by 60/120fps TimelineView inside WordSyncedText without triggering whole-view diffs.
    @Published var syncAnchorTime: TimeInterval = 0
    @Published var syncAnchorDate: Date = Date()
    @Published var duration: TimeInterval = 0
    @Published var repeatMode: RepeatMode = .all
    @Published var isShuffle = false
    @Published var lyrics: [LyricLine] = []
    @Published var activeLyricIndex: Int?
    @Published var artworkImage: UIImage?
    @Published var palette: [Color] = ArtworkColorExtractor.defaultPalette
    @Published var errorBanner: String?
    @Published var isNowPlayingPresented = false
    @Published var lyricMode: LyricMode = .both {
        didSet {
            if let song = currentSong {
                Task { await loadLyrics(for: song) }
            }
        }
    }

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var modelContext: ModelContext?
    private var cachedArtworkURL: String = ""
    private var isSeeking = false
    private var seekGeneration = 0
    private var isPlayingLocalFile = false

    private init() {
        configureAudioSession()
        configureRemoteCommands()
    }

    func attachModelContext(_ context: ModelContext) {
        self.modelContext = context
    }

    // MARK: - Audio Session & Remote Commands

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [.allowAirPlay])
            try session.setActive(true)
        } catch {
            print("[YM] AudioSession error: \(error)")
        }
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.playNext() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.playPrevious() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let pos = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: pos.positionTime) }
            return .success
        }
    }

    // MARK: - Playback API

    func play(song: Song, inQueue newQueue: [Song]? = nil) {
        if let newQueue, !newQueue.isEmpty {
            queue = newQueue
            currentIndex = newQueue.firstIndex(where: { $0.uid == song.uid }) ?? 0
        } else if let idx = queue.firstIndex(where: { $0.uid == song.uid }) {
            currentIndex = idx
        } else {
            queue.append(song)
            currentIndex = queue.count - 1
        }

        currentSong = song
        currentTime = 0
        duration = 0
        lyrics = []
        activeLyricIndex = nil
        errorBanner = nil
        isBuffering = true
        recordHistory(song)

        Task {
            await loadArtworkAndPalette(for: song)
            async let lyricTask: Void = loadLyrics(for: song)
            await startPlayback(for: song)
            _ = await lyricTask
        }
    }

    func togglePlayPause() {
        if isPlaying { pause() } else { resume() }
    }

    func pause() {
        player?.pause()
        syncAnchorTime = currentTime
        syncAnchorDate = Date()
        isPlaying = false
        updateNowPlayingInfo()
    }

    func resume() {
        guard player != nil else {
            if let song = currentSong { play(song: song) }
            return
        }
        syncAnchorTime = currentTime
        syncAnchorDate = Date()
        player?.play()
        isPlaying = true
        updateNowPlayingInfo()
    }

    func seek(to time: TimeInterval) {
        let maxTime = duration > 0 ? duration : max(time, 0)
        let clamped = max(0, min(time, maxTime))
        currentTime = clamped
        syncAnchorTime = clamped
        syncAnchorDate = Date()
        updateActiveLyric(at: clamped)
        updateNowPlayingInfo()

        guard let player else { return }
        seekGeneration += 1
        let gen = seekGeneration
        isSeeking = true
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        // Exact seeking on local files; small tolerance on HTTP streams avoids multi-second decode stalls.
        let tol: CMTime = isPlayingLocalFile ? .zero : CMTime(seconds: 0.5, preferredTimescale: 600)
        let wasPlaying = isPlaying

        player.seek(to: target, toleranceBefore: tol, toleranceAfter: tol) { [weak self] finished in
            Task { @MainActor in
                guard let self, self.seekGeneration == gen else { return }
                self.isSeeking = false
                if finished {
                    let actual = player.currentTime().seconds
                    if actual.isFinite && actual >= 0 {
                        self.currentTime = actual
                        self.syncAnchorTime = actual
                        self.syncAnchorDate = Date()
                        self.updateActiveLyric(at: actual)
                    }
                    if wasPlaying {
                        player.play()
                    }
                    self.updateNowPlayingInfo()
                }
            }
        }
    }

    func playNext() {
        guard !queue.isEmpty else { return }
        if isShuffle && queue.count > 1 {
            var next = Int.random(in: 0..<queue.count)
            if next == currentIndex { next = (next + 1) % queue.count }
            currentIndex = next
        } else if currentIndex + 1 < queue.count {
            currentIndex += 1
        } else if repeatMode == .all {
            currentIndex = 0
        } else {
            pause()
            return
        }
        play(song: queue[currentIndex])
    }

    func playPrevious() {
        guard !queue.isEmpty else { return }
        if currentTime > 3 {
            seek(to: 0)
            return
        }
        if currentIndex - 1 >= 0 {
            currentIndex -= 1
        } else if repeatMode == .all {
            currentIndex = queue.count - 1
        } else {
            seek(to: 0)
            return
        }
        play(song: queue[currentIndex])
    }

    func cycleRepeatMode() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }

    func removeFromQueue(at offsets: IndexSet) {
        queue.remove(atOffsets: offsets)
        if let cur = currentSong, let idx = queue.firstIndex(where: { $0.uid == cur.uid }) {
            currentIndex = idx
        } else {
            currentIndex = 0
        }
    }

    // MARK: - Internal Loading

    private func startPlayback(for song: Song) async {
        cleanupPlayerObservers()

        // Prefer offline downloaded file if available
        if let localURL = DownloadManager.shared.localAudioURL(for: song.uid) {
            isPlayingLocalFile = true
            let item = AVPlayerItem(url: localURL)
            attachAndPlay(item: item, song: song)
            return
        }

        isPlayingLocalFile = false
        guard let streamURL = await LenoSourceService.shared.resolveDirectURL(for: song) else {
            if currentSong?.uid == song.uid {
                isBuffering = false
                isPlaying = false
                errorBanner = "未能获取播放直链（可尝试切换音源）"
            }
            return
        }

        // Guard against race if user tapped another song quickly
        guard currentSong?.uid == song.uid else { return }

        let headers = await LenoSourceService.shared.headers(for: song.source)
        let asset = AVURLAsset(url: streamURL, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)
        // Keep forward buffer lean so seeking over HTTP resumes almost immediately.
        item.preferredForwardBufferDuration = 2.5
        attachAndPlay(item: item, song: song)
    }

    private func attachAndPlay(item: AVPlayerItem, song: Song) {
        if player == nil {
            player = AVPlayer(playerItem: item)
            player?.automaticallyWaitsToMinimizeStalling = true
        } else {
            player?.replaceCurrentItem(with: item)
        }

        statusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            Task { @MainActor in
                guard let self else { return }
                switch observed.status {
                case .readyToPlay:
                    self.isBuffering = false
                    let dur = observed.duration.seconds
                    if dur.isFinite && dur > 0 { self.duration = dur }
                    self.updateNowPlayingInfo()
                case .failed:
                    self.isBuffering = false
                    self.isPlaying = false
                    self.errorBanner = "播放失败：\(observed.error?.localizedDescription ?? "格式或网络异常")"
                default:
                    break
                }
            }
        }

        timeObserver = player?.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                guard let self, !self.isSeeking else { return }
                let sec = time.seconds
                guard sec.isFinite else { return }
                if abs(sec - self.currentTime) >= 0.08 {
                    self.currentTime = sec
                    self.syncAnchorTime = sec
                    self.syncAnchorDate = Date()
                }
                if let dur = self.player?.currentItem?.duration.seconds, dur.isFinite && dur > 0, abs(dur - self.duration) > 0.5 {
                    self.duration = dur
                }
                self.updateActiveLyric(at: sec)
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.repeatMode == .one {
                    self.seek(to: 0)
                    self.resume()
                } else {
                    self.playNext()
                }
            }
        }

        player?.play()
        syncAnchorTime = 0
        syncAnchorDate = Date()
        isPlaying = true
        updateNowPlayingInfo()
    }

    private func cleanupPlayerObservers() {
        if let obs = timeObserver {
            player?.removeTimeObserver(obs)
            timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        statusObservation?.invalidate()
        statusObservation = nil
    }

    private func loadLyrics(for song: Song) async {
        // Offline lyric first
        if let local = DownloadManager.shared.localLyricText(for: song.uid) {
            if currentSong?.uid == song.uid {
                lyrics = LyricParser.parse(local)
                updateActiveLyric(at: currentTime)
            }
            return
        }
        let parsed = await LenoSourceService.shared.fetchLyrics(for: song, mode: lyricMode)
        if currentSong?.uid == song.uid {
            lyrics = parsed
            updateActiveLyric(at: currentTime)
        }
    }

    private func loadArtworkAndPalette(for song: Song) async {
        guard let url = await LenoSourceService.shared.resolveCoverURL(for: song) else {
            if currentSong?.uid == song.uid {
                artworkImage = nil
                withAnimation(.easeInOut(duration: 0.9)) {
                    palette = ArtworkColorExtractor.defaultPalette
                }
            }
            return
        }
        if cachedArtworkURL == url.absoluteString, artworkImage != nil { return }
        if let (data, _) = try? await URLSession.shared.data(from: url),
           let img = UIImage(data: data),
           currentSong?.uid == song.uid {
            cachedArtworkURL = url.absoluteString
            artworkImage = img
            let newPalette = ArtworkColorExtractor.extractPalette(from: img)
            withAnimation(.easeInOut(duration: 0.9)) {
                palette = newPalette
            }
            updateNowPlayingInfo()
        }
    }

    private func updateActiveLyric(at time: TimeInterval) {
        guard !lyrics.isEmpty else {
            activeLyricIndex = nil
            return
        }
        var found: Int? = nil
        for i in lyrics.indices {
            if lyrics[i].time <= time + 0.08 {
                found = i
            } else {
                break
            }
        }
        if found != activeLyricIndex {
            activeLyricIndex = found
        }
    }

    private func updateNowPlayingInfo() {
        guard let song = currentSong else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.name,
            MPMediaItemPropertyArtist: song.artist,
            MPMediaItemPropertyAlbumTitle: song.album,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        if let img = artworkImage {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func recordHistory(_ song: Song) {
        guard let ctx = modelContext else { return }
        let uid = song.uid
        let desc = FetchDescriptor<PlayHistoryItem>(predicate: #Predicate { $0.uid == uid })
        if let existing = try? ctx.fetch(desc).first {
            existing.playedAt = Date()
            existing.playCount += 1
        } else {
            ctx.insert(PlayHistoryItem(song: song))
        }
        try? ctx.save()
    }
}
