import Foundation
import CryptoKit

/// 可随系统缓存一同清除。文件名不包含歌名、歌手或专辑。
struct LyricsCache {
    static let standard = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first.map {
        LyricsCache(directory: $0.appendingPathComponent("io.lumarow.mac/Lyrics-v1", isDirectory: true))
    }
    let directory: URL
    static let lifetime: TimeInterval = 30 * 86400
    static let limit = 256
    private static let maxBytes = 256 * 1024

    static func identifier(_ fields: [String]) -> String {
        let key = fields.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let data = (try? JSONEncoder().encode(key)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func file(for song: LyricsSource.Song, netease: Bool) -> URL {
        let key = Self.identifier([song.title, song.artist, String(song.seconds), netease ? "netease" : "lrclib"])
        return directory.appendingPathComponent("lines-\(key).json")
    }

    func read<T: Decodable>(_ type: T.Type, from file: URL) -> T? {
        guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]),
              info.isRegularFile == true, info.isSymbolicLink != true,
              let size = info.fileSize, size <= Self.maxBytes,
              let date = info.contentModificationDate, date > Date().addingTimeInterval(-Self.lifetime),
              let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    func write<T: Encodable>(_ value: T, to file: URL) throws {
        let data = try JSONEncoder().encode(value)
        guard data.count <= Self.maxBytes else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: file, options: .atomic)
    }

    func lyrics(for song: LyricsSource.Song, allowNetease: Bool) -> TimedLyrics? {
        for netease in allowNetease ? [false, true] : [false] {
            guard var result = read(TimedLyrics.self, from: file(for: song, netease: netease)),
                  result.lines.contains(where: { !$0.text.isEmpty }),
                  zip(result.lines, result.lines.dropFirst()).allSatisfy({ $0.start < $1.start }) else { continue }
            result.source = netease ? .netease : .lrclib
            return result
        }
        return nil
    }

    func save(_ lyrics: TimedLyrics, for song: LyricsSource.Song, netease: Bool) {
        do {
            try write(lyrics, to: file(for: song, netease: netease))
            let manager = FileManager.default
            let files = try manager.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey])
            let entries = files.compactMap { url -> (URL, Date)? in
                guard url.lastPathComponent.range(of: #"^lines-[a-f0-9]{64}\.json$"#, options: .regularExpression) != nil,
                      let info = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]),
                      info.isRegularFile == true, info.isSymbolicLink != true,
                      let date = info.contentModificationDate else { return nil }
                return (url, date)
            }.sorted { $0.1 > $1.1 }
            let cutoff = Date().addingTimeInterval(-Self.lifetime)
            for (index, entry) in entries.enumerated() where index >= Self.limit || entry.1 <= cutoff {
                try? manager.removeItem(at: entry.0)
            }
        } catch {
            // 缓存不可写时，本次匹配和内存缓存照常使用。
        }
    }
}

/// 酷狗每行都可能更换曲目标识。仅用完整专辑信息和精确时长恢复已确认的歌名。
final class KugouTitleMemory {
    private struct Entry: Codable {
        let title: String?  // 同一组信息对应多个歌名时标记为不确定
        let albumID: String?
        let date: Date
    }

    private static let io = DispatchQueue(label: "io.lumarow.mac.song-titles", qos: .utility)
    private let cache: LyricsCache
    private let file: URL
    private var entries: [String: Entry]

    init(cache: LyricsCache) {
        self.cache = cache
        let file = cache.directory.appendingPathComponent("titles.json")
        self.file = file
        entries = Self.io.sync { cache.read([String: Entry].self, from: file) ?? [:] }
    }

    func resolve(_ track: inout NowPlayingStore.Track) {
        guard track.bundleIdentifier == "com.kugou.kgyouth",
              (0.1...86400).contains(track.duration) else { return }
        let restoring = track.title.isEmpty && track.playerLyric != nil
        // 桌面只提供“歌手 - 歌名”和时长。全屏另有歌手和专辑，出现冲突时不猜。
        let song = track.song
        guard !song.artist.isEmpty else { return }
        if !restoring {
            let header = LyricsSource.Song(title: track.title, artist: "", kugou: true)
            guard !header.artist.isEmpty, header.artist == song.artist || header.title == song.artist,
                  LyricsLookup.canSearch(song) else { return }
        }
        let albumID = track.album.isEmpty ? nil : LyricsCache.identifier([track.album])
        let key = LyricsCache.identifier([track.bundleIdentifier, song.artist,
                                          String(Int((track.duration * 1000).rounded()))])
        let now = Date()
        let cutoff = now.addingTimeInterval(-LyricsCache.lifetime)
        let previous = entries[key].flatMap { $0.date > cutoff ? $0 : nil }
        if restoring {
            if let previous, let title = previous.title,
               previous.albumID == nil || previous.albumID == albumID { track.title = title }
            return
        }
        if let previous {
            if previous.title == nil { return }
            if previous.title == song.title && (previous.albumID != nil || albumID == nil) { return }
        }
        entries = entries.filter { $0.value.date > cutoff }
        let conflict = previous != nil && previous?.title != song.title
        entries[key] = Entry(title: conflict ? nil : song.title, albumID: albumID, date: now)
        if entries.count > LyricsCache.limit, let oldest = entries.min(by: { $0.value.date < $1.value.date }) {
            entries.removeValue(forKey: oldest.key)
        }
        Self.io.async { [cache, entries, file] in try? cache.write(entries, to: file) }
    }
}
