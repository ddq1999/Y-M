import Foundation

/// Parses standard `.lrc` and LenoMusic word-by-word `.lrcx` lyrics.
/// Supports:
/// - `[mm:ss.xx]` / `[mm:ss.xxx]` timestamps (including multiple per line)
/// - `<start_ms,dur_ms>` word-by-word tags (Kuwo lrcx style)
/// - `<0,0>` or duplicate-timestamp bilingual translation merging
enum LyricParser {
    private static let lineTimeRegex = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#)
    private static let wordTagRegex = try! NSRegularExpression(pattern: #"<(\d+),(\d+)>"#)

    static func parse(_ raw: String) -> [LyricLine] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var parsed: [LyricLine] = []

        for rawLine in normalized.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            let matches = lineTimeRegex.matches(in: line, range: fullRange)
            guard !matches.isEmpty else { continue }

            var timestamps: [TimeInterval] = []
            for m in matches {
                let minStr = nsLine.substring(with: m.range(at: 1))
                let secStr = nsLine.substring(with: m.range(at: 2))
                let fracRange = m.range(at: 3)
                var frac: TimeInterval = 0
                if fracRange.location != NSNotFound {
                    let fracStr = nsLine.substring(with: fracRange)
                    let val = TimeInterval(fracStr) ?? 0
                    frac = fracStr.count == 3 ? val / 1000.0 : (fracStr.count == 2 ? val / 100.0 : val / 10.0)
                }
                let secs = (TimeInterval(minStr) ?? 0) * 60 + (TimeInterval(secStr) ?? 0) + frac
                timestamps.append(secs)
            }

            let contentStart = matches.last!.range.location + matches.last!.range.length
            let content = nsLine.substring(from: contentStart).trimmingCharacters(in: .whitespaces)
            if content.isEmpty { continue }

            // Check for `<0,0>` translation lead marker used in LenoMusic `.lrcx`
            let isZeroLeadTrans = content.hasPrefix("<0,0>")
            let (plainText, words) = extractWords(content: content, lineStart: timestamps[0])
            let trimmedPlain = plainText.trimmingCharacters(in: .whitespaces)
            guard !trimmedPlain.isEmpty else { continue }

            if isZeroLeadTrans, let lastIdx = parsed.indices.last {
                if let existing = parsed[lastIdx].translation, !existing.isEmpty {
                    parsed[lastIdx].translation = existing + " " + trimmedPlain
                } else {
                    parsed[lastIdx].translation = trimmedPlain
                }
                continue
            }

            for t in timestamps {
                // Merge identical-timestamp duplicate lines as translation (NetEase/QQ bilingual style)
                if let existingIdx = parsed.lastIndex(where: { abs($0.time - t) < 0.05 }) {
                    if parsed[existingIdx].text != trimmedPlain && (parsed[existingIdx].translation ?? "").isEmpty {
                        parsed[existingIdx].translation = trimmedPlain
                        continue
                    }
                }
                let adjustedWords = words.map { w in
                    LyricWord(text: w.text, start: w.start, end: w.end)
                }
                parsed.append(LyricLine(time: t, text: trimmedPlain, translation: nil, words: adjustedWords))
            }
        }

        parsed.sort { $0.time < $1.time }
        return fixWordTimings(parsed)
    }

    private static func extractWords(content: String, lineStart: TimeInterval) -> (String, [LyricWord]) {
        let ns = content as NSString
        let matches = wordTagRegex.matches(in: content, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else {
            return (content, [])
        }

        var plain = ""
        var words: [LyricWord] = []

        for i in 0..<matches.count {
            let m = matches[i]
            let startMs = TimeInterval(ns.substring(with: m.range(at: 1))) ?? 0
            let durMs = TimeInterval(ns.substring(with: m.range(at: 2))) ?? 0
            let textStart = m.range.location + m.range.length
            let textEnd = (i + 1 < matches.count) ? matches[i + 1].range.location : ns.length
            if textEnd <= textStart { continue }
            let token = ns.substring(with: NSRange(location: textStart, length: textEnd - textStart))
            plain += token

            let startSec = startMs / 1000.0
            let endSec = (durMs > 0) ? (startMs + durMs) / 1000.0 : startSec
            words.append(LyricWord(text: token, start: startSec, end: endSec))
        }

        if plain.isEmpty {
            plain = wordTagRegex.stringByReplacingMatches(
                in: content,
                range: NSRange(location: 0, length: ns.length),
                withTemplate: ""
            )
        }
        return (plain, words)
    }

    /// Normalizes relative vs absolute word timestamps (mirrors LenoMusic `lrc_fix_words`).
    private static func fixWordTimings(_ lines: [LyricLine]) -> [LyricLine] {
        var result = lines
        for i in result.indices {
            guard !result[i].words.isEmpty else { continue }
            let lineStart = result[i].time
            let nextStart = (i + 1 < result.count) ? result[i + 1].time : (lineStart + 8.0)
            let lineDur = max(0.5, nextStart - lineStart)

            // Detect whether word timestamps are relative to line start
            let firstStart = result[i].words.first!.start
            let isRelative = firstStart + 0.35 < lineStart && result[i].words.last!.start <= lineDur * 1.35 + 1.0

            var fixed: [LyricWord] = []
            var prevEnd = lineStart
            for j in result[i].words.indices {
                let w = result[i].words[j]
                let rawStart = isRelative ? (lineStart + w.start) : w.start
                let start = max(prevEnd, rawStart)
                let rawEnd = isRelative ? (lineStart + w.end) : w.end
                let fallbackEnd: TimeInterval
                if j + 1 < result[i].words.count {
                    let nextRaw = isRelative ? (lineStart + result[i].words[j + 1].start) : result[i].words[j + 1].start
                    fallbackEnd = max(start + 0.06, nextRaw)
                } else {
                    fallbackEnd = max(start + 0.12, min(nextStart, lineStart + lineDur))
                }
                let end = (rawEnd > start + 0.01) ? rawEnd : fallbackEnd
                fixed.append(LyricWord(text: w.text, start: start, end: max(start + 0.04, end)))
                prevEnd = start
            }
            result[i].words = fixed
        }
        return result
    }
}
