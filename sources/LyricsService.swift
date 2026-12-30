import Combine
import Foundation

struct LyricLine: Equatable {
    let time: TimeInterval
    let text: String
}

enum LyricsStatus: String, Equatable {
    case idle
    case loading
    case loaded
    case unavailable
}

/// 根据系统正在播放的歌曲信息获取歌词，并按播放进度同步。
/// 优先使用网易云音乐公开搜索/歌词接口；查不到时静默回退为“暂无歌词”。
final class LyricsService {
    private struct TrackIdentity: Equatable {
        let key: String
        let searchTitle: String
        let artist: String
        let duration: Double
    }

    private struct LyricsInput: Equatable {
        let track: TrackIdentity?
        let isDemo: Bool
    }

    private struct Candidate {
        let id: Int
        let name: String
        let artist: String
        let duration: Double
        let score: Int
    }

    private weak var model: IslandModel?
    private var cancellable: AnyCancellable?
    private let queue = DispatchQueue(label: "local.dynamic-island.lyrics", qos: .utility)
    private let session: URLSession
    private var currentKey = ""
    private var pendingWork: DispatchWorkItem?
    private var cache: [String: [LyricLine]] = [:]
    private var failedKeys = Set<String>()

    init(model: IslandModel) {
        self.model = model
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 8
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)
    }

    func start() {
        guard let model else { return }
        cancellable = model.$media
            .map { media -> LyricsInput in
                guard media.hasInfo, !media.isDemo, media.duration > 0 else {
                    return LyricsInput(track: nil, isDemo: media.hasInfo && media.isDemo)
                }
                let cleaned = LyricsService.cleanTitle(media.title)
                var searchTitle = cleaned
                var artist = media.artist.trimmingCharacters(in: .whitespacesAndNewlines)
                if artist.isEmpty, let range = cleaned.range(of: " - ") {
                    let first = String(cleaned[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let second = String(cleaned[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !first.isEmpty && !second.isEmpty {
                        searchTitle = first
                        artist = second
                    }
                }
                guard !searchTitle.isEmpty else {
                    return LyricsInput(track: nil, isDemo: false)
                }
                let key = "\(searchTitle.lowercased())|\(artist.lowercased())|\(Int(media.duration.rounded()))"
                return LyricsInput(track: TrackIdentity(key: key,
                                                        searchTitle: searchTitle,
                                                        artist: artist,
                                                        duration: media.duration),
                                   isDemo: false)
            }
            .removeDuplicates()
            .sink { [weak self] input in
                self?.handle(input)
            }
    }

    func stop() {
        pendingWork?.cancel()
        pendingWork = nil
        cancellable?.cancel()
        cancellable = nil
    }

    private func handle(_ input: LyricsInput) {
        pendingWork?.cancel()
        pendingWork = nil
        guard let track = input.track else {
            currentKey = ""
            if input.isDemo { return }
            failedKeys.removeAll()
            model?.clearLyrics()
            return
        }
        currentKey = track.key
        if let cached = cache[track.key] {
            model?.applyLyrics(key: track.key, lines: cached)
            return
        }
        if failedKeys.contains(track.key) {
            model?.applyLyrics(key: track.key, lines: [])
            return
        }
        model?.beginLyricsLoading(key: track.key)
        let work = DispatchWorkItem { [weak self] in
            self?.fetchLyrics(for: track)
        }
        pendingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    private func fetchLyrics(for track: TrackIdentity) {
        queue.async { [weak self] in
            guard let self else { return }
            let lines = self.requestLyrics(for: track)
            DispatchQueue.main.async {
                if self.currentKey != track.key { return }
                if lines.isEmpty {
                    self.failedKeys.insert(track.key)
                } else {
                    self.cache[track.key] = lines
                }
                self.model?.applyLyrics(key: track.key, lines: lines)
            }
        }
    }

    // MARK: - 网络请求

    private func requestLyrics(for track: TrackIdentity) -> [LyricLine] {
        let query = [track.searchTitle, track.artist]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard var components = URLComponents(string: "https://music.163.com/api/search/get") else { return [] }
        components.queryItems = [
            URLQueryItem(name: "s", value: query),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "limit", value: "10"),
            URLQueryItem(name: "offset", value: "0")
        ]
        guard let searchURL = components.url,
              let searchJSON = requestJSON(searchURL),
              let result = searchJSON["result"] as? [String: Any],
              let songs = result["songs"] as? [[String: Any]] else {
            return []
        }
        var candidates: [Candidate] = []
        for song in songs {
            let id = (song["id"] as? NSNumber)?.intValue ?? (song["id"] as? Int) ?? 0
            let name = song["name"] as? String ?? ""
            let artists = (song["artists"] as? [[String: Any]] ?? [])
                .compactMap { $0["name"] as? String }
                .joined(separator: "/")
            let duration = ((song["duration"] as? NSNumber)?.doubleValue ?? 0) / 1000.0
            guard id > 0, !name.isEmpty else { continue }
            let score = LyricsService.scoreCandidate(name: name,
                                       artist: artists,
                                       duration: duration,
                                       queryTitle: track.searchTitle,
                                       queryArtist: track.artist,
                                       queryDuration: track.duration)
            candidates.append(Candidate(id: id, name: name, artist: artists, duration: duration, score: score))
        }
        candidates.sort { $0.score > $1.score }
        for candidate in candidates.prefix(3) where candidate.score >= 20 {
            let lyricURLString = "https://music.163.com/api/song/lyric?id=\(candidate.id)&lv=1&kv=1&tv=-1"
            guard let lyricURL = URL(string: lyricURLString),
                  let lyricJSON = requestJSON(lyricURL),
                  let lrc = lyricJSON["lrc"] as? [String: Any],
                  let raw = lrc["lyric"] as? String,
                  !raw.isEmpty else { continue }
            let parsed = LyricsService.parseLRC(raw)
            if !parsed.isEmpty { return parsed }
        }
        return []
    }

    private func requestJSON(_ url: URL) -> [String: Any]? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36",
                         forHTTPHeaderField: "User-Agent")
        let semaphore = DispatchSemaphore(value: 0)
        var result: [String: Any]?
        let task = session.dataTask(with: request) { data, _, _ in
            defer { semaphore.signal() }
            if let data,
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                result = object
            }
        }
        task.resume()
        if semaphore.wait(timeout: .now() + 7) == .timedOut {
            task.cancel()
            return nil
        }
        return result
    }

    // MARK: - 匹配与解析

    private static func scoreCandidate(name: String,
                                       artist: String,
                                       duration: Double,
                                       queryTitle: String,
                                       queryArtist: String,
                                       queryDuration: Double) -> Int {
        var score = 0
        let qTitle = normalize(queryTitle)
        let cTitle = normalize(name)
        if !qTitle.isEmpty {
            if cTitle == qTitle {
                score += 50
            } else if cTitle.contains(qTitle) || qTitle.contains(cTitle) {
                score += 25
            }
        }
        let qArtist = normalize(queryArtist)
        let cArtist = normalize(artist)
        if !qArtist.isEmpty && !cArtist.isEmpty {
            if cArtist == qArtist {
                score += 35
            } else if cArtist.contains(qArtist) || qArtist.contains(cArtist) {
                score += 25
            }
        }
        if duration > 0 && queryDuration > 0 {
            let diff = abs(duration - queryDuration)
            if diff <= 2 {
                score += 40
            } else if diff <= 5 {
                score += 28
            } else if diff <= 10 {
                score += 12
            } else if diff > 20 {
                score -= 30
            }
        }
        let rawLower = name.lowercased()
        let queryLower = (queryTitle + " " + queryArtist).lowercased()
        for keyword in ["伴奏", "纯音乐", "钢琴", "吉他", "remix", "dj", "女声", "男声", "翻唱", "cover", "原唱", "卡林巴"] {
            if rawLower.contains(keyword) && !queryLower.contains(keyword) {
                score -= 30
            }
        }
        return score
    }

    private static func normalize(_ input: String) -> String {
        var text = input.lowercased()
        let patterns = ["（[^）]*）", "\\([^)]*\\)", "\\[[^\\]]*\\]", "【[^】]*】"]
        for pattern in patterns {
            text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        text = text.replacingOccurrences(of: "[\\s\\-_·•.,，。!！?？:：'\"~/\\\\]",
                                         with: "",
                                         options: .regularExpression)
        return text
    }

    private static func cleanTitle(_ title: String) -> String {
        var text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let extensions = [".mp3", ".wav", ".flac", ".m4a", ".aac", ".ogg", ".aiff", ".aif", ".mp4", ".mov", ".mkv"]
        let lower = text.lowercased()
        for ext in extensions where lower.hasSuffix(ext) && text.count > ext.count {
            text = String(text.dropLast(ext.count))
            break
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parseLRC(_ raw: String) -> [LyricLine] {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rows = normalized.components(separatedBy: "\n")
        var offset: TimeInterval = 0
        if let offsetRegex = try? NSRegularExpression(pattern: "\\[offset:([+-]?\\d+)\\]", options: .caseInsensitive) {
            let joined = rows.joined(separator: "\n") as NSString
            if let match = offsetRegex.firstMatch(in: joined as String, range: NSRange(location: 0, length: joined.length)) {
                let value = joined.substring(with: match.range(at: 1))
                if let ms = Double(value) { offset = ms / 1000.0 }
            }
        }
        guard let tagRegex = try? NSRegularExpression(pattern: "\\[(\\d{1,3}):(\\d{1,2})(?:[.:](\\d{1,3}))?\\]") else {
            return []
        }
        var parsed: [LyricLine] = []
        var seen = Set<String>()
        for row in rows {
            let ns = row as NSString
            let matches = tagRegex.matches(in: row, range: NSRange(location: 0, length: ns.length))
            guard let last = matches.last else { continue }
            let textStart = last.range.location + last.range.length
            let rawText = ns.substring(from: textStart).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawText.isEmpty else { continue }
            let text = decodeEntities(rawText)
            if isCreditLine(text) { continue }
            for match in matches {
                let minutes = Double(ns.substring(with: match.range(at: 1))) ?? 0
                let seconds = Double(ns.substring(with: match.range(at: 2))) ?? 0
                var fraction = 0.0
                if match.range(at: 3).location != NSNotFound {
                    let value = Double(ns.substring(with: match.range(at: 3))) ?? 0
                    let digits = match.range(at: 3).length
                    fraction = digits == 3 ? value / 1000.0 : (digits == 2 ? value / 100.0 : value / 10.0)
                }
                let time = max(0, minutes * 60 + seconds + fraction - offset)
                let key = "\(Int((time * 1000).rounded()))|\(text)"
                if seen.insert(key).inserted {
                    parsed.append(LyricLine(time: time, text: text))
                }
            }
        }
        parsed.sort { lhs, rhs in
            if lhs.time == rhs.time { return lhs.text < rhs.text }
            return lhs.time < rhs.time
        }
        return parsed
    }

    private static func isCreditLine(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let prefixes = ["作词", "作曲", "编曲", "制作人", "混音", "母带", "录音", "监制", "出品", "发行",
                        "企划", "统筹", "宣传", "吉他", "贝斯", "鼓", "和声", "合声", "弦乐", "钢琴",
                        "配唱", "人声编辑", "音乐总监", "词：", "词:", "曲：", "曲:", "op:", "sp:",
                        "op：", "sp：", "produced by", "written by", "composed by", "arranged by",
                        "lyrics by", "music by", "mixed by", "mastered by"]
        for prefix in prefixes where lower.hasPrefix(prefix) {
            return true
        }
        if lower.contains("纯音乐") { return true }
        if lower.hasPrefix("词 ") || lower.hasPrefix("曲 ") { return true }
        return false
    }

    private static func decodeEntities(_ input: String) -> String {
        var text = input
        let map = [
            "&apos;": "'", "&#39;": "'", "&quot;": "\"", "&amp;": "&",
            "&lt;": "<", "&gt;": ">", "&nbsp;": " "
        ]
        for (key, value) in map {
            text = text.replacingOccurrences(of: key, with: value)
        }
        return text
    }
}
