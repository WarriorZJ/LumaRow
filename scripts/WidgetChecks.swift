import AppKit

@main
enum WidgetChecks {
    static func main() throws {
        try checkQuota()
        try checkLyrics()
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Settings.registerDefaults()
        checkMenuBarVisibility()
        Settings.showLyrics = false
        Settings.neteaseLyrics = false
        Settings.showQuotaWidgets = true
        Settings.showNowPlaying = true
        Settings.updateMeasuredContentWidth(685)
        Settings.quotaWidgetWidth = 220
        checkBrowserPolicy()
        checkPlaybackEvents()
        checkPlaybackLight()
        checkPlayer()
        checkAutomaticLyrics()
        checkResize()
        print("PASS: Dock and menu bar visibility, browser Touch Bar policy, playback light, quota cache, Kugou metadata, lyrics, progress, artwork colors, buttons and layout")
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
        Self.lock.unlock()
        var samples = #"[{"trackName":"样例+一","artistName":"测试者","duration":20,"syncedLyrics":"[00:00]同歌名但时长不同"},{"trackName":"样例+一","artistName":"测试者","duration":200,"syncedLyrics":"[00:00]标记一\n[00:01]标记二\n[00:10]标记三\n[00:20]这句测试文字完整显示"}]"#
        if url.path == "/api/search/get/web" {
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
        let lookup = LyricsLookup(session: URLSession(configuration: config), local: { _ in nil })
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
        track.playing = false
        show()
        precondition(!player.isLyricScrolling && !player.progressAnimating)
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
        precondition(player.songArea.maxX == player.progressArea.width - 84 - 3)
        track.playing = false
        Settings.showLyrics = false
        show()
        precondition(store.lyricsStatus == .waiting && player.displayedText == "样例+一 · 测试者")
        Settings.showLyrics = true
        track.hasProgress = true
        track.title = "Test - Sample"
        track.artist = ""
        show()
        wait(1.0)
        precondition(store.lyricsStatus == .missing && player.lyricArea.isEmpty && player.songArea.width > 68)
        precondition(!LyricsStub.urls.contains { $0.host == "music.163.com" })
        Settings.neteaseLyrics = true
        show()
        wait(1.0)
        precondition(player.displayedLyric == "备用标记")
        precondition(player.displayedText == "Sample" && player.displayedArtist == "Test")
        Settings.neteaseLyrics = false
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
