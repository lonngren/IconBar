import Foundation

// MARK: - 歌词数据

struct LyricLine: Identifiable, Equatable {
    let id: Int
    let time: TimeInterval
    let text: String
    var translation: String?
}

struct SongLyrics: Equatable {
    var lines: [LyricLine]
    var source: String
    var isSynced: Bool { !lines.isEmpty && lines.contains(where: { $0.time > 0 }) }

    func lineIndex(at position: TimeInterval) -> Int? {
        guard !lines.isEmpty else { return nil }
        if position < lines[0].time { return 0 }
        var result = 0
        for (index, line) in lines.enumerated() {
            if line.time <= position {
                result = index
            } else {
                break
            }
        }
        return result
    }
}

enum LyricsService {
    static func search(for track: MusicTrackInfo, completion: @escaping (SongLyrics?) -> Void) {
        let group = DispatchGroup()
        var netease: SongLyrics?
        var lrclib: SongLyrics?

        group.enter()
        searchNetEase(track) { result in
            netease = result
            group.leave()
        }
        group.enter()
        searchLRCLib(track) { result in
            lrclib = result
            group.leave()
        }

        group.notify(queue: .main) {
            completion(pickBetter(netease, lrclib, for: track))
        }
    }

    private static func pickBetter(_ a: SongLyrics?, _ b: SongLyrics?, for track: MusicTrackInfo) -> SongLyrics? {
        switch (a, b) {
        case let (x?, y?):
            if x.isSynced != y.isSynced { return x.isSynced ? x : y }
            // 中文歌更常在网易云命中
            let chinese = containsCJK(track.title) || containsCJK(track.artist)
            if chinese { return x.source == "网易云音乐" ? x : y }
            return y.source == "LRCLIB" ? y : x
        case let (x?, nil): return x
        case let (nil, y?): return y
        default: return nil
        }
    }

    private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
        }
    }

    // MARK: 网易云

    private static func searchNetEase(_ track: MusicTrackInfo, completion: @escaping (SongLyrics?) -> Void) {
        let keyword = [track.title, track.artist].filter { !$0.isEmpty }.joined(separator: " ")
        guard var components = URLComponents(string: "https://music.163.com/api/search/get") else {
            completion(nil)
            return
        }
        components.queryItems = [
            URLQueryItem(name: "s", value: keyword),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "offset", value: "0"),
            URLQueryItem(name: "limit", value: "8")
        ]
        guard let url = components.url else {
            completion(nil)
            return
        }
        dataTask(url) { data in
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let result = json["result"] as? [String: Any],
                  let songs = result["songs"] as? [[String: Any]] else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            guard let best = bestNetEaseSong(songs, track: track), let songId = best["id"] else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            fetchNetEaseLyric(id: songId, completion: completion)
        }
    }

    private static func bestNetEaseSong(_ songs: [[String: Any]], track: MusicTrackInfo) -> [String: Any]? {
        func norm(_ text: String) -> String {
            text.lowercased()
                .replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "　", with: "")
        }
        let title = norm(track.title)
        let artist = norm(track.artist)
        var best: ([String: Any], Int)?
        for song in songs {
            guard let name = song["name"] as? String else { continue }
            var score = 0
            let songTitle = norm(name)
            if songTitle == title { score += 80 }
            else if songTitle.contains(title) || title.contains(songTitle) { score += 40 }
            let artists = (song["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            let joined = norm(artists.joined())
            if !artist.isEmpty, joined.contains(artist) || artist.contains(joined) { score += 40 }
            if let durationMs = song["duration"] as? Double, track.duration > 0 {
                let delta = abs(durationMs / 1000.0 - track.duration)
                if delta <= 2 { score += 30 }
                else if delta <= 6 { score += 12 }
            }
            if score > (best?.1 ?? 15) {
                best = (song, score)
            }
        }
        return best?.0
    }

    private static func fetchNetEaseLyric(id: Any, completion: @escaping (SongLyrics?) -> Void) {
        guard var components = URLComponents(string: "https://music.163.com/api/song/lyric") else {
            completion(nil)
            return
        }
        components.queryItems = [
            URLQueryItem(name: "id", value: "\(id)"),
            URLQueryItem(name: "lv", value: "-1"),
            URLQueryItem(name: "kv", value: "-1"),
            URLQueryItem(name: "tv", value: "-1")
        ]
        guard let url = components.url else {
            completion(nil)
            return
        }
        dataTask(url) { data in
            defer { }
            var lyrics: SongLyrics?
            if let data,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let lrc = (json["lrc"] as? [String: Any])?["lyric"] as? String
                let tlyric = (json["tlyric"] as? [String: Any])?["lyric"] as? String
                if let lrc, let parsed = parseLRC(lrc, translation: tlyric, source: "网易云音乐"), !parsed.lines.isEmpty {
                    lyrics = parsed
                }
            }
            DispatchQueue.main.async { completion(lyrics) }
        }
    }

    // MARK: LRCLIB

    private static func searchLRCLib(_ track: MusicTrackInfo, completion: @escaping (SongLyrics?) -> Void) {
        guard var components = URLComponents(string: "https://lrclib.net/api/search") else {
            completion(nil)
            return
        }
        components.queryItems = [
            URLQueryItem(name: "track_name", value: track.title),
            URLQueryItem(name: "artist_name", value: track.artist)
        ]
        guard let url = components.url else {
            completion(nil)
            return
        }
        dataTask(url, userAgent: "IconBar (https://github.com/lonngren/IconBar)") { data in
            var lyrics: SongLyrics?
            if let data,
               let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                let picked = items.first { ($0["syncedLyrics"] as? String)?.isEmpty == false } ?? items.first
                if let synced = picked?["syncedLyrics"] as? String, !synced.isEmpty,
                   let parsed = parseLRC(synced, translation: nil, source: "LRCLIB") {
                    lyrics = parsed
                }
            }
            DispatchQueue.main.async { completion(lyrics) }
        }
    }

    // MARK: LRC 解析

    static func parseLRC(_ raw: String, translation: String?, source: String) -> SongLyrics? {
        let main = parseLines(raw)
        guard !main.isEmpty else { return nil }
        var transMap: [String: String] = [:]
        if let translation {
            for line in parseLines(translation) {
                transMap[timeKey(line.time)] = line.text
            }
        }
        var merged: [LyricLine] = []
        for (index, line) in main.enumerated() {
            guard let text = LyricCreditFilter.cleanedLine(line.text) else { continue }
            var translation = transMap[timeKey(line.time)]
            if let raw = translation {
                translation = LyricCreditFilter.cleanedLine(raw)
            }
            merged.append(LyricLine(
                id: index,
                time: line.time,
                text: text,
                translation: translation
            ))
        }
        guard !merged.isEmpty else { return nil }
        return SongLyrics(lines: merged, source: source)
    }

    private static func timeKey(_ time: TimeInterval) -> String {
        String(format: "%.2f", time)
    }

    private static func parseLines(_ raw: String) -> [(time: TimeInterval, text: String)] {
        let pattern = try? NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2}(?:\.\d{1,3})?)\]"#, options: [])
        var result: [(TimeInterval, String)] = []
        var fileOffset: TimeInterval = 0
        for rawLine in raw.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if let offset = parseFileOffset(line) {
                fileOffset = offset / 1000.0
                continue
            }
            guard let pattern else { continue }
            let ns = line as NSString
            let matches = pattern.matches(in: line, options: [], range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            let last = matches.last!
            let textStart = last.range.location + last.range.length
            let text = ns.substring(from: textStart).trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("[") && (text.hasPrefix("[ti:") || text.hasPrefix("[ar:") || text.hasPrefix("[al:") || text.hasPrefix("[by:")) {
                continue
            }
            for match in matches {
                let min = Double(ns.substring(with: match.range(at: 1))) ?? 0
                let sec = Double(ns.substring(with: match.range(at: 2)).replacingOccurrences(of: ",", with: ".")) ?? 0
                let time = min * 60 + sec + fileOffset
                result.append((time, text))
            }
        }
        result.sort { $0.0 < $1.0 }
        return result
    }

    private static func parseFileOffset(_ line: String) -> TimeInterval? {
        // [offset:500] 毫秒，正值表示歌词提前
        guard let regex = try? NSRegularExpression(pattern: #"\[offset:(-?\d+)\]"#, options: .caseInsensitive) else {
            return nil
        }
        let ns = line as NSString
        guard let match = regex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        return Double(ns.substring(with: match.range(at: 1)))
    }

    private static func dataTask(_ url: URL, userAgent: String? = nil, completion: @escaping (Data?) -> Void) {
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue(userAgent ?? "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        if url.host?.contains("163.com") == true {
            request.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        }
        URLSession.shared.dataTask(with: request) { data, response, _ in
            let ok = (response as? HTTPURLResponse).map { (200...299).contains($0.statusCode) } ?? false
            completion(ok ? data : nil)
        }.resume()
    }
}


// MARK: - 过滤作词 / 作曲 / 制作人等署名行

enum LyricCreditFilter {
    /// 返回可供演唱显示的文本；整行都是署名信息时返回 nil。
    static func cleanedLine(_ text: String) -> String? {
        let trimmed = unwrapBrackets(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if isBareRoleHeading(trimmed) { return nil }

        var rest = trimmed
        var consumedAny = false
        while let leftover = consumeLeadingClause(rest) {
            consumedAny = true
            rest = leftover.trimmingCharacters(in: .whitespacesAndNewlines)
            rest = trimLeadingClauseSeparators(rest)
            if rest.isEmpty { return nil }
        }
        if consumedAny {
            return looksLikeLyricRemainder(rest) ? rest : nil
        }
        return trimmed
    }

    private static let longRolePattern = #"(?:制作人|製作人|出品人|作词人|作詞人|作曲人|编曲人|編曲人|混音师|混音師|录音师|錄音師|和声编写|和聲編寫|和声|和聲|作词|作詞|作曲|编曲|編曲|监制|監製|混音|录音|錄音|出品|制作|製作|词曲|詞曲|(?:Lyrics|Music|Composed|Written|Produced|Arranged|Mixed|Recorded)\s+by|Lyricist|Composer|Arranger|Producer)"#

    private static let shortRolePattern = #"(?:词|詞|曲)"#

    private static let longClauseRegex: NSRegularExpression = {
        let pattern = "^(?:" + longRolePattern + ")(?:\\s*[:：=\\-—–/／]\\s*|\\s+)"
        return try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }()

    private static let shortClauseRegex: NSRegularExpression = {
        let pattern = "^(?:" + shortRolePattern + ")\\s*[:：=]\\s*"
        return try! NSRegularExpression(pattern: pattern, options: [])
    }()

    /// 整行只是「作词」「作曲」这类标题，没有名字也可以去掉。单字「词」「曲」不在此列，以免误伤。
    private static func isBareRoleHeading(_ text: String) -> Bool {
        let pattern = "^(?:" + longRolePattern + ")\\s*[:：=\\-—–]?\\s*$"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return false }
        let ns = text as NSString
        return regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)) != nil
    }

    /// 若开头是一条署名条款，返回去掉该条款（含名字）后的剩余文本。
    private static func consumeLeadingClause(_ text: String) -> String? {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        let match = longClauseRegex.firstMatch(in: text, options: [], range: full)
            ?? shortClauseRegex.firstMatch(in: text, options: [], range: full)
        guard let match, match.range.location == 0 else { return nil }
        var rest = ns.substring(from: match.range.length)
        rest = trimNameThenStop(atNextRole: rest)
        return rest
    }

    /// 吃掉署名后的人名，直到下一条署名角色或行尾。
    private static func trimNameThenStop(atNextRole rest: String) -> String {
        let ns = rest as NSString
        let full = NSRange(location: 0, length: ns.length)
        let nextRole = "^(?:" + longRolePattern + "|" + shortRolePattern + "\\s*[:：=])"
        if let regex = try? NSRegularExpression(pattern: nextRole, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: rest, options: [], range: full),
           match.range.location >= 0 {
            let name = ns.substring(to: match.range.location)
            if looksLikeLyricRemainder(name.trimmingCharacters(in: .whitespacesAndNewlines)) {
                return rest
            }
            return ns.substring(from: match.range.location)
        }
        if looksLikeLyricRemainder(rest) {
            return rest
        }
        return ""
    }

    private static func trimLeadingClauseSeparators(_ text: String) -> String {
        var value = text
        while let first = value.first, "、，,；;／/|&+".contains(first) || first.isWhitespace {
            value.removeFirst()
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func looksLikeLyricRemainder(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.unicodeScalars.contains(where: { "。！？…?!".unicodeScalars.contains($0) }) {
            return true
        }
        let cjk = trimmed.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) }.count
        if cjk >= 12 { return true }
        let words = trimmed.split { $0.isWhitespace || "·•/／、,".contains($0) }
        if words.count >= 7 { return true }
        return false
    }

    private static func unwrapBrackets(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let pairs: [(Character, Character)] = [("【", "】"), ("[", "]"), ("（", "）"), ("(", ")")]
        for (left, right) in pairs {
            if trimmed.hasPrefix(String(left)), trimmed.hasSuffix(String(right)), trimmed.count >= 2 {
                return String(trimmed.dropFirst().dropLast())
            }
        }
        return trimmed
    }
}
