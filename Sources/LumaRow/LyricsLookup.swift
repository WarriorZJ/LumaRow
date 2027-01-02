import Foundation

/// 只查询同步文本。时长在本机用来区分同名歌曲、演唱会和录音室版本。
actor LyricsLookup {
    typealias Song = LyricsSource.Song
    static let shared = LyricsLookup(disk: LyricsCache.standard)

    private let session: URLSession
    private let local: (Song) -> TimedLyrics?
    private enum Service { case lrclib, netease }
    private let disk: LyricsCache?
    private let retryDelays: [Duration]
    private var retryAfter: [Service: Date] = [:]
    private struct Key: Hashable {
        let song: Song
        let allowNetease: Bool
    }
    private var cache: [Key: (lyrics: TimedLyrics?, until: Date)] = [:]

    init(session: URLSession? = nil, disk: LyricsCache? = nil,
         retryDelays: [Duration] = [.seconds(2), .seconds(8)],
         local: @escaping (Song) -> TimedLyrics? = LyricsSource.automatic) {
        self.disk = disk
        self.retryDelays = retryDelays
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 10
        self.session = session ?? URLSession(configuration: config)
        self.local = local
    }

    func lyrics(for song: Song, allowNetease: Bool = false) async throws -> TimedLyrics? {
        let key = Key(song: song, allowNetease: allowNetease)
        try Task.checkCancellation()
        if var found = local(song) {
            found.source = .local
            return found
        }
        guard Self.canSearch(song) else { return nil }
        if let hit = cache[key], hit.until > Date(), let found = hit.lyrics { return found }
        if let found = disk?.lyrics(for: song, allowNetease: allowNetease) {
            remember(found, for: key)
            return found
        }
        if let hit = cache[key], hit.until > Date() { return hit.lyrics }
        // 等待播放器分批上报歌名、歌手及时间，也避免连续切歌时发送无用请求。
        try await Task.sleep(for: .milliseconds(450))
        var pending: [Service] = allowNetease ? [.lrclib, .netease] : [.lrclib]
        var failure: Error?
        for delay in [Duration.zero] + retryDelays {
            if delay > .zero { try await Task.sleep(for: delay) }
            var retry: [Service] = []
            for service in pending {
                try Task.checkCancellation()
                do {
                    if let until = retryAfter[service], until > Date() { throw URLError(.resourceUnavailable) }
                    let result = try await (service == .lrclib ? primary(song) : netease(song))
                    try Task.checkCancellation()
                    if var result {
                        result.source = service == .lrclib ? .lrclib : .netease
                        remember(result, for: key)
                        disk?.save(result, for: song, netease: service == .netease)
                        return result
                    }
                } catch {
                    try Task.checkCancellation()
                    // 备用源可立即接手。只重试暂时失败的源，不重复请求已确认未命中的源。
                    if Self.isTransient(error) { retry.append(service) }
                    else { failure = error }
                }
            }
            pending = retry
            if pending.isEmpty { break }
        }
        if let failure { throw failure }
        guard pending.isEmpty else { throw URLError(.resourceUnavailable) }
        remember(nil, for: key)
        return nil
    }

    private static func isTransient(_ error: Error) -> Bool {
        guard let error = error as? URLError else { return false }
        switch error.code {
        case .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotFindHost,
             .cannotConnectToHost, .dnsLookupFailed, .resourceUnavailable: return true
        default: return false
        }
    }

    private func remember(_ match: TimedLyrics?, for key: Key) {
        if cache.count >= 24, let oldest = cache.min(by: { $0.value.until < $1.value.until })?.key {
            cache.removeValue(forKey: oldest)
        }
        cache[key] = (match, Date().addingTimeInterval(match == nil ? 180 : 1800))
    }

    private func primary(_ song: Song) async throws -> TimedLyrics? {
        var match = try await search(song)
        if match == nil, song.splitTitle {
            // 部分播放器将歌曲名放在歌手前面。
            try await Task.sleep(nanoseconds: 300_000_000)
            match = try await search(Song(title: song.artist, artist: song.title, duration: Double(song.seconds)))
        }
        // 按首位歌手重试合唱曲，仍用全部歌手和时长核对候选结果。
        let performers = Self.performers(song.artist)
        if match == nil, performers.count > 1 {
            try await Task.sleep(nanoseconds: 300_000_000)
            match = try await search(song, artistQuery: performers[0])
        }
        if match == nil {
            let traditional = song.converted(to: "Simplified-Traditional")
            let alternate = traditional.key == song.key ? song.converted(to: "Traditional-Simplified") : traditional
            if alternate.key != song.key {
                try await Task.sleep(nanoseconds: 300_000_000)
                match = try await search(alternate)
            }
        }
        return match
    }

    static func canSearch(_ song: Song) -> Bool {
        guard !song.title.isEmpty, !song.artist.isEmpty || song.seconds > 0 else { return false }
        return [song.title, song.artist].allSatisfy {
            $0.count <= 200 && !$0.contains("://") && !$0.hasPrefix("/") && !$0.hasPrefix("~/")
                && $0.rangeOfCharacter(from: .controlCharacters) == nil
        }
    }

    private func checkResponse(_ http: HTTPURLResponse, service: Service) throws {
        if http.statusCode == 429 || http.statusCode == 503 {
            let wait = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? (http.statusCode == 429 ? 60 : 1)
            retryAfter[service] = Date().addingTimeInterval(max(1, wait) * Double.random(in: 1.02...1.2))
        }
        if http.statusCode == 408 || http.statusCode == 429 || (500...599).contains(http.statusCode) {
            throw URLError(.resourceUnavailable)
        }
    }

    private func search(_ song: Song, artistQuery: String? = nil) async throws -> TimedLyrics? {
        try Task.checkCancellation()
        if let until = retryAfter[.lrclib], until > Date() { throw URLError(.resourceUnavailable) }
        var url = URLComponents(string: "https://lrclib.net/api/search")!
        var fields = [URLQueryItem(name: "track_name", value: song.title)]
        if !song.artist.isEmpty { fields.append(URLQueryItem(name: "artist_name", value: artistQuery ?? song.artist)) }
        url.queryItems = fields
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let endpoint = url.url else { throw URLError(.badURL) }
        var request = URLRequest(url: endpoint)
        request.setValue("LumaRow/\(AppVersion.short)",
                         forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        try checkResponse(http, service: .lrclib)
        if http.statusCode == 404 { return nil }
        guard http.statusCode == 200, http.mimeType == "application/json", data.count <= 5_000_000
        else { throw URLError(.badServerResponse) }
        let records = try JSONDecoder().decode([Record].self, from: data)
        return Self.bestMatch(song, in: records)
    }

    struct Record: Decodable {
        let trackName: String
        let artistName: String
        let duration: Double?
        let syncedLyrics: String?
    }

    private struct CloudSearch: Decodable {
        struct Result: Decodable {
            struct Track: Decodable {
                struct Artist: Decodable { let name: String }
                let id: Int
                let name: String
                let duration: Double
                let artists: [Artist]
            }
            let songs: [Track]?
        }
        let result: Result?
        let code: Int
    }

    private struct CloudText: Decodable {
        struct LRC: Decodable { let lyric: String? }
        let lrc: LRC?
        let code: Int
    }

    private func cloudData(_ path: String, fields: [String: String]) async throws -> Data {
        try Task.checkCancellation()
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "music.163.com"
        parts.path = path
        parts.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue("LumaRow/\(AppVersion.short)", forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        try checkResponse(http, service: .netease)
        guard http.statusCode == 200, data.count <= 2_000_000 else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private func netease(_ song: Song) async throws -> TimedLyrics? {
        let words = [song.title, song.artist].filter { !$0.isEmpty }.joined(separator: " ")
        let data = try await cloudData("/api/search/get/web", fields: [
            "s": words, "type": "1", "offset": "0", "limit": "15"
        ])
        let search = try JSONDecoder().decode(CloudSearch.self, from: data)
        guard search.code == 200 else { throw URLError(.badServerResponse) }
        let songs = search.result?.songs ?? []
        let records = songs.map { item in
            Record(trackName: item.name, artistName: item.artists.map(\.name).joined(separator: ","),
                   duration: item.duration / 1000, syncedLyrics: nil)
        }
        var matches = Self.ranked(song, records)
        if matches.isEmpty && song.splitTitle {
            matches = Self.ranked(Song(title: song.artist, artist: song.title, duration: Double(song.seconds)), records)
        }
        guard let index = matches.first else { return nil }
        let response = try await cloudData("/api/song/lyric", fields: [
            "id": String(songs[index].id), "lv": "-1", "kv": "1", "tv": "1"
        ])
        let result = try JSONDecoder().decode(CloudText.self, from: response)
        guard result.code == 200 else { throw URLError(.badServerResponse) }
        return Self.timed(result.lrc?.lyric)
    }

    private static func timed(_ text: String?) -> TimedLyrics? {
        guard let text, !text.isEmpty, text.utf8.count <= 160_000 else { return nil }
        let parsed = TimedLyrics(text)
        return parsed.lines.contains(where: { !$0.text.isEmpty }) ? parsed : nil
    }

    static func bestMatch(_ song: Song, in records: [Record]) -> TimedLyrics? {
        for index in ranked(song, records) {
            if let parsed = timed(records[index].syncedLyrics) { return parsed }
        }
        return nil
    }

    private static func performers(_ name: String) -> [String] {
        name.components(separatedBy: CharacterSet(charactersIn: ",，、&＆/／;；"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func ranked(_ song: Song, _ records: [Record]) -> [Int] {
        func normalized(_ name: String) -> String {
            let simplified = name.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? name
            return simplified.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive],
                                      locale: Locale(identifier: "en_US_POSIX")).filter { $0.isLetter || $0.isNumber }
        }
        let title = normalized(song.title)
        let artist = normalized(song.artist)
        let expected = Set(performers(song.artist).map(normalized).filter { !$0.isEmpty })
        guard !title.isEmpty else { return [] }
        var candidates: [(score: Double, artist: String, index: Int)] = []
        for (index, record) in records.enumerated() {
            guard normalized(record.trackName) == title else { continue }
            let performer = normalized(record.artistName)
            if !artist.isEmpty && performer != artist {
                let parts = Set(performers(record.artistName).map(normalized))
                guard !expected.isEmpty, expected.isSubset(of: parts) else { continue }
            }
            let difference = abs((record.duration ?? 0) - Double(song.seconds))
            if song.seconds > 0 && difference > (artist.isEmpty ? 2 : 5) { continue }
            let score = (song.seconds > 0 ? difference : 0) + (performer == artist ? 0 : 2)
            candidates.append((score, performer, index))
        }
        if artist.isEmpty && Set(candidates.map(\.artist)).count > 1 { return [] }
        return candidates.sorted(by: { $0.score < $1.score }).map(\.index)
    }
}
