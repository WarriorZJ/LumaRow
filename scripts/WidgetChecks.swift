import AppKit

@main
enum WidgetChecks {
    static func main() throws {
        try checkQuota()
        try checkLyrics()
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Settings.registerDefaults()
        for key in [SettingsKey.compactMusicWidth, SettingsKey.animateLyrics, SettingsKey.autoCalibrateLyrics,
                    SettingsKey.gamePowerSaving, SettingsKey.lyricOffsetSteps] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        precondition(Settings.compactMusicWidth == 200 && Settings.animateLyrics && Settings.autoCalibrateLyrics
                     && Settings.gamePowerSaving && Settings.lyricOffsetSteps == 0)
        checkMenuBarVisibility()
        UserDefaults.standard.removeObject(forKey: SettingsKey.adaptiveLyricsWidth)
        precondition(Settings.adaptiveLyricsWidth)
        Settings.showLyrics = false
        Settings.neteaseLyrics = false
        Settings.showQuotaWidgets = true
        Settings.showNowPlaying = true
        Settings.updateMeasuredContentWidth(685)
        Settings.quotaWidgetWidth = 220
        checkMotionAndTiming()
        try checkLyricsPanel()
        checkBrowserPolicy()
        checkPlaybackEvents()
        checkPlaybackLight()
        checkPlayer()
        checkAutomaticLyrics()
        checkPlayerLyrics()
        checkLyricHandoff()
        try checkTitleMemory()
        try checkLyricsPersistence()
        checkCalibration()
        checkResize()
        print("PASS: Dock and menu bar visibility, browser Touch Bar policy, playback light, quota cache, Kugou metadata, lyrics, title memory, disk cache, retries, calibration, progress, artwork colors, buttons, settings panel, adaptive width animation, interludes, lyric offset and full-screen power saving")
    }

    static func checkMenuBarVisibility() {
        UserDefaults.standard.removeObject(forKey: SettingsKey.showMenuBarIcon)
        Settings.enabled = true
        precondition(Settings.menuBarIconVisible)
        for preference in [true, false] {
            Settings.showMenuBarIcon = preference
            Settings.enabled = false
            precondition(!Settings.menuBarIconVisible)
            Settings.registerDefaults()
            precondition(!Settings.menuBarIconVisible && Settings.showMenuBarIcon == preference)
            Settings.enabled = true
            precondition(Settings.menuBarIconVisible == preference)
        }
        Settings.showMenuBarIcon = true
    }

    static func checkQuota() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("rollout-test.jsonl")
        let reader = CodexQuotaReader()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let sample = #"{"timestamp":"2027-01-15T07:00:00.079Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":12,"window_minutes":300,"resets_at":1800000900},"secondary":{"used_percent":34,"window_minutes":10080,"resets_at":1800010000}}}}"#
        let other = sample.replacingOccurrences(of: "codex", with: "other")
        func read(_ date: Date) -> CodexQuotaState { reader.read(at: folder, now: date) }
        precondition(read(now) == .missing)
        try other.write(to: file, atomically: true, encoding: .utf8)
        precondition(read(now) == .missing)
        let data = [sample, other, String(repeating: "x", count: 66000), "{\"payload\":"].joined(separator: "\n")
        try data.write(to: file, atomically: true, encoding: .utf8)
        guard case let .available(quota) = read(now) else { fatalError("missing quota") }
        precondition(quota.windows.map(\.shortPeriod) == ["5h", "7d"])
        precondition(quota.windows.map(\.percent) == ["12%", "34%"])
        precondition(quota.windows.map(\.usageText) == ["5h 已用 12%", "7d 已用 34%"])
        guard case let .available(weekly) = read(now.addingTimeInterval(1000)) else { fatalError() }
        precondition(weekly.windows.map(\.shortPeriod) == ["7d"])
        precondition(read(now.addingTimeInterval(10000)) == .expired)
        let single = sample.replacingOccurrences(of: "300,", with: "10080,")
            .replacingOccurrences(of: #""secondary":"#, with: #""secondary":null,"ignored":"#)
        try single.write(to: file, atomically: true, encoding: .utf8)
        guard case let .available(weeklyOnly) = read(now) else { fatalError() }
        precondition(weeklyOnly.windows.map(\.shortPeriod) == ["7d"])
        precondition(weeklyOnly.windows.first?.usageText == "7d 已用 12%")
        let scans = reader.fullScanCount
        precondition(read(now.addingTimeInterval(30)) == .available(weeklyOnly))
        precondition(reader.fullScanCount == scans)
        let day = folder.appendingPathComponent("2027/01/15", isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let fresh = day.appendingPathComponent("rollout-next.jsonl")
        let update = single.replacingOccurrences(of: "07:00:00", with: "07:00:05")
            .replacingOccurrences(of: #""used_percent":12"#, with: #""used_percent":52"#)
        try update.write(to: fresh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(45)], ofItemAtPath: fresh.path)
        guard case let .available(newQuota) = read(now.addingTimeInterval(60)) else { fatalError() }
        precondition(newQuota.windows.first?.percent == "52%" && reader.fullScanCount == scans)
        try FileManager.default.removeItem(at: fresh)
        precondition(read(now.addingTimeInterval(90)) == .available(weeklyOnly))
        precondition(reader.read(at: folder, now: now, forceScan: true) == .available(weeklyOnly))
        precondition(reader.fullScanCount == scans + 1)
        precondition(read(now.addingTimeInterval(301)) == .available(weeklyOnly))
        precondition(reader.fullScanCount == scans + 2)
    }

    static func checkLyrics() throws {
        let text = "[offset:+200]\n[00:01.20][00:05.2]第一个标记\n[00:03.20]第二个标记\n[00:06.20]"
        let parsed = TimedLyrics(text)
        precondition(parsed.position(at: 0).text == nil)
        precondition(parsed.position(at: 1.1).text == "第一个标记")
        precondition(parsed.position(at: 3.1).text == "第二个标记")
        precondition(parsed.position(at: 5.1).text == "第一个标记")
        precondition(parsed.position(at: 6.1).text == nil)
        precondition(parsed.position(at: 3.1).next == 5)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("测试者 - 示例.LRC")
        try text.write(to: file, atomically: true, encoding: .utf8)
        let source = LyricsSource(url: folder, boundSong: nil)
        let song = LyricsSource.Song(title: "示例", artist: "测试者")
        precondition(source.load(for: song)?.lines.count == 4)
        precondition(source.load(for: .init(title: "测试者 - 示例", artist: ""))?.lines.count == 4)
        precondition(source.load(for: .init(title: "不匹配", artist: "")) == nil)
        let bound = LyricsSource(url: file, boundSong: "测试者-另一个标题")
        precondition(bound.load(for: .init(title: "另一个标题", artist: "测试者")) != nil)
        try "[00:00]\n[00:04] ".write(to: file, atomically: true, encoding: .utf8)
        precondition(source.load(for: song) == nil)
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        var track = NowPlayingStore.Track()
        track.elapsedTime = 2
        track.timestamp = base
        precondition(track.position(at: base.addingTimeInterval(2)) == 2)
        track.playing = true
        track.playbackRate = 1.5
        precondition(track.position(at: base.addingTimeInterval(2)) == 5)
        track.duration = 10
        precondition(track.progress(at: base.addingTimeInterval(2)) == 0.5)
        track.hasProgress = false
        precondition(track.progress(at: base.addingTimeInterval(2)) == nil)
        track.bundleIdentifier = "com.kugou.kgyouth"
        track.title = "测试者－《示例》【无损】 - 酷狗概念版"
        track.artist = "酷狗概念版"
        precondition(track.song.title == "示例" && track.song.artist == "测试者")
        track.title = "《示例》—测试者"
        precondition(track.song.title == "示例" && track.song.artist == "测试者")
        track.title = "测试者 - 示例 (Live) [SQ]"
        precondition(track.song.title == "示例 (Live)")
        track.title = "Love-Song"
        precondition(track.song.title == track.title && track.song.artist.isEmpty)
        let duet = LyricsSource.Song(title: "示例", artist: "甲、乙", duration: 100)
        let versions = ["甲", "乙 / 甲"].map {
            LyricsLookup.Record(trackName: "示例", artistName: $0, duration: 100, syncedLyrics: "[00:00]标记")
        }
        precondition(LyricsLookup.bestMatch(duet, in: [versions[0]]) == nil)
        precondition(LyricsLookup.bestMatch(duet, in: versions) != nil)
    }

    static func checkBrowserPolicy() {
        func native(_ bundle: String?, enabled: Bool = true, fn: Bool = false) -> Bool {
            TouchBarSetup.prefersSystemControls(for: bundle, browserControls: enabled,
                                                functionKeys: fn, defaultBrowserID: "test.browser")
        }
        for browser in ["com.apple.Safari", "com.google.Chrome", "com.work.pc.doubao.browser",
                        "org.mozilla.firefox", "test.browser"] {
            precondition(native(browser) && !native(browser, enabled: false))
        }
        for app in ["com.apple.finder", "com.apple.Terminal", "com.apple.Music", "com.kugou.kgyouth"] {
            precondition(!native(app) && !native(app, enabled: false))
            precondition(native(app, enabled: false, fn: true))
        }
        precondition(!native(nil))
    }

    static func checkPlaybackEvents() {
        let store = NowPlayingStore()
        store.consume(line: #"{"payload":{"playing":true,"bundleIdentifier":"com.kugou.kgyouth","title":"示例一","duration":60}}"#)
        precondition(store.track?.progress(at: Date()) == nil)
        store.consume(line: #"{"diff":true,"payload":{"elapsedTime":12,"playing":false}}"#)
        precondition(store.track?.progress(at: Date()) == 0.2)
        store.consume(line: #"{"diff":true,"payload":{"title":"示例二","playing":true}}"#)
        precondition(store.track?.progress(at: Date()) == nil)
        store.consume(line: #"{"diff":true,"payload":{"elapsedTime":0}}"#)
        precondition(store.track?.hasProgress == true)
        store.consume(line: #"{"diff":true,"payload":{"bundleIdentifier":"other.player"}}"#)
        precondition(store.track?.hasProgress == false)
        store.consume(line: #"{"diff":true,"payload":{"elapsedTime":5,"duration":0}}"#)
        precondition(store.track?.progress(at: Date()) == nil)
    }

    static func checkPlaybackLight() {
        final class Panel: TouchBarDimming {
            var step = 4
            var writes: [Int] = []
            func setStep(_ next: Int) -> Bool {
                writes.append(next)
                step = next
                return true
            }
        }
        let panel = Panel()
        var unlocked = true
        var lastInput: TimeInterval = 1
        let light = PlaybackLight(panel: panel, canLight: { unlocked }, lastInput: { lastInput })
        var track = NowPlayingStore.Track(title: "测试", playing: true, duration: 90)
        light.update(track)
        light.check()
        precondition(light.active && panel.writes == [1])
        track.playing = false
        light.update(track)
        precondition(!light.active && panel.writes == [1, 4])
        unlocked = false
        track.playing = true
        light.update(track)
        precondition(panel.step == 4)
        unlocked = true
        panel.step = 2
        light.check()
        precondition(panel.step == 1)
        lastInput += 60
        light.update(nil)
        precondition(panel.step == 1 && !light.active)
        panel.step = 4
        track.elapsedTime = 90
        light.update(track)
        precondition(panel.step == 4 && !light.active)
        track.hasProgress = false
        track.title = ""
        track.playerLyric = "播放标记"
        light.update(track)
        precondition(light.active)
        light.stop()
        let store = NowPlayingStore()
        Settings.showNowPlaying = false
        let widget = NowPlayingWidget(store: store, playbackLight: light, send: { _ in })
        widget.start()
        Settings.showNowPlaying = true
        Settings.keepTouchBarLit = false
        store.onTrackChanged?(track)
        precondition(!light.active)
        Settings.keepTouchBarLit = true
        store.onTrackChanged?(track)
        precondition(light.active && panel.step == 1)
        widget.stop()
        precondition(!light.active && panel.step == 4)
        let unsupported = PlaybackLight(panel: nil)
        unsupported.update(track)
        precondition(!unsupported.active)
    }

    static func checkPlayer() {
        typealias Action = NowPlayingStore.Action
        var actions: [Action] = []
        let widget = NowPlayingWidget(send: { actions.append($0) })
        let view = widget.contentView!
        for width in [110, 130, 210, 300] {
            Settings.nowPlayingWidgetWidth = width
            widget.applyLayout()
            let buttons = view.subviews.compactMap { $0 as? WidgetButton }
            precondition(view.frame.width == CGFloat(width) && buttons.count == 4)
            precondition(widget.progressArea == view.bounds)
            precondition(buttons.last!.frame.maxX == view.bounds.maxX)
            precondition(buttons.dropFirst().allSatisfy { $0.frame.width >= 28 && $0.image != nil })
            actions.removeAll()
            for button in buttons {
                precondition(view.hitTest(NSPoint(x: button.frame.midX, y: 15)) === button)
                button.performClick(nil)
            }
            precondition(actions == [.toggle, .previous, .toggle, .next])
            precondition(Settings.dockViewportWidth >= Settings.dockMinWidth)
            precondition(Settings.dockViewportWidth + width + Settings.quotaWidgetWidth == Settings.dockContentWidth)
        }
        var track = NowPlayingStore.Track()
        track.supportedCommands = [0: "Play", 1: "Pause", 4: "NextTrack"]
        precondition(Action.toggle.commandID(for: track) == 0)
        track.playing = true
        precondition(Action.toggle.commandID(for: track) == 1)
        precondition(Action.next.commandID(for: track) == 4)
        precondition(Action.previous.commandID(for: track) == 5)
        precondition(Action.toggle.commandID(for: nil) == 2)
    }

    static func checkResize() {
        let strip = TouchBarLayoutStripView(frame: NSRect(x: 0, y: 0, width: Settings.dockContentWidth + 2, height: 44))
        let window = NSWindow(contentRect: strip.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = strip
        Settings.nowPlayingWidgetWidth = 180
        Settings.saveWidgetOrder(["quotas", "nowplaying"])
        Settings.setWidgetSide("left", for: "quotas")
        for right in [false, true] {
            Settings.setWidgetSide(right ? "right" : "left", for: "nowplaying")
            var commits: [Int] = []
            strip.onWidgetWidthChanged = { key, width, commit in
                precondition(key == "nowplaying")
                if commit { commits.append(Int(width.rounded())) }
            }
            func event(_ type: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 22), modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                    clickCount: 1, pressure: 1)!
            }
            let edge = right ? strip.bounds.maxX - 181 : 401
            let newEdge = edge + (right ? -40 : 40)
            strip.mouseDown(with: event(.leftMouseDown, edge))
            strip.mouseDragged(with: event(.leftMouseDragged, newEdge))
            strip.mouseUp(with: event(.leftMouseUp, newEdge))
            precondition(commits == [220])
        }
    }

    static func checkPlayerLyrics() {
        let store = NowPlayingStore()
        Settings.showNowPlaying = false
        Settings.showLyrics = true
        let player = NowPlayingWidget(store: store, lookup: LyricsLookup(local: { _ in TimedLyrics("[00:01]本地标记") }), send: { _ in })
        player.start()
        Settings.showNowPlaying = true
        Settings.nowPlayingWidgetWidth = 340
        defer {
            Settings.showLyrics = false
            player.stop()
        }
        store.consume(line: #"{"payload":{"bundleIdentifier":"com.kugou.kgyouth","contentItemIdentifier":"A","title":"测试者 - 示例","duration":180,"elapsedTime":50}}"#)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        precondition(player.displayedLyric == "本地标记")
        for line in ["第一句", "第二句"] {
            store.consume(line: #"{"diff":true,"payload":{"title":"\#(line)"}}"#)
            precondition(store.track?.elapsedTime == 50 && store.lyricsStatus == .player)
            precondition(player.displayedText == "示例" && player.displayedArtist == "测试者")
            precondition(player.displayedLyric == line && player.lyricArea.minX > player.songArea.maxX)
            precondition(player.effectiveWidth == 340)
        }
        store.consume(line: #"{"diff":true,"payload":{"elapsedTime":0}}"#)
        precondition(player.displayedText == "示例" && player.displayedLyric == "♪")
        store.consume(line: #"{"diff":true,"payload":{"elapsedTime":50}}"#)
        store.consume(line: #"{"diff":true,"payload":{"title":"测试者 - 示例"}}"#)
        precondition(player.displayedLyric == "本地标记" && store.track?.elapsedTime == 50)
        store.consume(line: #"{"diff":true,"payload":{"title":"下一首","contentItemIdentifier":"B"}}"#)
        precondition(player.displayedText == "下一首" && player.displayedLyric.isEmpty)
        precondition(store.lyricsStatus == .noProgress && player.effectiveWidth == 340)
        store.consume(line: #"{"diff":true,"payload":{"title":"第三首","duration":200,"elapsedTime":0}}"#)
        precondition(player.displayedText == "第三首" && player.displayedLyric.isEmpty)
        store.consume(line: #"{"payload":{"bundleIdentifier":"com.kugou.kgyouth","title":"测试者 - 示例","duration":180,"elapsedTime":50,"playing":true}}"#)
        store.consume(line: #"{"diff":true,"payload":{"title":"第三句"}}"#)
        precondition(player.displayedText == "示例" && player.displayedLyric == "第三句")
        store.consume(line: #"{"diff":true,"payload":{"playing":false}}"#)
        precondition(player.displayedText == "示例" && player.displayedLyric == "第三句")
        store.consume(line: #"{"diff":true,"payload":{"title":"测试者 - 新歌"}}"#)
        precondition(player.displayedText == "新歌" && player.displayedLyric.isEmpty)

        // 全屏实测每句都是完整事件，连曲目标识也在变化。
        func fullEvent(_ title: String, _ id: Int, _ elapsed: Double, album: String = "专辑") {
            store.consume(line: #"{"payload":{"bundleIdentifier":"com.kugou.kgyouth","title":"\#(title)","artist":"测试者","album":"\#(album)","contentItemIdentifier":"ID-\#(id)","duration":235.75,"elapsedTime":\#(elapsed),"playing":true}}"#)
        }
        fullEvent("示例 - 测试者", 1, 1)
        let song = store.track!.song
        var changes = 0
        player.onWidthChanged = { changes += 1 }
        // 切歌先报歌手和歌名，再补进度，整个过程不能改变音乐区宽度。
        store.consume(line: #"{"payload":{"bundleIdentifier":"com.kugou.kgyouth","title":"测试者 - 过渡曲目","playing":true}}"#)
        precondition(store.lyricsStatus == .noProgress && player.effectiveWidth == 340)
        fullEvent("示例 - 测试者", 1, 1)
        precondition(store.lyricsStatus == .searching && player.effectiveWidth == 340)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        precondition(store.lyricsStatus == .synced && changes == 0)
        for id in 2...12 {
            let line = "测试句 - 第\(id)行"
            fullEvent(line, id, Double(id))
            precondition(store.lyricsStatus == .player && store.track?.song == song)
            precondition(player.displayedText == "示例" && player.displayedArtist == "测试者")
            precondition(player.displayedLyric == line && player.lyricArea.minX > player.songArea.maxX)
        }
        precondition(changes == 0 && player.effectiveWidth == 340)
        fullEvent("另一首 - 测试者", 13, 0)
        precondition(player.displayedText == "另一首" && player.displayedLyric.isEmpty)
        fullEvent("不同歌曲", 14, 35, album: "新专辑")
        precondition(player.displayedText == "不同歌曲" && player.displayedLyric.isEmpty)
        store.consume(line: #"{"payload":null}"#)
        fullEvent("中途收到的第一句", 15, 46)
        precondition(player.displayedText == "正在播放" && player.displayedLyric == "中途收到的第一句")
        precondition(store.track?.song.title.isEmpty == true && player.songArea.width >= 44)
        fullEvent("中途收到的第二句", 16, 50)
        fullEvent("中途收到的第三句", 17, 53)
        precondition(player.displayedText == "正在播放" && player.displayedArtist == "测试者")
        precondition(player.displayedLyric == "中途收到的第三句" && player.lyricArea.minX > player.songArea.maxX)
        fullEvent("实际歌名 - 测试者", 18, 55)
        precondition(player.displayedText == "实际歌名" && player.displayedLyric.isEmpty)
        store.consume(line: #"{"payload":{"bundleIdentifier":"com.kugou.kgyouth","title":"测试者 - 桌面曲目","duration":235.75,"elapsedTime":62,"playing":true,"contentItemIdentifier":"desktop"}}"#)
        fullEvent("切进游戏后的首句", 19, 63)
        precondition(player.displayedText == "桌面曲目" && player.displayedLyric == "切进游戏后的首句")
    }

    static func checkLyricHandoff() {
        Settings.showNowPlaying = false
        Settings.showLyrics = true
        let store = NowPlayingStore()
        let lookup = LyricsLookup(local: { _ in TimedLyrics("[00:00]标记一\n[00:00.45]标记二\n[00:01.1]标记三\n[00:02]标记四") })
        let player = NowPlayingWidget(store: store, lookup: lookup, send: { _ in })
        player.start()
        Settings.showNowPlaying = true
        Settings.nowPlayingWidgetWidth = 340
        defer { Settings.showLyrics = false; player.stop() }
        var track = NowPlayingStore.Track(title: "示例", artist: "测试者", playing: true, duration: 10,
                                          timestamp: Date(), playerLyric: "全屏标记")
        func wait(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        func update() { store.onTrackChanged?(track) }
        update()
        wait(0.15)
        precondition(player.displayedLyric == "全屏标记" && store.lyricsStatus == .player)
        // 切出后完全没有媒体事件，仍要按同步歌词时间轴连续换行。
        wait(0.55)
        precondition(player.displayedLyric == "标记二" && store.lyricsStatus == .synced)
        player.applyLayout()
        update()
        wait(0.6)
        precondition(player.displayedLyric == "标记三" && player.effectiveWidth == 340)
        track.playerLyric = "返回全屏"
        update()
        precondition(player.displayedLyric == "返回全屏" && store.lyricsStatus == .player)
        track.playing = false
        track.elapsedTime = 1.95
        update()
        wait(0.15)
        precondition(player.displayedLyric == "返回全屏")
        track.playing = true
        track.timestamp = Date()
        update()
        wait(0.18)
        precondition(player.displayedLyric == "标记四" && player.lyricArea.minX > player.songArea.maxX)
    }
}

// 用本机响应测试线上匹配流程。不会向外部服务发送任何歌曲信息。
private final class LyricsStub: URLProtocol {
    static let lock = NSLock()
    private static var requests = [URL]()
    static var urls: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        Self.lock.lock()
        Self.requests.append(url)
        let firstRequest = Self.requests.filter { $0 == url }.count == 1
        Self.lock.unlock()
        if url.query?.contains("Offline") == true ||
            (url.host == "lrclib.net" && url.query?.contains("RecoverOnce") == true && firstRequest) {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        var samples = #"[{"trackName":"样例+一","artistName":"测试者","duration":20,"syncedLyrics":"[00:00]同歌名但时长不同"},{"trackName":"样例+一","artistName":"测试者","duration":200,"syncedLyrics":"[00:00]标记一\n[00:01]标记二\n[00:10]标记三\n[00:20]这句测试文字完整显示\n[00:40]"}]"#
        if url.host == "lrclib.net", url.query?.contains("RecoverOnce") == true {
            samples = #"[{"trackName":"RecoverOnce","artistName":"Test","duration":200,"syncedLyrics":"[00:00]恢复标记\n[00:05]第二个标记"}]"#
        } else if url.path == "/api/search/get/web" {
            samples = #"{"code":200,"result":{"songs":[{"id":42,"name":"Sample","duration":200000,"artists":[{"name":"Test"}]}]}}"#
        } else if url.path == "/api/song/lyric" {
            samples = #"{"code":200,"lrc":{"lyric":"[00:00.00]备用标记"}}"#
        }
        let reply = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                    headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: reply, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(samples.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private extension WidgetChecks {
    static func checkAutomaticLyrics() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LyricsStub.self]
        let lookup = LyricsLookup(session: URLSession(configuration: config), retryDelays: [], local: { _ in nil })
        let store = NowPlayingStore()
        Settings.showNowPlaying = false   // 不启动真实的媒体进程
        Settings.showLyrics = false
        let player = NowPlayingWidget(store: store, lookup: lookup, send: { _ in })
        player.start()
        Settings.showNowPlaying = true
        var track = NowPlayingStore.Track(title: "测试者 - 样例+一", playing: true,
                                          elapsedTime: 5, duration: 200, timestamp: Date())
        func wait(_ t: Double) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }
        func show() { store.onTrackChanged?(track) }
        show()
        wait(0.55)
        precondition(LyricsStub.urls.isEmpty)
        Settings.showLyrics = true
        show()
        precondition(store.lyricsStatus == .searching)
        Settings.showLyrics = false
        show()
        wait(0.55)
        precondition(store.lyricsStatus == .waiting && LyricsStub.urls.isEmpty)
        Settings.showLyrics = true
        track.title = "测试者 - 即将切换"
        show()
        track.title = "测试者 - 样例+一"
        show()
        wait(0.85)
        let urls = LyricsStub.urls
        precondition(urls.count == 1 && store.lyricsStatus == .synced)
        let items = URLComponents(url: urls[0], resolvingAgainstBaseURL: false)!.queryItems!
        precondition(items.map(\.value) == ["样例+一", "测试者"])
        precondition(urls[0].absoluteString.contains("%2B"))
        precondition(player.displayedText == "样例+一" && player.displayedArtist == "测试者")
        precondition(player.displayedLyric == "标记二")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 30),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView!.addSubview(player.contentView!)
        defer { player.contentView?.removeFromSuperview() }
        precondition(player.lyricSize == 14 && !player.isLyricScrolling)
        precondition(player.progressAnimating && player.progressHue == nil)
        Settings.artworkColors = true
        track.artwork = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            NSColor.green.setFill()
            rect.fill()
            return true
        }
        show()
        precondition(abs((player.progressHue ?? -1) - 1.0 / 3) < 0.05)
        Settings.artworkColors = false
        player.applyLayout()
        precondition(player.progressHue == nil)
        Settings.artworkColors = true
        track.artwork = nil
        track.elapsedTime = 21
        track.timestamp = Date()
        show()
        precondition(player.displayedLyric == "这句测试文字完整显示")
        let text = player.displayedLyric as NSString
        func lineWidth(_ size: CGFloat) -> CGFloat {
            text.size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: .semibold)]).width
        }
        var size: CGFloat = 10
        var available: CGFloat = 0
        for width in 188...Settings.musicWidthLimit {
            Settings.nowPlayingWidgetWidth = width
            player.applyLayout()
            precondition(player.lyricSize >= size && player.lyricSize <= 14)
            precondition(player.lyricArea.width >= available && player.lyricArea.height == 30)
            precondition(player.lyricArea.minX >= player.songArea.maxX + 8)
            precondition(player.lyricArea.maxX == CGFloat(width - 84))
            let view = player.contentView!
            precondition(player.progressArea == view.bounds)
            let controls = view.subviews.compactMap { $0 as? WidgetButton }.dropFirst()
            precondition(controls.count == 3 && controls.first!.frame.minX == player.lyricArea.maxX)
            precondition(controls.last!.frame.maxX == player.progressArea.maxX)
            for control in controls {
                precondition(view.hitTest(NSPoint(x: control.frame.midX, y: control.frame.midY)) === control)
            }
            size = player.lyricSize
            available = player.lyricArea.width
            if lineWidth(10) <= available + 0.5 {
                precondition(!player.isLyricScrolling && lineWidth(size) <= available + 0.5)
                precondition(size == 14 || lineWidth(size + 0.5) > available + 0.5)
            } else {
                precondition(size == 10 && player.isLyricScrolling,
                             "\(player.lyricDiagnostics) required=\(lineWidth(10)) attached=\(player.contentView?.window === window)")
            }
        }
        Settings.nowPlayingWidgetWidth = 278
        player.applyLayout()
        precondition(player.lyricSize > 10 && player.lyricSize < 14 && !player.isLyricScrolling)
        Settings.nowPlayingWidgetWidth = 243
        player.applyLayout()
        precondition(player.isLyricScrolling)
        let viewport = player.contentView!
        for width: CGFloat in [188, 340, 0] {
            viewport.removeFromSuperview()
            viewport.setFrameSize(NSSize(width: width, height: 30))
            window.contentView!.addSubview(viewport)
            viewport.needsLayout = true
            viewport.layoutSubtreeIfNeeded()
            precondition(player.lyricArea.minX > player.songArea.maxX)
            precondition(player.lyricArea.maxX == (width == 0 ? 243 : width) - 84)
            precondition(player.progressArea == viewport.bounds)
            precondition(player.isLyricScrolling == (width != 340))
        }
        track.playing = false
        show()
        precondition(!player.isLyricScrolling && !player.progressAnimating)
        track.elapsedTime = 45
        show()
        precondition(player.displayedLyric == "♪" && player.effectiveWidth == 243 && !player.lyricArea.isEmpty)
        track.elapsedTime = 0
        show()
        precondition(player.displayedLyric == "标记一" && player.lyricSize == 14)
        track.bundleIdentifier = "test.second.player"
        track.title = "样例+一"
        track.artist = "测试者"
        track.elapsedTime = 12
        show()
        wait(0.75)
        precondition(player.displayedLyric == "标记三")
        track.hasProgress = false
        track.playing = true
        show()
        precondition(store.lyricsStatus == .noProgress && player.displayedLyric.isEmpty)
        precondition(!player.progressAnimating && player.lyricArea.isEmpty)
        precondition(player.effectiveWidth == 243)
        precondition(player.songArea.maxX == player.progressArea.width - 84 - 3)
        track.playing = false
        Settings.showLyrics = false
        show()
        precondition(store.lyricsStatus == .waiting && player.displayedText == "样例+一 · 测试者")
        Settings.showLyrics = true
        track.hasProgress = true
        var widths: [Int] = []
        var frames: [Int] = []
        player.onWidthFrame = { [weak player] in
            if let player { frames.append(player.effectiveWidth) }
        }
        player.onWidthChanged = { [weak player] in
            if let player { widths.append(player.effectiveWidth) }
        }
        track.title = "Test - Sample"
        track.artist = ""
        show()
        precondition(store.lyricsStatus == .searching && player.effectiveWidth == 243)
        wait(1.3)
        precondition(store.lyricsStatus == .missing && player.lyricArea.isEmpty)
        let compact = player.effectiveWidth
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            precondition(frames.count > 2 && frames == frames.sorted(by: >) && frames.last == 200)
        }
        frames.removeAll()
        precondition(compact == 200 && widths == [compact] && Settings.nowPlayingWidgetWidth == 243)
        precondition(player.songArea.width == 84)
        precondition(player.contentView!.frame.width == CGFloat(compact) && player.progressArea.width == CGFloat(compact))
        precondition(Settings.dockViewportWidth(musicWidth: compact) == Settings.dockViewportWidth + 243 - compact)
        Settings.nowPlayingWidgetWidth = 188
        player.applyLayout()
        precondition(player.effectiveWidth == 188)
        Settings.nowPlayingWidgetWidth = 243
        player.applyLayout()
        show()
        precondition(widths == [compact])
        Settings.adaptiveLyricsWidth = false
        player.applyLayout()
        precondition(player.effectiveWidth == 243 && player.songArea.width > 68 && player.lyricArea.isEmpty)
        Settings.adaptiveLyricsWidth = true
        Settings.compactMusicWidth = 230
        player.applyLayout()
        precondition(player.effectiveWidth == 230 && Settings.nowPlayingWidgetWidth == 243)
        Settings.compactMusicWidth = 200
        player.applyLayout()
        precondition(player.effectiveWidth == compact)
        // 从无歌词切到另一首无歌词，空事件、缺少进度和匹配中均不展开。
        store.onTrackChanged?(nil)
        precondition(player.effectiveWidth == compact)
        track.title = "Other song with a longer title"
        track.artist = "Test"
        track.hasProgress = false
        show()
        precondition(store.lyricsStatus == .noProgress && player.effectiveWidth == compact)
        track.hasProgress = true
        show()
        precondition(store.lyricsStatus == .searching && player.effectiveWidth == compact)
        wait(0.7)
        precondition(store.lyricsStatus == .missing && widths == [compact])
        precondition(!LyricsStub.urls.contains { $0.host == "music.163.com" })
        Settings.neteaseLyrics = true
        track.title = "Test - Sample"
        track.artist = ""
        show()
        precondition(store.lyricsStatus == .searching && player.effectiveWidth == compact)
        wait(1.3)
        precondition(player.displayedLyric == "备用标记")
        precondition(store.lyricSource == "网易云音乐" && store.backupStatus == "使用中")
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            precondition(frames.count > 2 && frames == frames.sorted() && frames.last == 243)
        }
        precondition(widths == [compact, 243] && player.lyricArea.minX > player.songArea.maxX)
        precondition(player.displayedText == "Sample" && player.displayedArtist == "Test")
        Settings.neteaseLyrics = false
        // 在线无匹配时等酷狗的首句，过渡期保持宽度。换歌要取消未完成的收窄。
        track.bundleIdentifier = "com.kugou.kgyouth"
        track.album = "测试专辑"
        track.title = "Player"
        track.artist = "Test"
        track.elapsedTime = 18.9
        show()
        wait(0.7)
        precondition(store.lyricsStatus == .missing && player.effectiveWidth == 243)
        track.playerLyric = "播放器标记"
        show()
        wait(1.0)
        precondition(player.displayedLyric == "播放器标记" && widths == [compact, 243])
        track.playerLyric = nil
        show()
        precondition(player.effectiveWidth == 243)
        track.title = "Another"
        show()
        wait(0.7)
        precondition(store.lyricsStatus == .missing && player.effectiveWidth == 243)
        track.bundleIdentifier = "test.second.player"
        track.album = ""
        track.title = "样例+一"
        track.artist = "测试者"
        show()
        wait(1.0)
        precondition(store.lyricsStatus == .synced && widths == [compact, 243])
        track.bundleIdentifier = "com.kugou.kgyouth"
        track.album = "测试专辑"
        track.title = "No lyrics"
        track.artist = "Test"
        track.elapsedTime = 19.3
        show()
        wait(0.65)
        precondition(store.lyricsStatus == .missing && player.effectiveWidth == 243)
        let deadline = Date().addingTimeInterval(1.5)
        while widths.count < 3 && Date() < deadline { wait(0.03) }
        precondition(player.effectiveWidth == compact && widths == [compact, 243, compact])
        track.bundleIdentifier = "test.second.player"
        track.album = ""
        track.title = "Offline"
        track.artist = "Test"
        show()
        wait(0.85)
        precondition(store.lyricsStatus == .unavailable && player.effectiveWidth == compact)
        precondition(player.displayedLyric.isEmpty && player.lyricArea.isEmpty)
        Settings.showLyrics = false
        player.stop()
        let song = LyricsSource.Song(title: "示例", artist: "", duration: 158)
        let entries = ["甲", "乙"].map {
            LyricsLookup.Record(trackName: "示例", artistName: $0, duration: 158, syncedLyrics: "[00:00]标记")
        }
        precondition(LyricsLookup.bestMatch(song, in: entries) == nil)
        precondition(!LyricsLookup.canSearch(.init(title: "file:///private/local", artist: "demo")))
    }
}

private extension WidgetChecks {
    static func checkTitleMemory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory); Settings.showLyrics = false }
        Settings.showLyrics = true
        let disk = LyricsCache(directory: directory)
        func fresh() -> NowPlayingStore { NowPlayingStore(titleMemory: KugouTitleMemory(cache: disk)) }
        func event(_ store: NowPlayingStore, _ title: String, album: String = "专辑", duration: Double = 197.151) {
            store.consume(line: #"{"payload":{"bundleIdentifier":"com.kugou.kgyouth","title":"\#(title)","artist":"测试者","album":"\#(album)","contentItemIdentifier":"随机","duration":\#(duration),"elapsedTime":45,"playing":true}}"#)
        }
        let original = fresh()
        event(original, "测试曲名 - 测试者")
        event(original, "实时标记一")
        let afterRestart = fresh()
        event(afterRestart, "实时标记二")
        precondition(afterRestart.track?.song.title == "测试曲名" && afterRestart.track?.playerLyric == "实时标记二")
        event(afterRestart, "实时标记三")
        precondition(afterRestart.track?.song.title == "测试曲名" && afterRestart.track?.playerLyric == "实时标记三")
        let other = fresh()
        event(other, "未知标记", album: "新专辑")
        precondition(other.track?.song.title == "")
        let alternate = fresh()
        event(alternate, "未知标记", duration: 197.192)
        precondition(alternate.track?.song.title == "")
        event(afterRestart, "冲突曲名 - 测试者")
        precondition(afterRestart.track?.song.title == "冲突曲名")
        let ambiguous = fresh()
        event(ambiguous, "重复标记")
        precondition(ambiguous.track?.song.title == "" && ambiguous.track?.playerLyric == "重复标记")

        // 现场桌面模式只给组合标题，切到全屏并重启后才有专辑信息。
        let desktop = fresh()
        desktop.consume(line: #"{"payload":{"bundleIdentifier":"com.kugou.kgyouth","title":"测试者 - 桌面测试曲","duration":295.385009765625,"elapsedTime":10,"playing":true}}"#)
        let fullscreen = fresh()
        event(fullscreen, "全屏标记", duration: 295.385)
        precondition(fullscreen.track?.song.title == "桌面测试曲" && fullscreen.track?.playerLyric == "全屏标记")
        event(fullscreen, "桌面测试曲 - 测试者", duration: 295.385)
        let wrongAlbum = fresh()
        event(wrongAlbum, "未知标记", album: "新专辑", duration: 295.385)
        precondition(wrongAlbum.track?.song.title == "")
    }

    static func checkLyricsPersistence() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LyricsStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let disk = LyricsCache(directory: folder)
        let song = LyricsSource.Song(title: "RecoverOnce", artist: "Test", duration: 200)
        let originalCount = LyricsStub.urls.count
        var done = false
        Task { @MainActor in
            let lookup = LyricsLookup(session: session, disk: disk, retryDelays: [.milliseconds(60)], local: { _ in nil })
            // 主源短暂断网，备用源无匹配。只重试主源，不应缓存成无歌词。
            let result = try! await lookup.lyrics(for: song, allowNetease: true)
            precondition(result?.lines.last?.text == "第二个标记")
            let calls = LyricsStub.urls.dropFirst(originalCount)
            precondition(calls.map(\.host) == ["lrclib.net", "music.163.com", "lrclib.net"])
            let restarted = LyricsLookup(session: session, disk: LyricsCache(directory: folder), local: { _ in nil })
            let hit = try! await restarted.lyrics(for: song)
            precondition(hit?.position(at: 6).text == "第二个标记" && LyricsStub.urls.count == originalCount + 3)
            let manual = LyricsLookup(session: session, disk: disk, local: { _ in TimedLyrics("[00:00]手选文件") })
            let priority = try! await manual.lyrics(for: song)
            precondition(priority?.lines.first?.text == "手选文件")
            let version = LyricsSource.Song(title: song.title, artist: "Test", duration: 210)
            precondition(disk.lyrics(for: version, allowNetease: true) == nil)
            let file = try! FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first!
            try! FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: file.path)
            precondition(disk.lyrics(for: song, allowNetease: true) == nil)
            try! Data("bad JSON".utf8).write(to: file)
            precondition(disk.lyrics(for: song, allowNetease: true) == nil)
            disk.save(result!, for: version, netease: true)
            precondition(disk.lyrics(for: version, allowNetease: false) == nil)
            precondition(disk.lyrics(for: version, allowNetease: true)?.lines.count == 2)
            let beforeOffline = LyricsStub.urls.count
            let offline = LyricsSource.Song(title: "OfflineRetry", artist: "Test")
            let disconnected = LyricsLookup(session: session, retryDelays: [.milliseconds(20), .milliseconds(30)], local: { _ in nil })
            do {
                _ = try await disconnected.lyrics(for: offline)
                preconditionFailure("持续断网不能视作无匹配")
            } catch { precondition(error is URLError && LyricsStub.urls.count == beforeOffline + 3) }
            let missing = try! await disconnected.lyrics(for: .init(title: "Absent", artist: "Test"))
            precondition(missing == nil && LyricsStub.urls.count == beforeOffline + 4)
            done = true
        }
        let deadline = Date().addingTimeInterval(6)
        while !done && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.04)) }
        precondition(done)

        // 切歌必须取消退避中的重试，等待期间不能收窄。
        let before = LyricsStub.urls.count
        Settings.showLyrics = true
        Settings.showNowPlaying = false
        let store = NowPlayingStore()
        let lookup = LyricsLookup(session: session, disk: disk, retryDelays: [.milliseconds(550)], local: { _ in nil })
        let player = NowPlayingWidget(store: store, lookup: lookup, send: { _ in })
        player.start()
        Settings.showNowPlaying = true
        Settings.nowPlayingWidgetWidth = 340
        defer { player.stop(); Settings.showLyrics = false }
        store.onTrackChanged?(.init(title: "OfflineCancel", artist: "Test", duration: 200))
        RunLoop.main.run(until: Date().addingTimeInterval(0.7))
        precondition(store.lyricsStatus == .searching && player.effectiveWidth == 340)
        store.onTrackChanged?(.init(title: "下一首", artist: "测试者", hasProgress: false))
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        precondition(store.lyricsStatus == .noProgress && player.effectiveWidth == 340 && LyricsStub.urls.count == before + 1)
    }

    static func checkCalibration() {
        let lines = TimedLyrics("[00:10]测试标记甲\n[00:20]测试标记乙 / Test\n[00:20.60]测试标记丙\n[00:31]再次重复\n[00:33]再次重复\n[00:40]测试标记丁")
        var calibration = LyricCalibration()
        calibration.observe("測試，標記甲", at: 9, in: lines)
        calibration.observe("测试标记甲", at: 9, in: lines)
        calibration.observe("再次重复", at: 32, in: lines)
        calibration.observe("测试标记丁", at: 46, in: lines)
        precondition(calibration.delay == 0)
        calibration.observe("测试标记乙", at: 19.1, in: lines)
        precondition(abs(calibration.delay + 0.95) < 0.01)
        calibration.observe("测试标记丁", at: 42, in: lines)
        precondition(abs(calibration.delay + 0.95) < 0.01)

        Settings.showNowPlaying = false
        Settings.showLyrics = true
        let store = NowPlayingStore()
        let player = NowPlayingWidget(store: store, lookup: LyricsLookup(local: { _ in lines }), send: { _ in })
        player.start()
        Settings.showNowPlaying = true
        defer { Settings.showLyrics = false; player.stop() }
        var track = NowPlayingStore.Track(title: "示例", artist: "测试者", playing: true,
                                          bundleIdentifier: "com.kugou.kgyouth", duration: 100)
        func show(_ elapsed: Double, _ text: String?) {
            track.elapsedTime = elapsed
            track.timestamp = Date()
            track.playerLyric = text
            store.onTrackChanged?(track)
        }
        show(0, nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        // 第二句比两次测量的中值早 50 ms，不应在边界闪回双语行。
        show(11.3, "测试标记甲")
        show(21.2, "测试标记乙")
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        precondition(player.displayedLyric == "测试标记乙")
        RunLoop.main.run(until: Date().addingTimeInterval(0.65))
        precondition(player.displayedLyric == "测试标记丙" && store.lyricsStatus == .synced)
        track.title = "另一首"
        show(20.8, nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        precondition(player.displayedLyric == "测试标记丙")
    }
}

private extension WidgetChecks {
    static func checkLyricsPanel() throws {
        let dock = LumaRowController()
        let panel = SettingsPanelController(dock: dock)
        Settings.showNowPlaying = true
        Settings.showLyrics = true
        Settings.nowPlayingWidgetWidth = 340
        let win = panel.prepareWindow(section: "lyrics")
        defer { Settings.showLyrics = false; Settings.compactMusicWidth = 200 }
        let root = win.contentView!
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func layout() {
            root.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            root.layoutSubtreeIfNeeded()
        }
        layout()
        let tabs = descendants(root).compactMap { $0 as? NSTabView }.first!
        precondition(tabs.selectedTabViewItem?.identifier as? String == "lyrics")
        let page = tabs.selectedTabViewItem!.view!
        let views = descendants(page)
        let switches = views.compactMap { $0 as? NSSwitch }
        let slider = views.compactMap { $0 as? NSSlider }.first!
        let buttons = views.compactMap { $0 as? NSButton }
        precondition(switches.count == 6 && slider.isEnabled && slider.doubleValue == 200)
        for size in [win.frame.size, win.minSize] {
            win.setContentSize(size)
            layout()
            if ProcessInfo.processInfo.environment["LUMAROW_PANEL_PREVIEW"] == "1" {
                let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds)!
                root.cacheDisplay(in: root.bounds, to: bitmap)
                let data = bitmap.representation(using: .png, properties: [:])!
                try data.write(to: URL(fileURLWithPath: "build/lyrics-panel-\(Int(size.width)).png"))
            }
            for item in views where item is NSControl {
                let frame = item.convert(item.bounds, to: page)
                precondition(!frame.isEmpty && page.bounds.insetBy(dx: -1, dy: -1).contains(frame), "\(item) \(frame) outside \(page.bounds)")
            }
        }
        func toggle(_ tag: Int) {
            let control = switches.first { $0.tag == tag }!
            control.state = control.state == .on ? .off : .on
            control.sendAction(control.action, to: control.target)
        }
        func click(_ title: String) {
            let control = buttons.first { $0.title == title }!
            precondition(control.isEnabled)
            control.sendAction(control.action, to: control.target)
        }
        slider.doubleValue = 214
        slider.sendAction(slider.action, to: slider.target)
        precondition(Settings.compactMusicWidth == 214)
        toggle(14)
        precondition(!slider.isEnabled)
        toggle(14)
        click("+")
        precondition(Settings.lyricOffsetSteps == 1)
        click("−")
        click("−")
        precondition(Settings.lyricOffsetSteps == -1)
        click("重置")
        precondition(Settings.lyricOffsetSteps == 0)
        for tag in [15, 16, 17] { toggle(tag) }
        precondition(!Settings.autoCalibrateLyrics && !Settings.animateLyrics && !Settings.gamePowerSaving)
        for tag in [15, 16, 17] { toggle(tag) }
        toggle(8)
        precondition(!slider.isEnabled && !switches.first { $0.tag == 15 }!.isEnabled)
        precondition(switches.first { $0.tag == 17 }!.isEnabled)
        toggle(8)
        precondition(slider.isEnabled && slider.doubleValue == 214)
    }
}

private extension WidgetChecks {
    static func checkMotionAndTiming() {
        let screen = CGRect(x: -1440, y: 0, width: 1440, height: 900)
        precondition(FullScreenPlayback.coversScreen(screen, screen: screen))
        precondition(!FullScreenPlayback.coversScreen(screen.insetBy(dx: 0, dy: 24), screen: screen))
        precondition(!FullScreenPlayback.coversScreen(screen.offsetBy(dx: 1440, dy: 0), screen: screen))
        Settings.showNowPlaying = false
        Settings.showLyrics = true
        let value = "超长测试文本用于验证滚动速度与剩余时间无关的刷新频率"
        let local = TimedLyrics("[00:02]\(value)\n[00:07]时间测试乙\n[00:25]时间测试丙\n[00:28]\n[00:35]时间测试丁")
        let store = NowPlayingStore()
        let player = NowPlayingWidget(store: store, lookup: LyricsLookup(local: { _ in local }), send: { _ in })
        player.start()
        Settings.showNowPlaying = true
        Settings.nowPlayingWidgetWidth = 225
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 30),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView!.addSubview(player.contentView!)
        defer {
            Settings.showLyrics = false
            Settings.lyricOffsetSteps = 0
            Settings.animateLyrics = true
            Settings.gamePowerSaving = true
            Settings.nowPlayingWidgetWidth = 340
            player.contentView?.removeFromSuperview()
            player.stop()
        }
        var track = NowPlayingStore.Track(title: "示例", artist: "测试者", playing: true,
                                          bundleIdentifier: "com.kugou.kgyouth", duration: 40)
        func show(_ elapsed: Double, playing: Bool = true, live: String? = nil) {
            track.timestamp = Date()
            track.elapsedTime = elapsed
            track.playing = playing
            track.playerLyric = live
            store.onTrackChanged?(track)
        }
        func wait(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        let motion = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        show(0)
        wait(0.15)
        precondition(player.displayedLyric == "♪" && player.noteAnimating == motion, player.lyricDiagnostics)
        precondition(store.lyricSource == "本地 LRC" && store.backupStatus == "使用中")
        player.setPresentation(visible: true, fullScreen: true)
        precondition(player.backgroundFPS == 12 && player.progressAnimating)
        Settings.gamePowerSaving = false
        player.setPresentation(visible: true, fullScreen: true)
        precondition(player.backgroundFPS == 30)
        Settings.gamePowerSaving = true
        player.setPresentation(visible: true, fullScreen: true)
        show(5)
        precondition(player.lyricFading == motion)
        wait(0.18)
        precondition(player.displayedLyric == value && player.isLyricScrolling && player.lyricScrollOffset > 0)
        show(5.2, playing: false)
        let paused = player.lyricScrollOffset
        wait(0.12)
        precondition(player.lyricScrollOffset == paused && !player.progressAnimating && !player.isLyricScrolling)
        show(5.3)
        player.setPresentation(visible: false, fullScreen: true)
        precondition(!player.progressAnimating && !player.isLyricScrolling && !player.noteAnimating)
        wait(0.12)
        precondition(player.lyricScrollOffset == paused)
        player.setPresentation(visible: true, fullScreen: true)
        show(5.7)
        wait(1.2)
        precondition(!player.isLyricScrolling && player.lyricScrollOffset > paused && player.backgroundFPS == 12)
        wait(0.22)
        precondition(player.displayedLyric == "时间测试乙")
        show(13.8)
        wait(0.35)
        precondition(player.displayedLyric == "♪" && player.noteAnimating == motion)
        Settings.animateLyrics = false
        player.applyLayout()
        precondition(!player.noteAnimating)
        Settings.animateLyrics = true
        show(24.8)
        wait(0.35)
        precondition(player.displayedLyric == "时间测试丙" && !player.noteAnimating)
        show(29)
        precondition(player.displayedLyric == "♪" && player.noteAnimating == motion)
        player.setPresentation(visible: false, fullScreen: false)
        precondition(!player.noteAnimating)
        player.setPresentation(visible: true, fullScreen: false)
        precondition(player.backgroundFPS == 30 && player.noteAnimating == motion)
        show(6.8, playing: false, live: "实时测试")
        precondition(store.lyricSource == "酷狗实时歌词" && store.backupStatus == "已就绪 · 本地 LRC")
        Settings.lyricOffsetSteps = 3
        player.applyLayout()
        precondition(player.displayedLyric == "时间测试乙" && store.lyricsStatus == .synced)
        show(7.2, playing: false)
        Settings.lyricOffsetSteps = -3
        player.applyLayout()
        precondition(player.displayedLyric == value)
        Settings.lyricOffsetSteps = 0
        player.applyLayout()
        precondition(player.displayedLyric == "时间测试乙")
    }
}
