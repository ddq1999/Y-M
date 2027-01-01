import Foundation
import SwiftData

// Matches LenoMusicSources `songrow.leno` wire contract (F_ID=0 .. F_SUBDIR=12)
struct Song: Identifiable, Hashable, Codable {
    let uid: String
    let id: String
    let name: String
    let artist: String
    let album: String
    let durationText: String
    let ext: String
    let sizeText: String
    let sizeBytes: Int64
    let source: String
    let directURLHint: String
    let coverURL: String
    let rawRow: [String]

    var uniqueKey: String { uid }

    static func from(row: [String], fallbackSource: String = "") -> Song? {
        guard row.count >= 2 else { return nil }
        let id = row[safe: 0] ?? ""
        let name = row[safe: 1] ?? ""
        guard !id.isEmpty, !name.isEmpty else { return nil }
        let artist = row[safe: 2] ?? "未知歌手"
        let album = row[safe: 3] ?? ""
        let duration = row[safe: 4] ?? ""
        let ext = (row[safe: 5] ?? "mp3").lowercased()
        let sizeText = row[safe: 6] ?? ""
        let bytes = Int64(row[safe: 7] ?? "0") ?? 0
        let rawSrc = row[safe: 8] ?? ""
        let src = rawSrc.isEmpty ? (fallbackSource.isEmpty ? "kuwo" : fallbackSource) : rawSrc
        let url = row[safe: 9] ?? ""
        let cover = row[safe: 10] ?? ""
        return Song(
            uid: "\(src)::\(id)",
            id: id,
            name: name,
            artist: artist,
            album: album,
            durationText: duration,
            ext: ext.isEmpty ? "mp3" : ext,
            sizeText: sizeText,
            sizeBytes: bytes,
            source: src,
            directURLHint: url,
            coverURL: cover,
            rawRow: row
        )
    }

    var isLossless: Bool {
        ["flac", "wav", "ape", "alac", "dsf", "dff"].contains(ext.lowercased())
    }

    var qualityBadge: String {
        switch ext.lowercased() {
        case "flac", "wav", "alac", "ape": return "无损 \(ext.uppercased())"
        case "dsf", "dff": return "DSD"
        case "m4a", "aac": return "AAC"
        default: return ext.uppercased()
        }
    }

    var sourceDisplayName: String {
        switch source {
        case "kuwo": return "酷我"
        case "netease": return "网易云"
        case "kugou": return "酷狗"
        case "qq": return "QQ"
        case "yinyueku": return "音乐库"
        default: return source
        }
    }

    var rowJSON: String {
        guard let data = try? JSONSerialization.data(withJSONObject: rawRow),
              let s = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return s
    }
}

struct SongSourceInfo: Identifiable, Hashable {
    let id: String
    let name: String
    let available: Bool
    let note: String
}

struct LyricWord: Identifiable, Hashable {
    let id = UUID()
    let text: String
    let start: TimeInterval
    let end: TimeInterval
}

struct LyricLine: Identifiable, Hashable {
    let id = UUID()
    let time: TimeInterval
    let text: String
    var translation: String?
    var words: [LyricWord] = []

    var hasWordTiming: Bool { !words.isEmpty }
}

enum LyricMode: String, CaseIterable, Identifiable {
    case both = "both"
    case orig = "orig"
    case trans = "trans"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .both: return "双语"
        case .orig: return "原文"
        case .trans: return "译文"
        }
    }
}

enum RepeatMode: String, CaseIterable {
    case off
    case all
    case one

    var systemImage: String {
        switch self {
        case .off: return "repeat"
        case .all: return "repeat"
        case .one: return "repeat.1"
        }
    }
}

// MARK: - SwiftData Persistence Models

@Model
final class FavoriteSong {
    @Attribute(.unique) var uid: String
    var songJSON: Data
    var addedAt: Date

    init(song: Song) {
        self.uid = song.uid
        self.songJSON = (try? JSONEncoder().encode(song)) ?? Data()
        self.addedAt = Date()
    }

    var song: Song? {
        try? JSONDecoder().decode(Song.self, from: songJSON)
    }
}

@Model
final class PlayHistoryItem {
    @Attribute(.unique) var uid: String
    var songJSON: Data
    var playedAt: Date
    var playCount: Int

    init(song: Song, playCount: Int = 1) {
        self.uid = song.uid
        self.songJSON = (try? JSONEncoder().encode(song)) ?? Data()
        self.playedAt = Date()
        self.playCount = playCount
    }

    var song: Song? {
        try? JSONDecoder().decode(Song.self, from: songJSON)
    }
}

@Model
final class UserPlaylist {
    @Attribute(.unique) var id: UUID
    var name: String
    var note: String
    var createdAt: Date
    @Relationship(deleteRule: .cascade) var tracks: [PlaylistTrack] = []

    init(name: String, note: String = "") {
        self.id = UUID()
        self.name = name
        self.note = note
        self.createdAt = Date()
    }
}

@Model
final class PlaylistTrack {
    var id: UUID
    var uid: String
    var songJSON: Data
    var orderIndex: Int
    var addedAt: Date
    var playlist: UserPlaylist?

    init(song: Song, orderIndex: Int, playlist: UserPlaylist? = nil) {
        self.id = UUID()
        self.uid = song.uid
        self.songJSON = (try? JSONEncoder().encode(song)) ?? Data()
        self.orderIndex = orderIndex
        self.addedAt = Date()
        self.playlist = playlist
    }

    var song: Song? {
        try? JSONDecoder().decode(Song.self, from: songJSON)
    }
}

@Model
final class DownloadedTrack {
    @Attribute(.unique) var uid: String
    var songJSON: Data
    var relativeAudioPath: String
    var relativeLyricPath: String?
    var fileSize: Int64
    var downloadedAt: Date

    init(song: Song, relativeAudioPath: String, relativeLyricPath: String?, fileSize: Int64) {
        self.uid = song.uid
        self.songJSON = (try? JSONEncoder().encode(song)) ?? Data()
        self.relativeAudioPath = relativeAudioPath
        self.relativeLyricPath = relativeLyricPath
        self.fileSize = fileSize
        self.downloadedAt = Date()
    }

    var song: Song? {
        try? JSONDecoder().decode(Song.self, from: songJSON)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
