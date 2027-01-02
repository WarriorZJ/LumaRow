import AppKit

/// 系统级「正在播放」数据源。
/// macOS 15.4+ 的 mediaremoted 校验调用方权限，第三方 App 进程内直接读 MediaRemote 拿不到数据；
/// 这里复用 vendored 的 ungive/mediaremote-adapter（BSD-3，见 Resources/NowPlaying/UPSTREAM.txt）：
/// 由 Apple 平台二进制 /usr/bin/perl 加载 MediaRemoteAdapter.framework，以 JSON 行流式输出播放信息。
/// 通道失效（系统更新封堵等）时静默降级为「无播放」，不影响其它功能。
final class NowPlayingStore {
    static let shared = NowPlayingStore(titleMemory: LyricsCache.standard.map(KugouTitleMemory.init))
    private let titleMemory: KugouTitleMemory?

    init(titleMemory: KugouTitleMemory? = nil) {
        self.titleMemory = titleMemory
    }

    struct Track {
        var title = ""
        var artist = ""
        var album = ""
        var playing = false
        var bundleIdentifier = ""
        var supportedCommands: [Int: String] = [:] // id -> name
        var artwork: NSImage?
        /// 进度：elapsedTime 对应 timestamp 时刻的已播放秒数，配合 rate 推算当前进度
        var elapsedTime = 0.0
        var duration = 0.0
        var playbackRate = 1.0
        var timestamp: Date?
        var hasProgress = true
        var contentItemIdentifier: String?
        /// 部分播放器会把正在唱的一句写入系统的标题字段。
        var playerLyric: String?

        var song: LyricsSource.Song {
            .init(title: title, artist: artist, duration: duration,
                  kugou: bundleIdentifier.lowercased().hasPrefix("com.kugou."))
        }

        func progress(at now: Date) -> Double? {
            guard hasProgress, duration.isFinite, duration > 0, elapsedTime.isFinite else { return nil }
            return min(1, position(at: now) / duration)
        }

        func position(at now: Date) -> Double {
            guard hasProgress else { return 0 }
            let delta = playing ? max(0, now.timeIntervalSince(timestamp ?? now)) * playbackRate : 0
            return max(0, elapsedTime + delta)
        }

        /// 酷狗全屏时每句都会换标题和 contentItemIdentifier，但专辑、歌手、封面和时间轴不变。
        private func continuesKugouPlayback(_ previous: Track) -> Bool {
            guard duration > 0, hasProgress, previous.hasProgress, !artist.isEmpty else { return false }
            // 进入全屏前只有「歌手 - 歌名」，进入后才有单独的歌手、专辑字段。
            if previous.artist.isEmpty, previous.album.isEmpty, artist == previous.song.artist {
                return abs(elapsedTime - previous.position(at: timestamp ?? Date())) < 3
            }
            guard artist == previous.artist, album == previous.album else { return false }
            if let artwork, let oldCover = previous.artwork { return artwork === oldCover }
            return !album.isEmpty
        }

        /// 播放器报回「歌名 - 歌手」时，以这条元数据为准，包括真正切歌的情况。
        mutating func resolvePlayerLyric(after previous: Track?, timingChanged: Bool) {
            guard bundleIdentifier.lowercased().hasPrefix("com.kugou."), title != previous?.title else { return }
            let candidate = LyricsSource.Song(title: title, artist: "", kugou: true)
            if !candidate.artist.isEmpty,
               artist.isEmpty || candidate.artist == artist || candidate.title == artist { return }
            let line = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let previous, bundleIdentifier == previous.bundleIdentifier else {
                // 概念版全屏中途接入时，第一条也可能只有单句。不要拿它去匹配歌名。
                if bundleIdentifier == "com.kugou.kgyouth", !artist.isEmpty, !album.isEmpty,
                   contentItemIdentifier != nil, duration > 0, hasProgress, elapsedTime > 2, !line.isEmpty {
                    playerLyric = line
                    title = ""
                }
                return
            }
            guard abs(duration - previous.duration) < 0.01 else { return }
            if contentItemIdentifier != previous.contentItemIdentifier {
                guard continuesKugouPlayback(previous) else { return }
            } else if contentItemIdentifier == nil, title != previous.playerLyric {
                guard duration > 0, playing, previous.playing, previous.hasProgress,
                      !previous.song.artist.isEmpty else { return }
            }
            if timingChanged, hasProgress, elapsedTime < 2, previous.position(at: timestamp ?? Date()) > 4,
               title != previous.playerLyric { return }
            if !line.isEmpty, line != previous.song.title { playerLyric = line }
            title = previous.title
            if artist.isEmpty { artist = previous.artist }
        }
    }

    static let lyricsStatusChanged = Notification.Name("LumaRow.LyricsStatusChanged")
    enum LyricsStatus: String {
        case waiting = "等待播放"
        case searching = "正在匹配"
        case synced = "已匹配同步歌词"
        case player = "正在显示播放器歌词"
        case missing = "暂无匹配的同步歌词"
        case unavailable = "暂时无法连接歌词服务"
        case noProgress = "播放器未提供进度"
    }
    private(set) var lyricsStatus: LyricsStatus = .waiting
    private(set) var lyricSource = LyricsStatus.waiting.rawValue
    private(set) var backupStatus = LyricsStatus.waiting.rawValue

    func updateLyricsStatus(_ status: LyricsStatus, lookup: LyricsStatus, source: TimedLyrics.Source?, kugou: Bool) {
        let live = status == .player
        let current = live ? (kugou ? "酷狗实时歌词" : "播放器实时歌词") : (source?.rawValue ?? status.rawValue)
        let backup = source.map { live ? "已就绪 · " + $0.rawValue : "使用中" } ?? lookup.rawValue
        guard status != lyricsStatus || current != lyricSource || backup != backupStatus else { return }
        lyricsStatus = status
        lyricSource = current
        backupStatus = backup
        NotificationCenter.default.post(name: Self.lyricsStatusChanged, object: nil)
    }

    var onTrackChanged: ((Track?) -> Void)?

    private(set) var track: Track?

    private var process: Process?
    private var shouldRun = false
    private var state: [String: Any] = [:]
    private var lastArtworkEncoding: String?
    private var lastTrackFingerprint = ""
    /// 管道读取按块到达，块边界与换行不对齐；先缓冲，按完整行解析
    private var lineBuffer = Data()
    private var restartWorkItem: DispatchWorkItem?

    // MARK: - 资源路径

    /// App 内路径：Contents/Resources/NowPlaying/{pl, framework}
    /// 开发态回退到仓库 Resources/NowPlaying（swift run 时 Bundle.main 无资源目录）。
    private static func adapterPaths() -> (script: String, framework: String)? {
        let script = "mediaremote-adapter.pl"
        let candidates: [URL?] = [
            Bundle.main.resourceURL?.appendingPathComponent("NowPlaying"),
            FileManager.default.currentDirectoryPath.isEmpty
                ? nil
                : URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/NowPlaying")
        ]
        for base in candidates.compactMap({ $0 }) {
            let pl = URL(fileURLWithPath: base.path).appendingPathComponent(script).path
            let fw = URL(fileURLWithPath: base.path).appendingPathComponent("MediaRemoteAdapter.framework").path
            if FileManager.default.fileExists(atPath: pl),
               FileManager.default.fileExists(atPath: fw + "/MediaRemoteAdapter") {
                return (pl, fw)
            }
        }
        return nil
    }

    static var isAvailable: Bool { adapterPaths() != nil }

    private static let iso8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let fractionalTimestamp: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    // MARK: - 生命周期

    func start() {
        guard Self.isAvailable else {
            DebugLog.write("nowPlaying.start skipped: adapter resources missing")
            return
        }
        guard !shouldRun else { return }
        shouldRun = true
        spawnStream()
    }

    func stop() {
        shouldRun = false
        restartWorkItem?.cancel()
        process?.terminate()
        process = nil
        clearPlayback()
    }

    private func clearPlayback() {
        state = [:]
        lastArtworkEncoding = nil
        lineBuffer = Data()
        lastTrackFingerprint = ""
        if track != nil {
            track = nil
            onTrackChanged?(nil)
        }
    }

    // MARK: - 播放控制

    enum Action: Int {
        case toggle = 2, next = 4, previous = 5

        func commandID(for track: Track?) -> Int {
            guard let track else { return rawValue }
            let commands = track.supportedCommands
            if let id = commands.first(where: { $0.value == commandName })?.key { return id }
            if self == .toggle {
                let name = track.playing ? "Pause" : "Play"
                if let id = commands.first(where: { $0.value == name })?.key { return id }
            }
            // 部分播放器不公布 supportedCommands，仍可接收系统标准媒体命令。
            return rawValue
        }

        var commandName: String {
            switch self {
            case .toggle: return "TogglePlayPause"
            case .previous: return "PreviousTrack"
            case .next: return "NextTrack"
            }
        }
    }

    private let commandQueue = DispatchQueue(label: "io.lumarow.mac.playback")

    func send(_ action: Action) {
        guard let paths = Self.adapterPaths() else { return }
        let id = action.commandID(for: track)
        commandQueue.async {
            let command = Process()
            command.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
            command.arguments = [paths.script, paths.framework, "send", String(id), "--force"]
            command.standardOutput = FileHandle.nullDevice
            command.standardError = FileHandle.nullDevice
            do {
                try command.run()
                command.waitUntilExit()
                DebugLog.write("nowPlaying.send \(action.commandName) id=\(id) exit=\(command.terminationStatus)")
            } catch {
                DebugLog.write("nowPlaying.send \(action.commandName) failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - stream 进程

    private func spawnStream() {
        guard shouldRun, process == nil, let paths = Self.adapterPaths() else { return }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = [paths.script, paths.framework, "stream", "--debounce=100", "--allow-missing-title"]

        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice

        p.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async {
                guard let self, self.shouldRun, self.process === finished else { return }
                self.process = nil
                self.clearPlayback()
                DebugLog.write("nowPlaying.stream exited; restart in 3s")
                let item = DispatchWorkItem { [weak self] in self?.spawnStream() }
                self.restartWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: item)
            }
        }

        do {
            try p.run()
        } catch {
            DebugLog.write("nowPlaying.stream spawn error: \(error)")
            return
        }
        process = p

        pipe.fileHandleForReading.readabilityHandler = { [weak self, weak p] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            DispatchQueue.main.async {
                guard let self, let p, self.process === p else { return }
                self.consume(data: data)
            }
        }
        DebugLog.write("nowPlaying.stream spawned pid=\(p.processIdentifier)")
    }

    // MARK: - JSON 解析（diff 模式：payload 增量合并进 state）

    private func consume(data: Data) {
        lineBuffer.append(data)
        // 提取所有完整行；剩余半行留在缓冲区等下一块
        while let range = lineBuffer.range(of: Data([0x0A])) {
            let lineData = lineBuffer.subdata(in: lineBuffer.startIndex..<range.lowerBound)
            lineBuffer.removeSubrange(lineBuffer.startIndex..<range.upperBound)
            guard !lineData.isEmpty else { continue }
            consume(line: String(decoding: lineData, as: UTF8.self))
        }
    }

    func consume(line: String) {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["payload"] != nil
        else { return }

        let payload = object["payload"] as? [String: Any] ?? [:]
        let isDiff = object["payload"] is [String: Any] && (object["diff"] as? Bool) == true
        if isDiff {
            // 单独上报进度时不能沿用旧时间戳。
            if payload["elapsedTime"] != nil && payload["timestamp"] == nil {
                state.removeValue(forKey: "timestamp")
            }
            for (key, value) in payload {
                if value is NSNull {
                    state.removeValue(forKey: key)
                } else {
                    state[key] = value
                }
            }
        } else {
            state = payload
        }
        rebuildTrack(timingChanged: !isDiff || payload["elapsedTime"] != nil)
    }

    private func rebuildTrack(timingChanged: Bool) {
        guard !state.isEmpty else {
            track = nil
            lastArtworkEncoding = nil
            onTrackChanged?(nil)
            return
        }
        var commands: [Int: String] = [:]
        for command in state["supportedCommands"] as? [[String: Any]] ?? [] {
            guard let id = command["id"] as? Int, let name = command["name"] as? String,
                  (command["enabled"] as? Bool) != false else { continue }
            commands[id] = name
        }

        let artwork = currentArtwork()

        let playingNow = (state["playing"] as? Bool) ?? ((state["playbackRate"] as? Double ?? 0) > 0)
        let timestampDate = (state["timestamp"] as? String).flatMap {
            Self.iso8601.date(from: $0) ?? Self.fractionalTimestamp.date(from: $0)
        }
        let now = Date()
        let reportedRate = (state["playbackRate"] as? NSNumber)?.doubleValue ?? 1
        let rate = reportedRate > 0 ? reportedRate : 1
        let seconds = (state["elapsedTime"] as? NSNumber)?.doubleValue
        let hasProgress = seconds.map { $0.isFinite && $0 >= 0 } ?? false
        var estimate = seconds ?? 0
        if !hasProgress {
            estimate = 0
        } else if playingNow, let timestampDate {
            estimate += max(0, now.timeIntervalSince(timestampDate)) * rate
        }

        var next = Track(
            title: state["title"] as? String ?? "",
            artist: state["artist"] as? String ?? "",
            album: state["album"] as? String ?? "",
            playing: playingNow,
            bundleIdentifier: state["bundleIdentifier"] as? String ?? "",
            supportedCommands: commands,
            artwork: artwork,
            elapsedTime: max(0, estimate),
            duration: (state["duration"] as? NSNumber)?.doubleValue ?? 0,
            playbackRate: rate,
            timestamp: now,
            hasProgress: hasProgress,
            contentItemIdentifier: state["contentItemIdentifier"] as? String
        )
        next.resolvePlayerLyric(after: track, timingChanged: timingChanged)
        if Settings.showLyrics { titleMemory?.resolve(&next) }
        if let track {
            // 识别播放器歌词后再判断是否切歌，避免把每句都当成新曲、丢掉进度。
            if !timingChanged {
                if (!track.title.isEmpty && next.title != track.title)
                    || (!track.bundleIdentifier.isEmpty && next.bundleIdentifier != track.bundleIdentifier) {
                    state.removeValue(forKey: "elapsedTime")
                    next.hasProgress = false
                    next.elapsedTime = 0
                } else if hasProgress, next.title == track.title, next.artist == track.artist {
                    next.elapsedTime = track.position(at: now)
                }
            }
        }
        track = next
        let fingerprint = "\(next.title)|\(next.artist)|\(next.playing)|\(next.artwork != nil)"
        if fingerprint != lastTrackFingerprint {
            lastTrackFingerprint = fingerprint
            DebugLog.write(
                "nowPlaying.track playing=\(next.playing) artwork=\(next.artwork != nil) app=\(next.bundleIdentifier)"
            )
        }
        onTrackChanged?(next)
    }

    /// 进度事件通常不更换封面。复用图像也使背景取色只在封面变化时执行。
    private func currentArtwork() -> NSImage? {
        guard let encoded = state["artworkData"] as? String, !encoded.isEmpty else {
            lastArtworkEncoding = nil
            return nil
        }
        if encoded == lastArtworkEncoding { return track?.artwork }
        lastArtworkEncoding = encoded
        guard let data = Data(base64Encoded: encoded) else { return nil }
        return NSImage(data: data)
    }
}
