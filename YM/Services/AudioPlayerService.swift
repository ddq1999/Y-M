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
    /// True only when AVPlayer is actively rendering audio (not paused and not stalling/buffering).
    @Published var isActuallyPlaying = false
    @Published var isBuffering = false
    @Published var repeatMode: RepeatMode = .all
    @Published var isShuffle = false
    @Published var lyrics: [LyricLine] = []
    @Published var activeLyricIndex: Int?
    @Published var artworkImage: UIImage?
    @Published var palette: [Color] = ArtworkColorExtractor.defaultPalette
    @Published var errorBanner: String?
    @Published var infoBanner: String?
    @Published var isNowPlayingPresented = false
    @Published var lyricMode: LyricMode = .both
    @Published private(set) var currentLyricSourceName: String = ""
    @Published private(set) var isSwitchingLyric = false
    /// Global default offset (e.g. for Bluetooth latency). Defaults to 0.0s for exact sync.
    @Published var globalLyricOffset: TimeInterval = UserDefaults.standard.object(forKey: "ym.globalLyricOffset") as? Double ?? 0.0 {
        didSet {
            UserDefaults.standard.set(globalLyricOffset, forKey: "ym.globalLyricOffset")
            updateActiveLyric(at: clock.currentTime)
        }
    }
    /// Per-song timing offset in seconds (saved individually per song UID so nudging one song never shifts others).
    @Published var songLyricOffset: TimeInterval = 0.0 {
        didSet {
            if let uid = currentSong?.uid {
                savePerSongOffset(songLyricOffset, for: uid)
            }
            updateActiveLyric(at: clock.currentTime)
        }
    }
    /// Combined effective lyric offset (global + per-song).
    var effectiveLyricOffset: TimeInterval { globalLyricOffset + songLyricOffset }
    @Published private(set) var audioSessionCategoryName: String = ""

    let clock = PlaybackClock.shared

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var lyricTickObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var mediaResetObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var modelContext: ModelContext?
    private var cachedArtworkURL: String = ""
    private var playTask: Task<Void, Never>?
    private var isSeeking = false
    private var seekGeneration = 0
    private var isPlayingLocalFile = false
    private var attemptedFallbackUID: String?

    private init() {
        configureAudioSession()
        configureRemoteCommands()
        configureSessionNotifications()
    }

    func attachModelContext(_ context: ModelContext) {
        self.modelContext = context
    }

    // MARK: - Audio Session, Interruptions & Remote Commands

    private func configureAudioSession() {
        ensureAudioSessionActive()
    }

    /// Configures `.playback` for background / lock-screen / Dynamic Island playback.
    /// IMPORTANT: Do NOT pass `.allowAirPlay` with `.playback` — Apple only allows `.allowAirPlay`
    /// with `.playAndRecord` and throws OSStatus -50 on `.playback` (which silently falls back to
    /// `.soloAmbient` and mutes background audio!). AirPlay is enabled automatically on `.playback`.
    func ensureAudioSessionActive() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            try session.setActive(true)
        } catch {
            do {
                try session.setCategory(.playback, mode: .default)
                try session.setActive(true)
            } catch {
                print("[YM] AudioSession fallback error: \(error)")
            }
        }
        audioSessionCategoryName = session.category.rawValue
    }

    private func configureSessionNotifications() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeVal) else { return }
            let optionsVal = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsVal)
            Task { @MainActor in
                guard let self else { return }
                switch type {
                case .began:
                    self.isPlaying = false
                    self.isActuallyPlaying = false
                    self.updateNowPlayingInfo()
                case .ended:
                    if options.contains(.shouldResume) {
                        self.ensureAudioSessionActive()
                        self.resume()
                    }
                @unknown default:
                    break
                }
            }
        }

        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let reasonVal = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: reasonVal),
                  reason == .oldDeviceUnavailable else { return }
            Task { @MainActor in
                self?.pause()
            }
        }

        mediaResetObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.ensureAudioSessionActive()
            }
        }
    }

    private func configureRemoteCommands() {
        UIApplication.shared.beginReceivingRemoteControlEvents()
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true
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

        playTask?.cancel()
        ensureAudioSessionActive()
        StreamCacheManager.shared.cancelPreCache(exceptUID: song.uid)
        attemptedFallbackUID = nil
        isSeeking = false
        seekGeneration += 1

        currentSong = song
        songLyricOffset = loadPerSongOffset(for: song.uid)
        currentLyricSourceName = song.sourceDisplayName
        clock.reset()
        lyrics = []
        activeLyricIndex = nil
        errorBanner = nil
        infoBanner = nil
        isBuffering = true
        isPlaying = true
        isActuallyPlaying = false
        recordHistory(song)

        // Launch audio playback, artwork, and lyrics IN PARALLEL so audio starts immediately.
        playTask = Task { [weak self] in
            guard let self else { return }
            async let audioTask: Void = self.startPlayback(for: song, allowFallback: true)
            async let artTask: Void = self.loadArtworkAndPalette(for: song)
            async let lyricTask: Void = self.loadLyrics(for: song)
            _ = await (audioTask, artTask, lyricTask)
        }
    }

    func togglePlayPause() {
        if isPlaying { pause() } else { resume() }
    }

    func pause() {
        player?.pause()
        let nowSec = livePlayerSeconds() ?? clock.currentTime
        clock.update(time: nowSec)
        isPlaying = false
        isActuallyPlaying = false
        updateNowPlayingInfo()
    }

    func resume() {
        ensureAudioSessionActive()
        guard let player else {
            if let song = currentSong { play(song: song) }
            return
        }
        let nowSec = livePlayerSeconds() ?? clock.currentTime
        clock.anchor(at: nowSec)
        isPlaying = true
        player.play()
        updateNowPlayingInfo()
    }

    func seek(to time: TimeInterval) {
        let maxTime = clock.duration > 0 ? clock.duration : max(time, 0)
        let clamped = max(0, min(time, maxTime))
        clock.update(time: clamped)
        updateActiveLyric(at: clamped)
        updateNowPlayingInfo()

        guard let player else { return }

        // If we started on a remote HTTP stream, check if background pre-cache has now finished!
        // Switching to the cached local file makes seeking instant (0ms network wait).
        if !isPlayingLocalFile,
           let song = currentSong,
           let cachedURL = StreamCacheManager.shared.cachedFileURL(for: song) {
            hotSwapToLocalFile(cachedURL, seekTo: clamped, resumePlayback: isPlaying)
            return
        }

        seekGeneration += 1
        let gen = seekGeneration
        isSeeking = true
        if !isPlayingLocalFile {
            isBuffering = true
            isActuallyPlaying = false
        }
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        let tol: CMTime = isPlayingLocalFile ? .zero : CMTime(seconds: 0.3, preferredTimescale: 600)
        let shouldResume = isPlaying

        player.seek(to: target, toleranceBefore: tol, toleranceAfter: tol) { [weak self] finished in
            Task { @MainActor in
                guard let self, self.seekGeneration == gen else { return }
                self.isSeeking = false
                if finished {
                    let actual = player.currentTime().seconds
                    if actual.isFinite && actual >= 0 {
                        self.clock.update(time: actual)
                        self.updateActiveLyric(at: actual)
                    }
                    if shouldResume {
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
        if clock.currentTime > 3 {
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

    func cycleLyricMode() {
        switch lyricMode {
        case .both: lyricMode = .orig
        case .orig: lyricMode = .trans
        case .trans: lyricMode = .both
        }
    }

    // MARK: - Queue Manipulation

    func playNextInsert(_ song: Song) {
        if let existing = queue.firstIndex(where: { $0.uid == song.uid }) {
            if existing == currentIndex { return }
            queue.remove(at: existing)
            if existing < currentIndex { currentIndex -= 1 }
        }
        let insertIdx = min(currentIndex + 1, queue.count)
        queue.insert(song, at: insertIdx)
        DownloadManager.shared.toastMessage = "已设为下一首播放「\(song.name)」"
    }

    func appendToQueue(_ song: Song) {
        if !queue.contains(where: { $0.uid == song.uid }) {
            queue.append(song)
        }
        DownloadManager.shared.toastMessage = "已加入待播清单「\(song.name)」"
    }

    func moveQueue(from source: IndexSet, to destination: Int) {
        let activeUID = currentSong?.uid
        queue.move(fromOffsets: source, toOffset: destination)
        if let activeUID, let idx = queue.firstIndex(where: { $0.uid == activeUID }) {
            currentIndex = idx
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

    func clearUpcomingQueue() {
        guard let cur = currentSong else {
            queue.removeAll()
            currentIndex = 0
            return
        }
        queue = [cur]
        currentIndex = 0
    }

    // MARK: - Internal Loading & Smart Fallback

    private func startPlayback(for song: Song, allowFallback: Bool) async {
        cleanupPlayerObservers()

        // 1. Offline downloaded file (precise timing enabled)
        if let localURL = DownloadManager.shared.localAudioURL(for: song.uid) {
            isPlayingLocalFile = true
            let asset = AVURLAsset(url: localURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            let item = AVPlayerItem(asset: asset)
            attachAndPlay(item: item, song: song, allowFallback: false)
            return
        }

        // 2. Previously cached stream file (instant start + instant seek + precise timing)
        if let cachedURL = StreamCacheManager.shared.cachedFileURL(for: song) {
            isPlayingLocalFile = true
            let asset = AVURLAsset(url: cachedURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            let item = AVPlayerItem(asset: asset)
            attachAndPlay(item: item, song: song, allowFallback: allowFallback)
            return
        }

        // 3. Remote stream + silent background full-track pre-cache
        isPlayingLocalFile = false
        guard let streamURL = await LenoSourceService.shared.resolveDirectURL(for: song) else {
            guard currentSong?.uid == song.uid, !Task.isCancelled else { return }
            if allowFallback {
                await tryFallbackSource(for: song)
            } else {
                isBuffering = false
                isPlaying = false
                isActuallyPlaying = false
                errorBanner = "未能获取播放直链（可在搜索中切换音源）"
            }
            return
        }

        guard currentSong?.uid == song.uid, !Task.isCancelled else { return }

        let headers = await LenoSourceService.shared.headers(for: song.source)
        guard currentSong?.uid == song.uid, !Task.isCancelled else { return }

        StreamCacheManager.shared.startPreCache(song: song, streamURL: streamURL, headers: headers)

        let asset = AVURLAsset(url: streamURL, options: [
            "AVURLAssetHTTPHeaderFieldsKey": headers,
            AVURLAssetPreferPreciseDurationAndTimingKey: true
        ])
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 2.0
        attachAndPlay(item: item, song: song, allowFallback: allowFallback)
    }

    private func hotSwapToLocalFile(_ localURL: URL, seekTo targetSec: TimeInterval, resumePlayback: Bool) {
        guard let song = currentSong else { return }
        cleanupPlayerObservers()
        isPlayingLocalFile = true
        let asset = AVURLAsset(url: localURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let item = AVPlayerItem(asset: asset)
        attachAndPlay(item: item, song: song, allowFallback: false, initialSeek: targetSec, autoStart: resumePlayback)
    }

    private func tryFallbackSource(for original: Song) async {
        guard attemptedFallbackUID != original.uid else {
            isBuffering = false
            isPlaying = false
            isActuallyPlaying = false
            errorBanner = "未能获取播放直链（请尝试其他音源）"
            return
        }
        attemptedFallbackUID = original.uid
        infoBanner = "正在尝试其他音源…"

        let altSources = LenoSourceService.shared.sources
            .filter { $0.available && $0.id != original.source }
            .map(\.id)
        let keyword = "\(original.name) \(original.artist)"

        for src in altSources {
            guard currentSong?.uid == original.uid, !Task.isCancelled else { return }
            let candidates = await LenoSourceService.shared.search(keyword: keyword, sourceIDs: [src], limitPerSource: 5)
            guard let best = pickBestMatch(for: original, from: candidates) else { continue }
            if let url = await LenoSourceService.shared.resolveDirectURL(for: best) {
                guard currentSong?.uid == original.uid, !Task.isCancelled else { return }
                let headers = await LenoSourceService.shared.headers(for: best.source)
                StreamCacheManager.shared.startPreCache(song: original, streamURL: url, headers: headers)
                let asset = AVURLAsset(url: url, options: [
                    "AVURLAssetHTTPHeaderFieldsKey": headers,
                    AVURLAssetPreferPreciseDurationAndTimingKey: true
                ])
                let item = AVPlayerItem(asset: asset)
                item.preferredForwardBufferDuration = 2.0
                infoBanner = "已自动切换至 \(best.sourceDisplayName) 播放"
                attachAndPlay(item: item, song: original, allowFallback: false)
                // Keep lyrics in sync with the fallback audio master!
                Task { [weak self] in
                    await self?.loadLyrics(for: best, expectedUID: original.uid)
                }
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(3.0))
                    if self.infoBanner?.contains("已自动切换") == true { self.infoBanner = nil }
                }
                return
            }
        }

        if currentSong?.uid == original.uid {
            infoBanner = nil
            isBuffering = false
            isPlaying = false
            isActuallyPlaying = false
            errorBanner = "各音源均暂不可播此曲"
        }
    }

    private func pickBestMatch(for target: Song, from list: [Song]) -> Song? {
        let tName = normalizeTitle(target.name)
        let tArtist = normalizeTitle(target.artist)
        var best: (Song, Int)? = nil
        for s in list {
            let n = normalizeTitle(s.name)
            let a = normalizeTitle(s.artist)
            var score = 0
            if n == tName { score += 50 }
            else if n.contains(tName) || tName.contains(n) { score += 25 }
            if !tArtist.isEmpty && (a.contains(tArtist) || tArtist.contains(a)) { score += 30 }
            if s.isLossless { score += 5 }
            if score >= 35, score > (best?.1 ?? -1) {
                best = (s, score)
            }
        }
        return best?.0
    }

    private func normalizeTitle(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "(", with: "")
            .replacingOccurrences(of: ")", with: "")
            .replacingOccurrences(of: "（", with: "")
            .replacingOccurrences(of: "）", with: "")
    }

    private func attachAndPlay(
        item: AVPlayerItem,
        song: Song,
        allowFallback: Bool,
        initialSeek: TimeInterval? = nil,
        autoStart: Bool = true
    ) {
        if player == nil {
            player = AVPlayer(playerItem: item)
            // CRITICAL: Keep true so AVPlayer's timebase only advances once real audio frames are ready to render.
            // Setting false + playImmediately causes player.currentTime() to run ahead of audible sound!
            player?.automaticallyWaitsToMinimizeStalling = true
        } else {
            player?.automaticallyWaitsToMinimizeStalling = true
            player?.replaceCurrentItem(with: item)
        }

        // Observe real hardware playback state (playing / waitingToPlay / paused)
        timeControlObservation = player?.observe(\.timeControlStatus, options: [.new]) { [weak self] avPlayer, _ in
            Task { @MainActor in
                guard let self else { return }
                let nowSec = avPlayer.currentTime().seconds
                switch avPlayer.timeControlStatus {
                case .playing:
                    self.isBuffering = false
                    self.isActuallyPlaying = true
                    if nowSec.isFinite && nowSec >= 0 {
                        self.clock.update(time: nowSec)
                    }
                    self.updateNowPlayingInfo()
                case .waitingToPlayAtSpecifiedRate:
                    self.isBuffering = true
                    self.isActuallyPlaying = false
                    if nowSec.isFinite && nowSec >= 0 {
                        self.clock.anchor(at: nowSec)
                    }
                case .paused:
                    self.isActuallyPlaying = false
                    self.isBuffering = false
                    if nowSec.isFinite && nowSec >= 0 {
                        self.clock.anchor(at: nowSec)
                    }
                @unknown default:
                    break
                }
            }
        }

        statusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            Task { @MainActor in
                guard let self else { return }
                switch observed.status {
                case .readyToPlay:
                    let dur = observed.duration.seconds
                    if dur.isFinite && dur > 0 { self.clock.duration = dur }
                    if let initialSeek, initialSeek > 0 {
                        self.player?.seek(to: CMTime(seconds: initialSeek, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                            Task { @MainActor in
                                self.clock.update(time: initialSeek)
                                self.updateActiveLyric(at: initialSeek)
                                if autoStart { self.player?.play() }
                                self.updateNowPlayingInfo()
                            }
                        }
                    } else {
                        self.updateNowPlayingInfo()
                    }
                case .failed:
                    if allowFallback && self.currentSong?.uid == song.uid {
                        await self.tryFallbackSource(for: song)
                    } else {
                        self.isBuffering = false
                        self.isPlaying = false
                        self.isActuallyPlaying = false
                        self.errorBanner = "播放失败：\(observed.error?.localizedDescription ?? "格式或网络异常")"
                    }
                default:
                    break
                }
            }
        }

        // 1. UI scrubber clock (4Hz) — isolated in PlaybackClock so search/library lists NEVER re-render!
        timeObserver = player?.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, !self.isSeeking else { return }
                let sec = time.seconds
                guard sec.isFinite && sec >= 0 else { return }
                let dur = self.player?.currentItem?.duration.seconds
                self.clock.update(time: sec, duration: dur)
            }
        }

        // 2. High-precision lyric line tracker (20Hz) — only publishes when crossing a line boundary (0 extra redraws!)
        lyricTickObserver = player?.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.05, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, !self.isSeeking else { return }
                let sec = time.seconds
                guard sec.isFinite && sec >= 0 else { return }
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

        if initialSeek == nil && autoStart {
            player?.play()
            clock.anchor(at: 0)
            isPlaying = true
        } else if !autoStart {
            isPlaying = false
        }
        updateNowPlayingInfo()
    }

    private func cleanupPlayerObservers() {
        if let obs = timeObserver {
            player?.removeTimeObserver(obs)
            timeObserver = nil
        }
        if let lobs = lyricTickObserver {
            player?.removeTimeObserver(lobs)
            lyricTickObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        statusObservation?.invalidate()
        statusObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
    }

    private func livePlayerSeconds() -> TimeInterval? {
        guard let sec = player?.currentTime().seconds, sec.isFinite, sec >= 0 else { return nil }
        return sec
    }

    private func loadLyrics(for song: Song, expectedUID: String? = nil) async {
        let targetUID = expectedUID ?? song.uid
        // Offline lyric first (only when loading the original song itself)
        if expectedUID == nil, let local = DownloadManager.shared.localLyricText(for: song.uid) {
            if currentSong?.uid == targetUID {
                lyrics = LyricParser.parse(local)
                currentLyricSourceName = song.sourceDisplayName
                updateActiveLyric(at: clock.currentTime)
            }
            return
        }
        // Always fetch `.both` so switching Orig / Trans / Both is instantaneous in-memory!
        let parsed = await LenoSourceService.shared.fetchLyrics(for: song, mode: .both)
        if currentSong?.uid == targetUID {
            lyrics = parsed
            currentLyricSourceName = song.sourceDisplayName
            updateActiveLyric(at: clock.currentTime)
        }
    }

    /// Manually fetch and apply lyrics from another music source for the currently playing song.
    func switchLyricSource(to sourceID: String) async {
        guard let song = currentSong, !isSwitchingLyric else { return }
        isSwitchingLyric = true
        defer { isSwitchingLyric = false }

        if sourceID == song.source {
            await loadLyrics(for: song)
            infoBanner = "已恢复 \(song.sourceDisplayName) 歌词"
            clearInfoBannerLater()
            return
        }

        let keyword = "\(song.name) \(song.artist)"
        let candidates = await LenoSourceService.shared.search(keyword: keyword, sourceIDs: [sourceID], limitPerSource: 5)
        guard currentSong?.uid == song.uid else { return }
        let matched = pickBestMatch(for: song, from: candidates) ?? candidates.first
        guard let best = matched else {
            infoBanner = "未在所选音源找到匹配歌词"
            clearInfoBannerLater()
            return
        }
        let parsed = await LenoSourceService.shared.fetchLyrics(for: best, mode: .both)
        guard currentSong?.uid == song.uid else { return }
        if !parsed.isEmpty {
            lyrics = parsed
            currentLyricSourceName = best.sourceDisplayName
            updateActiveLyric(at: clock.currentTime)
            infoBanner = "已切换为 \(best.sourceDisplayName) 歌词"
        } else {
            infoBanner = "\(best.sourceDisplayName) 暂无此曲歌词"
        }
        clearInfoBannerLater()
    }

    private func clearInfoBannerLater() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            self.infoBanner = nil
        }
    }

    private func loadPerSongOffset(for uid: String) -> TimeInterval {
        let dict = UserDefaults.standard.dictionary(forKey: "ym.perSongLyricOffset") as? [String: Double]
        return dict?[uid] ?? 0.0
    }

    private func savePerSongOffset(_ value: TimeInterval, for uid: String) {
        var dict = (UserDefaults.standard.dictionary(forKey: "ym.perSongLyricOffset") as? [String: Double]) ?? [:]
        if abs(value) < 0.001 {
            dict.removeValue(forKey: uid)
        } else {
            dict[uid] = value
        }
        UserDefaults.standard.set(dict, forKey: "ym.perSongLyricOffset")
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

    /// Real hardware audio output latency (e.g. ~0.02s speaker, ~0.20s Bluetooth/AirPods).
    var hardwareOutputLatency: TimeInterval {
        let lat = AVAudioSession.sharedInstance().outputLatency
        return lat.isFinite ? min(max(lat, 0), 0.6) : 0
    }

    private func updateActiveLyric(at time: TimeInterval) {
        guard !lyrics.isEmpty else {
            activeLyricIndex = nil
            return
        }
        // Compensate hardware output latency so lyrics match what your ears actually hear.
        let effectiveTime = max(0, time - hardwareOutputLatency + effectiveLyricOffset)
        var found: Int? = nil
        for i in lyrics.indices {
            if lyrics[i].time <= effectiveTime {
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
        guard let song = currentSong else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.name,
            MPMediaItemPropertyArtist: song.artist,
            MPMediaItemPropertyAlbumTitle: song.album,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyIsLiveStream: false,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: clock.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isActuallyPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0
        ]
        if clock.duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = clock.duration
        }
        if let img = artworkImage {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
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
