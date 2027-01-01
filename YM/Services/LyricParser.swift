import Foundation

/// Parses standard `.lrc` and LenoMusic word-by-word `.lrcx` lyrics.
/// Timestamp-first pairing prevents bilingual translation lines from shifting by ±1 row.
enum LyricParser {
    private static let lineTimeRegex = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#)
    private static let wordTagRegex = try! NSRegularExpression(pattern: #"<(\d+),(\d+)>"#)

    private struct RawEntry {
        let time: TimeInterval
        let text: String
        let words: [LyricWord]
        let isZeroLead: Bool
        let order: Int
    }

    static func parse(_ raw: String) -> [LyricLine] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var entries: [RawEntry] = []
        var orderCounter = 0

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

            let isZeroLead = content.hasPrefix("<0,0>")
            let (plainText, words) = extractWords(content: content)
            let trimmedPlain = plainText.trimmingCharacters(in: .whitespaces)
            guard !trimmedPlain.isEmpty else { continue }

            for t in timestamps {
                entries.append(RawEntry(
                    time: t,
                    text: trimmedPlain,
                    words: isZeroLead ? [] : words,
                    isZeroLead: isZeroLead,
                    order: orderCounter
                ))
                orderCounter += 1
            }
        }

        // Stable sort by timestamp, preserving original line order for identical timestamps.
        entries.sort {
            if abs($0.time - $1.time) > 0.001 { return $0.time < $1.time }
            return $0.order < $1.order
        }

        // Group entries sharing the same timestamp (tolerance 0.12s) so bilingual
        // original & translation ALWAYS pair with their own timestamp instead of shifting.
        var parsed: [LyricLine] = []
        var used = [Bool](repeating: false, count: entries.count)

        for i in entries.indices where !used[i] {
            var group: [RawEntry] = [entries[i]]
            used[i] = true

            var j = i + 1
            while j < entries.count && entries[j].time - entries[i].time <= 0.12 {
                if !used[j] {
                    group.append(entries[j])
                    used[j] = true
                }
                j += 1
            }

            if group.count == 1 {
                let e = group[0]
                parsed.append(LyricLine(time: e.time, text: e.text, translation: nil, words: e.words))
            } else {
                // Prefer the non-zero-lead entry with word timings as primary line;
                // attach distinct secondary line(s) as translation.
                let primaryIdx = group.firstIndex(where: { !$0.isZeroLead && !$0.words.isEmpty })
                    ?? group.firstIndex(where: { !$0.isZeroLead })
                    ?? 0
                let primary = group[primaryIdx]
                var transParts: [String] = []
                for (idx, item) in group.enumerated() where idx != primaryIdx {
                    if item.text != primary.text && !transParts.contains(item.text) {
                        transParts.append(item.text)
                    }
                }
                parsed.append(LyricLine(
                    time: primary.time,
                    text: primary.text,
                    translation: transParts.isEmpty ? nil : transParts.joined(separator: " "),
                    words: primary.words
                ))
            }
        }

        return fixWordTimings(parsed)
    }

    private static func extractWords(content: String) -> (String, [LyricWord]) {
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
