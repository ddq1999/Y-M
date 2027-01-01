import Foundation

/// Parses standard `.lrc` (NetEase/QQ/Kugou) and Kuwo word-by-word `.lrcx`.
///
/// Key protocol facts verified against real Kuwo `lrcx=1` responses:
/// 1. `[kuwo:NNN]` is an **octal** scale header (e.g. `[kuwo:065]` -> decimal 53 -> a=5, b=3).
/// 2. Word tags `<x,y>` can contain **negative** integers (e.g. `<1140,-1140>`).
///    With `[kuwo:ab]`: `start_ms = |x + y| / (a * 2)`, `dur_ms = |x - y| / (b * 2)`.
/// 3. Kuwo `<0,0>` translation lines sit **immediately after** their original line in file order,
///    even though their `[mm:ss]` stamp equals the *NEXT* original line's timestamp!
///    Therefore `<0,0>` lines attach to the immediately preceding non-`<0,0>` line.
/// 4. Non-`<0,0>` bilingual LRCs (NetEase/QQ/Kugou) pair lines sharing the same timestamp (<= 0.12s).
enum LyricParser {
    private static let lineTimeRegex = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#)
    private static let kuwoScaleRegex = try! NSRegularExpression(pattern: #"\[kuwo:([0-7]+)\]"#)
    private static let offsetRegex = try! NSRegularExpression(pattern: #"\[offset:([+-]?\d+)\]"#)
    private static let wordTagRegex = try! NSRegularExpression(pattern: #"<(-?\d+),(-?\d+)>"#)

    private struct KuwoScale {
        let a: Double
        let b: Double
        let isActive: Bool
    }

    static func parse(_ raw: String) -> [LyricLine] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let scale = detectKuwoScale(in: normalized)
        let lrcOffsetSec = detectOffsetSeconds(in: normalized)
        var lines: [LyricLine] = []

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
                let rawSecs = (TimeInterval(minStr) ?? 0) * 60 + (TimeInterval(secStr) ?? 0) + frac
                let secs = max(0, rawSecs - lrcOffsetSec)
                timestamps.append(secs)
            }

            let contentStart = matches.last!.range.location + matches.last!.range.length
            let content = nsLine.substring(from: contentStart).trimmingCharacters(in: .whitespaces)
            if content.isEmpty { continue }

            let isZeroLead = isZeroLeadLine(content)
            let (plainText, words) = extractWords(content: content, scale: scale, skipWords: isZeroLead)
            let trimmedPlain = plainText.trimmingCharacters(in: .whitespaces)
            guard !trimmedPlain.isEmpty else { continue }

            // Rule 3: Kuwo `<0,0>` translation line attaches to the IMMEDIATELY preceding original line.
            if isZeroLead {
                if let lastIdx = lines.indices.last {
                    if let existing = lines[lastIdx].translation, !existing.isEmpty {
                        if existing != trimmedPlain {
                            lines[lastIdx].translation = existing + " " + trimmedPlain
                        }
                    } else {
                        lines[lastIdx].translation = trimmedPlain
                    }
                }
                continue
            }

            for t in timestamps {
                // Rule 4: Standard bilingual LRC — merge identical-timestamp duplicate lines as translation.
                if !scale.isActive,
                   let existingIdx = lines.lastIndex(where: { abs($0.time - t) <= 0.12 }) {
                    if lines[existingIdx].text != trimmedPlain && (lines[existingIdx].translation ?? "").isEmpty {
                        lines[existingIdx].translation = trimmedPlain
                        continue
                    }
                }
                lines.append(LyricLine(
                    time: t,
                    text: trimmedPlain,
                    translation: nil,
                    words: words
                ))
            }
        }

        lines.sort { $0.time < $1.time }
        return fixWordTimings(lines, kuwoRelative: scale.isActive)
    }

    private static func detectOffsetSeconds(in text: String) -> TimeInterval {
        let ns = text as NSString
        guard let m = offsetRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              let ms = Double(ns.substring(with: m.range(at: 1))) else {
            return 0
        }
        return ms / 1000.0
    }

    /// Detects Kuwo `[kuwo:NNN]` octal scale header.
    /// Matches LenoMusic `parsing.leno` & `test_lrc_parse.leno` (`[kuwo:110]` octal = 72 -> a=7, b=2).
    private static func detectKuwoScale(in text: String) -> KuwoScale {
        let ns = text as NSString
        guard let m = kuwoScaleRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            return KuwoScale(a: 1, b: 1, isActive: false)
        }
        let octStr = ns.substring(with: m.range(at: 1))
        let decVal = Int(octStr, radix: 8) ?? 0
        guard decVal > 0 else {
            return KuwoScale(a: 1, b: 1, isActive: true)
        }
        let a = Double(max(1, decVal / 10))
        let b = Double(max(1, decVal % 10))
        return KuwoScale(a: a, b: b, isActive: true)
    }

    /// Returns true if the line's first tag has start coordinate `0` (Kuwo translation/spacer marker).
    private static func isZeroLeadLine(_ content: String) -> Bool {
        let ns = content as NSString
        guard let first = wordTagRegex.firstMatch(in: content, range: NSRange(location: 0, length: ns.length)),
              first.range.location == 0 else {
            return false
        }
        let x = Int(ns.substring(with: first.range(at: 1))) ?? -1
        return x == 0
    }

    private static func extractWords(content: String, scale: KuwoScale, skipWords: Bool) -> (String, [LyricWord]) {
        let ns = content as NSString
        let matches = wordTagRegex.matches(in: content, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else {
            return (content, [])
        }

        var plain = ""
        var words: [LyricWord] = []

        for i in 0..<matches.count {
            let m = matches[i]
            let x = Double(ns.substring(with: m.range(at: 1))) ?? 0
            let y = Double(ns.substring(with: m.range(at: 2))) ?? 0
            let textStart = m.range.location + m.range.length
            let textEnd = (i + 1 < matches.count) ? matches[i + 1].range.location : ns.length
            if textEnd <= textStart { continue }
            let token = ns.substring(with: NSRange(location: textStart, length: textEnd - textStart))
            plain += token

            if !skipWords {
                let startMs: Double
                let durMs: Double
                if scale.isActive {
                    startMs = abs(x + y) / (scale.a * 2.0)
                    durMs = abs(x - y) / (scale.b * 2.0)
                } else {
                    startMs = max(0, x)
                    durMs = max(0, y)
                }
                let startSec = startMs / 1000.0
                let endSec = durMs > 0 ? (startMs + durMs) / 1000.0 : startSec
                words.append(LyricWord(text: token, start: startSec, end: endSec))
            }
        }

        // Strip any malformed leftover tags if plain stayed empty
        if plain.isEmpty {
            plain = wordTagRegex.stringByReplacingMatches(
                in: content,
                range: NSRange(location: 0, length: ns.length),
                withTemplate: ""
            )
        }
        return (plain, words)
    }

    /// Normalizes relative vs absolute word timestamps and clamps monotonicity.
    private static func fixWordTimings(_ lines: [LyricLine], kuwoRelative: Bool) -> [LyricLine] {
        var result = lines
        for i in result.indices {
            guard !result[i].words.isEmpty else { continue }
            let lineStart = result[i].time
            let nextStart = (i + 1 < result.count) ? result[i + 1].time : (lineStart + 8.0)
            let lineDur = max(0.5, nextStart - lineStart)

            let firstStart = result[i].words.first!.start
            let isRelative = kuwoRelative || (firstStart + 0.35 < lineStart && result[i].words.last!.start <= lineDur * 1.45 + 1.5)

            var fixed: [LyricWord] = []
            var prevStart = lineStart
            for j in result[i].words.indices {
                let w = result[i].words[j]
                let rawStart = isRelative ? (lineStart + w.start) : w.start
                let start = max(prevStart, rawStart)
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
                prevStart = start
            }
            result[i].words = fixed
        }
        return result
    }
}
