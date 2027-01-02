import Foundation
import CoreFoundation

/// LRC 文件中的时间以秒表示，正 offset 使歌词提前出现。
struct TimedLyrics: Codable {
    enum Source: String, Codable {
        case local = "本地 LRC"
        case lrclib = "LRCLIB"
        case netease = "网易云音乐"
    }
    var source: Source?
    struct Line: Codable {
        var start: TimeInterval
        var text: String
    }

    let lines: [Line]

    init(_ source: String) {
        var shift = 0.0
        var result: [Line] = []
        for row in source.split(whereSeparator: \.isNewline) {
            var rest = row.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\u{feff}")))[...]
            var times: [Double] = []
            while rest.first == "[", let end = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<end]
                if tag.lowercased().hasPrefix("offset:") {
                    if let offset = Double(tag.dropFirst(7)), offset.isFinite { shift = offset / 1000 }
                } else if let time = Self.parseTime(tag) {
                    times.append(time)
                } else { break }
                rest = rest[rest.index(after: end)...]
            }
            let text = rest.trimmingCharacters(in: .whitespaces)
            for time in times { result.append(Line(start: time, text: text)) }
        }
        var sorted: [Line] = []
        for var line in result.sorted(by: { $0.start < $1.start }) {
            line.start -= shift
            if let last = sorted.last, last.start == line.start {
                if !line.text.isEmpty, last.text != line.text {
                    sorted[sorted.count - 1].text = last.text.isEmpty ? line.text : "\(last.text) / \(line.text)"
                }
            } else {
                sorted.append(line)
            }
        }
        lines = sorted
    }

    private static func parseTime(_ tag: Substring) -> Double? {
        let parts = tag.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3, let minutes = Int(parts[parts.count - 2]),
              minutes >= 0, let seconds = Double(parts.last!), (0..<60).contains(seconds),
              let hours = parts.count == 3 ? Int(parts[0]) : 0, hours >= 0 else { return nil }
        return Double(hours) * 3600 + Double(minutes) * 60 + seconds
    }

    /// 二分定位支持向前、向后拖动进度，以及播放中途载入歌词。
    func position(at elapsed: TimeInterval) -> (text: String?, start: TimeInterval?, next: TimeInterval?) {
        var low = 0
        var high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].start <= elapsed { low = mid + 1 } else { high = mid }
        }
        let text = low > 0 ? lines[low - 1].text : ""
        return (text.isEmpty ? nil : text, low > 0 ? lines[low - 1].start : nil,
                low < lines.count ? lines[low].start : nil)
    }
}

struct LyricsSource: Codable, Equatable {
    let url: URL
    let boundSong: String?

    private static let key = "localLyricsSource"
    static var selected: Self? {
        get {
            guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
            return try? JSONDecoder().decode(Self.self, from: data)
        }
        set {
            let data = newValue.flatMap { try? JSONEncoder().encode($0) }
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    struct Song: Hashable {
        let title: String
        let artist: String
        let seconds: Int
        let splitTitle: Bool

        init(title: String, artist: String, duration: Double = 0, kugou: Bool = false) {
            var name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            var singer = artist.trimmingCharacters(in: .whitespacesAndNewlines)
            seconds = duration.isFinite && (0...86400).contains(duration) ? Int(duration.rounded()) : 0
            if kugou {
                name = Self.stripPlayerLabels(name)
                if ["酷狗音乐", "酷狗概念版"].contains(singer) { singer = "" }
            }
            // 部分播放器把两个字段拼在 title 中。保留英文标题内的普通连字符。
            var parts = name.replacingOccurrences(of: " – ", with: " - ")
                .replacingOccurrences(of: " — ", with: " - ").components(separatedBy: " - ")
            if kugou, parts.count == 1, !name.contains("://"), !name.hasPrefix("/"),
               !singer.isEmpty || name.range(of: #"\p{Han}"#, options: .regularExpression) != nil {
                parts = name.components(separatedBy: CharacterSet(charactersIn: "-－—–｜|"))
            }
            parts = parts.map { $0.trimmingCharacters(in: .whitespaces) }
            var ambiguous = false
            if parts.count == 2, !parts.contains("") {
                if (!singer.isEmpty && Self.normalize(singer) == Self.normalize(parts[1]))
                    || (singer.isEmpty && parts[0].hasPrefix("《") && parts[0].hasSuffix("》")) {
                    name = parts[0]
                    singer = parts[1]
                } else if singer.isEmpty || Self.normalize(singer) == Self.normalize(parts[0]) {
                    ambiguous = singer.isEmpty && !parts[1].hasPrefix("《")
                    name = parts[1]
                    singer = parts[0]
                }
            }
            if kugou, name.hasPrefix("《"), name.hasSuffix("》"), name.count > 2 {
                name = String(name.dropFirst().dropLast())
            }
            self.title = name
            self.artist = singer
            splitTitle = ambiguous
        }

        // 仅清理播放器标签，保留 Live、翻唱、伴奏等区分版本的词。
        private static func stripPlayerLabels(_ name: String) -> String {
            name.replacingOccurrences(of: #"\s*[-—–｜|]\s*酷狗(音乐|概念版)$"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"(?i)\s*[\[【（(]\s*(SQ|HQ|Hi-?Res|无损|高清|超高品质|酷狗音乐|酷狗概念版)\s*[\]】）)]\s*$"#,
                                      with: "", options: .regularExpression)
        }

        var key: String { Self.normalize(artist + " - " + title) }

        func converted(to transform: String) -> Self {
            func convert(_ text: String) -> String {
                text.applyingTransform(StringTransform(transform), reverse: false) ?? text
            }
            return Self(title: convert(title), artist: convert(artist), duration: Double(seconds))
        }

        func match(in files: [URL]) -> URL? {
            let names = (artist.isEmpty ? [title] : ["\(artist) - \(title)", "\(title) - \(artist)", title])
                .map(Self.normalize)
            let candidates = files.filter { $0.pathExtension.lowercased() == "lrc" }
                .map { ($0, Self.normalize($0.deletingPathExtension().lastPathComponent)) }
            for name in names {
                if let match = candidates.first(where: { $0.1 == name }) { return match.0 }
            }
            // 播放器只报歌名时，允许唯一的“歌手 - 歌名”文件；同名多版本不猜测。
            guard artist.isEmpty else { return nil }
            let matches = candidates.filter { $0.1.hasSuffix("-" + Self.normalize(title)) }
            return matches.count == 1 ? matches[0].0 : nil
        }

        private static func normalize(_ value: String) -> String {
            let folded = value.folding(options: [.caseInsensitive, .widthInsensitive], locale: .current)
            return folded.filter { !$0.isWhitespace }.replacingOccurrences(of: "–", with: "-")
        }
    }

    static func automatic(for song: Song) -> TimedLyrics? {
        // 兼容预览版已选的文件，不再要求配置路径。
        if let legacy = selected?.load(for: song) { return legacy }
        guard let music = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first else { return nil }
        let folder = music.appendingPathComponent("Lyrics", isDirectory: true)
        return LyricsSource(url: folder, boundSong: nil).load(for: song)
    }

    func load(for song: Song) -> TimedLyrics? {
        guard !song.title.isEmpty else { return nil }
        let file: URL
        if url.hasDirectoryPath {
            guard let files = try? FileManager.default.contentsOfDirectory(at: url,
                includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]),
                let match = song.match(in: files) else { return nil }
            file = match
        } else {
            guard boundSong == song.key || song.match(in: [url]) != nil else { return nil }
            file = url
        }
        guard file.pathExtension.lowercased() == "lrc",
              let info = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) <= 2_000_000,
              let data = try? Data(contentsOf: file) else { return nil }
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let utf16 = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])
        guard let text = String(data: data, encoding: utf16 ? .utf16 : .utf8) ?? String(data: data, encoding: gb)
        else { return nil }
        let lyrics = TimedLyrics(text)
        return lyrics.lines.contains(where: { !$0.text.isEmpty }) ? lyrics : nil
    }
}

/// 以播放器新上报的句子校准当前这首歌的同步时间。正值表示实际开唱较晚。
struct LyricCalibration {
    private var samples: [(start: Double, delay: Double)] = []
    private(set) var delay: TimeInterval = 0

    private static func normalized(_ text: String) -> String {
        let simplified = text.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? text
        return simplified.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    @discardableResult
    mutating func observe(_ live: String, at position: TimeInterval, in lyrics: TimedLyrics) -> TimeInterval? {
        let text = Self.normalized(live)
        guard text.count >= 3 else { return nil }
        // 只比较附近的句子，跳过重复副歌、无法辨认的短句和偏差过大的版本。
        let candidates = lyrics.lines.filter { line in
            abs(line.start - position) <= 4 && line.text.components(separatedBy: " / ").contains {
                Self.normalized($0) == text
            }
        }
        guard candidates.count == 1, let start = candidates.first?.start else { return nil }
        guard !samples.contains(where: { $0.start == start }) else { return start }
        let delta = position - start
        samples.append((start, delta))
        if samples.count > 5 { samples.removeFirst() }
        // 至少两行互相印证。取一致样本的中位数，避免一次延迟推送把整首歌带偏。
        let agreed = samples.map(\.delay).filter { abs($0 - delta) <= 0.4 }.sorted()
        guard agreed.count >= 2, agreed.count * 2 > samples.count else { return start }
        let median = (agreed[(agreed.count - 1) / 2] + agreed[agreed.count / 2]) / 2
        if abs(median - delay) >= 0.10 { delay = median }
        return start
    }
}
