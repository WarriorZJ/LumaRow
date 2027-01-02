import AppKit

/// 封面和歌名也可切换播放。窄布局优先保留三个独立按键。
final class NowPlayingWidget: NSObject, TouchBarWidget {
    private let store: NowPlayingStore
    private let playbackLight: PlaybackLight?
    private let itemID = NSTouchBarItem.Identifier("io.lumarow.mac.widget.nowplaying")

    private let viewport = FixedWidthTouchBarView()
    private let coverView = CoverView()
    private let titleLabel = MarqueeLabel()
    private let artistLabel = MarqueeLabel()
    private let lyricLabel = MarqueeLabel()
    private let infoButton = WidgetButton()
    private let previousButton = WidgetButton()
    private let playButton = WidgetButton()
    private let nextButton = WidgetButton()
    /// 光墙进度背景（A 方案）：进度经过时点亮光柱并驻留辉光
    private let lightWall = LightWallView()
    private var currentTrack: NowPlayingStore.Track?
    private var currentSong: LyricsSource.Song?
    private var lyrics: TimedLyrics?
    private var lineTimer: Timer?
    private var playerLinePosition: TimeInterval?
    private var matchedLineStart: TimeInterval?
    private var calibration = LyricCalibration()
    private var lineRevision = 0
    private let lookup: LyricsLookup
    private var lookupTask: Task<Void, Never>?
    private var requestedSong: LyricsSource.Song?
    private var useFallback = false
    private var lookupStatus: NowPlayingStore.LyricsStatus = .waiting
    private var hasPlayerLyrics = false
    private var compactMusic = false
    private var showingLine = false
    private var splitLayout: Bool {
        Settings.showLyrics && isEnabled && (currentTrack?.playerLyric != nil || currentSong?.title.isEmpty == false)
    }
    private var fallbackTitle: String { currentTrack?.playing == true ? "正在播放" : "未在播放" }
    private var songColumnWidth: CGFloat = 0
    private let splitButtonWidth: CGFloat = 28
    private let coverInset: CGFloat = 29
    private let textPadding: CGFloat = 3
    var onWidthChanged: (() -> Void)?
    var onWidthFrame: (() -> Void)?
    private var widthTimer: Timer?
    private var widthTarget: Int?
    private var presented = true
    private var playIconState: Bool?
    private var lastFontWidth: CGFloat = -1
    private struct Layout: Equatable {
        let size: NSSize
        let split: Bool
        let hasLyrics: Bool
        let title: String
        let artist: String
    }
    private var lastLayout: Layout?
    private var animationsEnabled: Bool {
        presented && Settings.animateLyrics && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    var backgroundFPS: Int { lightWall.framesPerSecond }
    var noteAnimating: Bool { lyricLabel.isPulsing }
    var lyricFading: Bool { lyricLabel.isFading }
    var lyricScrollOffset: CGFloat { lyricLabel.scrollOffset }
    var effectiveWidth: Int { Int(viewport.fixedWidth) }

    private lazy var touchBarItem: NSCustomTouchBarItem = {
        let item = NSCustomTouchBarItem(identifier: itemID)
        item.view = viewport
        return item
    }()

    var id: NSTouchBarItem.Identifier { itemID }
    var isEnabled: Bool { Settings.showNowPlaying }
    var contentView: NSView? { viewport }
    var displayedText: String { titleLabel.text }
    var displayedArtist: String { artistLabel.text }
    var displayedLyric: String { lyricLabel.text }
    var lyricSize: CGFloat { lyricLabel.font.pointSize }
    var lyricArea: NSRect { lyricLabel.frame }
    var progressArea: NSRect { lightWall.frame }
    var progressAnimating: Bool { lightWall.isAnimating }
    var progressHue: CGFloat? { lightWall.artworkHue }
    var songArea: NSRect { titleLabel.frame }
    var isLyricScrolling: Bool { lyricLabel.isScrolling }
    var lyricDiagnostics: String {
        "lyrics status=\(store.lyricsStatus.rawValue) lines=\(lyrics?.lines.count ?? 0) revision=\(lineRevision) showing=\(showingLine) left=\(Int(titleLabel.frame.width)) right=\(Int(lyricLabel.frame.width)) font=\(lyricSize) scrolling=\(isLyricScrolling) keepLit=\(playbackLight?.active == true) fps=\(progressAnimating ? backgroundFPS : 0) note=\(noteAnimating) delayMs=\(Int((calibration.delay * 1000).rounded()))"
    }

    init(store: NowPlayingStore = .shared, lookup: LyricsLookup = .shared,
         playbackLight: PlaybackLight? = nil,
         send: ((NowPlayingStore.Action) -> Void)? = nil) {
        self.playbackLight = playbackLight
        self.lookup = lookup
        self.store = store
        super.init()
        configureViews(send: send ?? store.send)
    }

    func start() {
        store.onTrackChanged = { [weak self] track in
            self?.update(track: track)
        }
        if isEnabled && Settings.enabled {
            store.start()
        }
        update(track: store.track)
    }

    func stop() {
        cancelWidthAnimation()
        playbackLight?.stop()
        lookupTask?.cancel()
        requestedSong = nil
        compactMusic = false
        hasPlayerLyrics = false
        lyrics = nil
        lineTimer?.invalidate()
        store.stop()
    }

    func reload() {
        // 开关切换时同步 stream 进程生命周期：关掉就停 perl，开着则保活
        if isEnabled && Settings.enabled {
            store.start()
        } else {
            store.stop()
        }
        updateLight()
        refreshLyrics()
        applyLayout()
    }

    func applyLayout() {
        cancelWidthAnimation()
        if !Settings.autoCalibrateLyrics {
            calibration = LyricCalibration()
            matchedLineStart = nil
        }
        rebuild()
    }

    func makeItem() -> NSTouchBarItem {
        rebuild()
        return touchBarItem
    }

    private func configureViews(send: @escaping (NowPlayingStore.Action) -> Void) {
        viewport.wantsLayer = true
        viewport.layer?.cornerRadius = 7
        viewport.layer?.masksToBounds = true
        viewport.layer?.backgroundColor = NSColor(hue: 0.57, saturation: 0.68, brightness: 0.13, alpha: 1).cgColor
        // 切换全屏空间时系统可重新挂载同一个 item，按实际视口恢复两栏和字号。
        viewport.onLayout = { [weak self] in
            guard let self else { return }
            let previous = self.lyricArea.width
            self.layoutSubviews()
            if previous != self.lyricArea.width { self.syncLine() }
        }
        titleLabel.font = .systemFont(ofSize: 10, weight: .medium)
        titleLabel.textColor = .white
        viewport.addSubview(lightWall)
        viewport.addSubview(coverView)
        viewport.addSubview(titleLabel)
        artistLabel.textColor = NSColor.white.withAlphaComponent(0.74)
        viewport.addSubview(artistLabel)
        lyricLabel.wantsLayer = true
        lyricLabel.centersText = true
        viewport.addSubview(lyricLabel)
        for button in [infoButton, previousButton, playButton, nextButton] {
            viewport.addSubview(button)
        }
        infoButton.isTransparent = true
        infoButton.setAccessibilityLabel("切换播放或暂停")
        previousButton.image = tintedSymbol(named: "backward.end.fill", pointSize: 12, color: .white)
        previousButton.setAccessibilityLabel("上一首")
        nextButton.image = tintedSymbol(named: "forward.end.fill", pointSize: 12, color: .white)
        nextButton.setAccessibilityLabel("下一首")
        infoButton.onTap = { send(.toggle) }
        playButton.onTap = infoButton.onTap
        previousButton.onTap = { send(.previous) }
        nextButton.onTap = { send(.next) }
        rebuild()
    }

    private var desiredWidth: Int {
        let width = Settings.nowPlayingWidgetWidth
        if Settings.showLyrics, isEnabled, Settings.adaptiveLyricsWidth, compactMusic {
            return min(width, Settings.compactMusicWidth)
        }
        return width
    }

    private func setWidth(_ value: Int) {
        let width = CGFloat(value)
        if viewport.fixedWidth != width || viewport.frame.isEmpty {
            viewport.fixedWidth = width
            viewport.setFrameSize(viewport.intrinsicContentSize)
            viewport.invalidateIntrinsicContentSize()
        }
    }

    private func layoutSubviews() {
        let width = viewport.bounds.width
        let split = splitLayout
        let showLine = split && (lyrics != nil || currentTrack?.playerLyric != nil)
        let song = currentSong
        let layout = Layout(size: viewport.bounds.size, split: split, hasLyrics: showLine,
                            title: song.flatMap { $0.title.isEmpty ? nil : $0.title } ?? fallbackTitle, artist: song?.artist ?? "")
        guard layout != lastLayout else { return }
        if lastLayout?.split != split || lastLayout?.title != layout.title || lastLayout?.artist != layout.artist {
            titleLabel.font = .systemFont(ofSize: split ? 11 : 10, weight: split ? .semibold : .medium)
            artistLabel.font = .systemFont(ofSize: 10, weight: .regular)
            let titleWidth = (layout.title as NSString).size(withAttributes: [.font: titleLabel.font]).width
            let artistWidth = (layout.artist as NSString).size(withAttributes: [.font: artistLabel.font]).width
            songColumnWidth = min(68, ceil(max(32, titleWidth, artistWidth)) + 1)
        }
        lastLayout = layout
        let buttonWidth: CGFloat = split ? splitButtonWidth : (width >= 170 ? 32 : 28)
        let infoWidth = max(0, width - 3 * buttonWidth)
        // 逐步给封面留位置，避免调宽时歌词区突然变窄。
        let extraWidth = max(0, width - CGFloat(Settings.lyricWidgetWidthRange.lowerBound))
        let textX = showLine ? min(coverInset, 4 + floor(extraWidth * 0.45)) : coverInset
        let coverSize = floor(textX - 9)
        let showCover = coverSize >= 12
        let showTitle = split || infoWidth >= 62
        let showArtist = split && !layout.artist.isEmpty
        let available = max(0, infoWidth - textX - textPadding)
        let leftWidth = showLine ? min(songColumnWidth, floor(available * 0.36)) : available
        let lyricX = textX + leftWidth + 8
        coverView.isHidden = !showCover
        if showCover {
            coverView.frame = NSRect(x: showTitle ? 5 : floor((infoWidth - coverSize) / 2),
                                     y: (30 - coverSize) / 2, width: coverSize, height: coverSize)
        }
        titleLabel.isHidden = !showTitle
        artistLabel.isHidden = !showArtist
        lyricLabel.isHidden = !showLine
        func place(_ view: NSView, _ frame: NSRect) {
            if view.frame != frame { view.frame = frame }
        }
        place(titleLabel, NSRect(x: textX, y: showArtist ? 14 : 8, width: leftWidth, height: 14))
        place(artistLabel, NSRect(x: textX, y: 2, width: leftWidth, height: 12))
        place(lyricLabel, showLine
              ? NSRect(x: lyricX, y: 0, width: max(0, infoWidth - lyricX), height: viewport.fixedHeight)
              : .zero)
        infoButton.frame = NSRect(x: 0, y: 0, width: infoWidth, height: 30)
        // 进度沿整条音乐组件推进，按钮仍在上层独立响应点击。
        place(lightWall, viewport.bounds)
        for (index, button) in [previousButton, playButton, nextButton].enumerated() {
            button.frame = NSRect(x: infoWidth + CGFloat(index) * buttonWidth, y: 0,
                                  width: buttonWidth, height: 30)
        }
    }

    private func update(track: NowPlayingStore.Track?) {
        // 进度或封面更新不能把同一句旧歌词当作刚收到的新句。
        let song = track?.song
        let changed = currentSong != song || currentTrack?.bundleIdentifier != track?.bundleIdentifier
        if changed {
            hasPlayerLyrics = false
            calibration = LyricCalibration()
        }
        if changed || currentTrack?.playerLyric != track?.playerLyric {
            playerLinePosition = track?.playerLyric == nil ? nil : track?.position(at: Date())
            matchedLineStart = nil
            // 中途接入时首句可能已经停留很久，只有实际换句才可作为校时依据。
            if !changed, Settings.autoCalibrateLyrics, let track, track.playing, track.hasProgress,
               let live = track.playerLyric, let position = playerLinePosition, let lyrics {
                matchedLineStart = calibration.observe(live, at: position, in: lyrics)
            }
        }
        currentSong = song
        currentTrack = track
        updateLight()
        refreshLyrics()
        rebuildForPlayback()
    }

    private func updateLight() {
        let enabled = presented && Settings.enabled && isEnabled && Settings.keepTouchBarLit
        playbackLight?.update(enabled ? currentTrack : nil)
    }

    func setPresentation(visible: Bool, fullScreen: Bool) {
        let changed = presented != visible
        presented = visible
        lightWall.framesPerSecond = visible ? (fullScreen && Settings.gamePowerSaving ? 12 : 30) : 0
        guard changed else { return }
        if !visible, let target = widthTarget {
            cancelWidthAnimation()
            setWidth(target)
            layoutSubviews()
            onWidthFrame?()
        }
        updateLight()
        syncLine()
    }

    private func cancelWidthAnimation() {
        widthTimer?.invalidate()
        widthTimer = nil
        widthTarget = nil
    }

    private func rebuildForPlayback() {
        let from = effectiveWidth
        let to = desiredWidth
        if widthTarget != to {
            cancelWidthAnimation()
            if from != to, animationsEnabled, viewport.window != nil, !viewport.isHiddenOrHasHiddenAncestor {
                widthTarget = to
                let start = ProcessInfo.processInfo.systemUptime
                // 每帧仅更新两块视口，整条 Touch Bar 在动画结束时才重新确认尺寸。
                let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
                    guard let self else { timer.invalidate(); return }
                    let t = min(1, (ProcessInfo.processInfo.systemUptime - start) / 0.25)
                    let eased = t * t * (3 - 2 * t)
                    let width = from + Int((Double(to - from) * eased).rounded())
                    if width != self.effectiveWidth {
                        self.setWidth(width)
                        self.layoutSubviews()
                        if !self.lyricLabel.isHidden { self.syncLine() }
                        self.onWidthFrame?()
                    }
                    if t >= 1 {
                        self.cancelWidthAnimation()
                        self.onWidthChanged?()
                    }
                }
                widthTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        }
        rebuild()
        if from != effectiveWidth { onWidthChanged?() }
    }

    private func rebuild() {
        if widthTarget == nil { setWidth(desiredWidth) }
        layoutSubviews()
        let track = currentTrack
        let playing = track?.playing == true
        if playing != playIconState {
            playIconState = playing
            playButton.image = tintedSymbol(named: playing ? "pause.fill" : "play.fill", pointSize: 14, color: .white)
            playButton.setAccessibilityLabel(playing ? "暂停" : "播放")
        }
        syncLine()
        if coverView.artwork !== track?.artwork { coverView.artwork = track?.artwork }
        lightWall.apply(track)
    }

    private func refreshLyrics() {
        let active = Settings.enabled && isEnabled && Settings.showLyrics
        if currentTrack?.playerLyric != nil { hasPlayerLyrics = true }
        if !active || hasPlayerLyrics { compactMusic = false }
        let song = currentSong
        let hasTitle = song?.title.isEmpty == false
        let canSync = currentTrack?.hasProgress == true
        let wanted = active && hasTitle && canSync ? song : nil
        if wanted == nil {
            lookupStatus = active && hasTitle && !canSync ? .noProgress : .waiting
        }
        let fallback = Settings.neteaseLyrics
        guard wanted != requestedSong || fallback != useFallback else { return }
        useFallback = fallback
        lookupTask?.cancel()
        lineTimer?.invalidate()
        lyrics = nil
        calibration = LyricCalibration()
        matchedLineStart = nil
        requestedSong = wanted
        guard let wanted else { return }
        lookupStatus = .searching
        lookupTask = Task { @MainActor [weak self, lookup] in
            let found: TimedLyrics?
            let status: NowPlayingStore.LyricsStatus
            do {
                found = try await lookup.lyrics(for: wanted, allowNetease: fallback)
                status = found == nil ? .missing : .synced
            } catch {
                found = nil
                status = .unavailable
            }
            guard !Task.isCancelled, let self, self.requestedSong == wanted else { return }
            self.lyrics = found
            self.lookupStatus = status
            if status == .unavailable {
                // 网络故障无法确认这首歌是否有歌词，保留上一次确认的宽度。
                self.rebuildForPlayback()
                return
            }
            // 酷狗全屏的首句可能在前奏结束后才上报。在线匹配落空时给播放器留出时间。
            let delay = self.playerLyricGracePeriod
            if found == nil, delay > 0 {
                self.rebuildForPlayback()
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled, self.requestedSong == wanted else { return }
            }
            self.compactMusic = found == nil && !self.hasPlayerLyrics
            self.rebuildForPlayback()
        }
    }

    private var playerLyricGracePeriod: TimeInterval {
        guard !compactMusic, !hasPlayerLyrics, let track = currentTrack,
              track.bundleIdentifier == "com.kugou.kgyouth", !track.artist.isEmpty, !track.album.isEmpty else { return 0 }
        return max(0, 20 - track.position(at: Date()))
    }

    /// 按右侧实际宽度选能放下整句的最大字号。缩到歌手字号仍超宽时才滚动。
    private func lyricFont(for text: String) -> NSFont {
        let minimum = artistLabel.font.pointSize
        for size in stride(from: CGFloat(14), to: minimum, by: -0.5) {
            let font = NSFont.systemFont(ofSize: size, weight: .semibold)
            if lyricLabel.fits(text, font: font) {
                return font
            }
        }
        return .systemFont(ofSize: minimum, weight: .semibold)
    }

    private func syncLine() {
        let playing = currentTrack?.playing == true
        var title = fallbackTitle
        var singer = ""
        var lineText = ""
        var seconds: Double?
        var status = lookupStatus
        showingLine = false
        if let track = currentTrack {
            if splitLayout, let song = currentSong {
                if !song.title.isEmpty { title = song.title }
                singer = song.artist
                let manual = Double(Settings.lyricOffsetSteps) / 10
                let delay = (Settings.autoCalibrateLyrics ? calibration.delay : 0) - manual
                let elapsed = track.position(at: Date()) - delay
                let line = lyrics?.position(at: elapsed)
                // 手动偏移只对有时间轴的歌词生效。偏移为零时优先保留播放器原句。
                let playerNext = playerLinePosition.flatMap { lyrics?.position(at: $0 - delay).next }
                let sameLine = matchedLineStart != nil && matchedLineStart == line?.start
                if let live = track.playerLyric, manual == 0 || line == nil,
                   playerNext == line?.next || sameLine {
                    lineText = live
                    showingLine = true
                    status = .player
                } else if let line {
                    lineText = line.text ?? "♪"
                    showingLine = line.text != nil
                }
                var next = line?.next
                // 明示的空行立即显示音符。缺少空行标记的长间奏也安排独立切换时间。
                let start = status == .player ? playerLinePosition.map { $0 - delay } : line?.start
                let end = next ?? (track.duration - delay)
                if showingLine, track.hasProgress, let start, end - start >= 12,
                   next != nil || status == .player || (lyrics?.lines.count ?? 0) > 1 {
                    let cutoff = start + min(12, max(7, Double(lineText.count) * 0.4))
                    if elapsed >= cutoff {
                        lineText = "♪"
                        showingLine = false
                    } else if cutoff < end {
                        next = cutoff
                    }
                }
                if playing, let next {
                    seconds = max(0.02, (next - elapsed) / max(0.01, track.playbackRate))
                }
            } else if !track.title.isEmpty {
                title = track.artist.isEmpty ? track.title : "\(track.title) · \(track.artist)"
            }
        }
        scheduleLine(after: seconds)
        store.updateLyricsStatus(status, lookup: lookupStatus, source: lyrics?.source,
                                 kugou: currentTrack?.bundleIdentifier.hasPrefix("com.kugou.") == true)
        if titleLabel.text != title { titleLabel.text = title }
        if artistLabel.text != singer { artistLabel.text = singer }
        let changed = lyricLabel.text != lineText
        let motion = animationsEnabled && playing
        if !motion || lineText.isEmpty {
            lyricLabel.endFade()
        } else if changed && !lyricLabel.text.isEmpty {
            lyricLabel.beginFade(duration: min(0.16, (seconds ?? 1) / 3))
        }
        if changed || lastFontWidth != lyricLabel.bounds.width {
            lastFontWidth = lyricLabel.bounds.width
            let font = showingLine ? lyricFont(for: lineText) : NSFont.systemFont(ofSize: 14, weight: .medium)
            if lyricLabel.font != font { lyricLabel.font = font }
            lyricLabel.textColor = showingLine ? .white : NSColor.white.withAlphaComponent(0.82)
        }
        if changed {
            lyricLabel.text = lineText
            lineRevision += 1
        }
        lyricLabel.pulse = motion && !showingLine && lineText == "♪"
        lyricLabel.fitScroll(to: seconds)
        for label in [titleLabel, artistLabel, lyricLabel] { label.scrollPaused = !playing || !presented }
    }

    private func scheduleLine(after seconds: TimeInterval?) {
        guard let seconds else {
            lineTimer?.invalidate()
            lineTimer = nil
            return
        }
        let fire = Date().addingTimeInterval(seconds)
        if let timer = lineTimer, timer.isValid, abs(timer.fireDate.timeIntervalSince(fire)) < 0.01 { return }
        lineTimer?.invalidate()
        let timer = Timer(fire: fire, interval: 0, repeats: false) { [weak self] _ in
            self?.lineTimer = nil
            self?.syncLine()
        }
        lineTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

}

// MARK: - 封面

/// 圆角封面缩略图；无封面时画音符符号。
private final class CoverView: NSView {

    var artwork: NSImage? {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.07).cgColor
        allowedTouchTypes = [.direct]
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if let artwork {
            // 等比缩进填满，避免封面被拉变形
            let ratio = artwork.size.width > 0 ? artwork.size.height / artwork.size.width : 1
            let fit = bounds.insetBy(dx: 0.5, dy: 0.5)
            var drawRect = fit
            if ratio > 1 {
                drawRect.size.width = fit.height / ratio
                drawRect.origin.x += (fit.width - drawRect.width) / 2
            } else if ratio < 1 {
                drawRect.size.height = fit.width * ratio
                drawRect.origin.y += (fit.height - drawRect.height) / 2
            }
            artwork.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1)
        } else {
            guard let image = tintedSymbol(named: "music.note", pointSize: 10, color: .white) else { return }
            image.draw(
                in: bounds.insetBy(dx: 5, dy: 5),
                from: .zero,
                operation: .sourceOver,
                fraction: 0.45,
                respectFlipped: false,
                hints: [.interpolation: NSImageInterpolation.high.rawValue]
            )
        }
    }

}

// MARK: - SF Symbol 染色工具

/// SF Symbols 正确渲染：SymbolConfiguration 定尺寸 + sourceAtop 染色。
/// 直绘模板图是黑色，Touch Bar 黑底上不可见。
func tintedSymbol(named name: String, pointSize: CGFloat, color: NSColor) -> NSImage? {
    guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil),
          let configured = base.withSymbolConfiguration(.init(pointSize: pointSize, weight: .medium))
    else { return nil }
    return NSImage(size: configured.size, flipped: false) { rect in
        configured.draw(in: rect)
        NSGraphicsContext.current?.compositingOperation = .sourceAtop
        color.setFill()
        rect.fill()
        return true
    }
}

// MARK: - 光墙进度背景（A 方案）

/// 深蓝黑键帽上的竖向光柱墙：光柱高度随机、顶端亮底端渐隐；
/// 进度头部经过时点亮光柱并「留下来」驻留辉光（非前进动画），
/// 头部有一道亮束 + 顶端闪烁粒子。播放中缓慢呼吸，暂停时冻结变暗。
private final class LightWallView: NSView {
    private struct Streak {
        var x: CGFloat            // 0..1 相对宽度
        var heightFrac: CGFloat   // 0.3...1.0 随机高度
        var hue: CGFloat          // 青蓝系内偏移
        var brightness: CGFloat
        var phase: CGFloat        // 呼吸相位
        var sparklePhase: CGFloat
        var sparkleHeight: CGFloat // 闪烁粒子所在高度（相对）
    }

    private var track: NowPlayingStore.Track?
    private var playing: Bool { track?.playing == true }
    private var timer: Timer?
    private var time: CGFloat = 0
    private var streaks: [Streak] = []
    private weak var sampledCover: NSImage?
    private(set) var artworkHue: CGFloat?
    var isAnimating: Bool { timer?.isValid == true }
    var framesPerSecond = 30 {
        didSet {
            guard framesPerSecond != oldValue else { return }
            timer?.invalidate()
            timer = nil
            syncTimer()
            if framesPerSecond > 0 { needsDisplay = true }
        }
    }

    override var isFlipped: Bool { true }

    func apply(_ track: NowPlayingStore.Track?) {
        let cover = Settings.artworkColors ? track?.artwork : nil
        let changeColor = sampledCover !== cover || (cover == nil && artworkHue != nil)
        if changeColor {
            sampledCover = cover
            artworkHue = cover.flatMap(Self.dominantHue)
        }
        let redraw = changeColor || playing != (track?.playing == true) || self.track?.duration != track?.duration
            || self.track?.hasProgress != track?.hasProgress || self.track?.elapsedTime != track?.elapsedTime
        self.track = track
        syncTimer()
        if redraw && !isAnimating && framesPerSecond > 0 { needsDisplay = true }
    }

    /// 在缩略图中按色相统计，忽略透明、灰白和接近黑色的区域。
    private static func dominantHue(_ cover: NSImage) -> CGFloat? {
        let side = 12
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .medium
        cover.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        var bins = [CGFloat](repeating: 0, count: 24)
        for y in 0..<side {
            for x in 0..<side {
                guard let color = bitmap.colorAt(x: x, y: y), color.alphaComponent > 0.5,
                      color.saturationComponent > 0.18, color.brightnessComponent > 0.15 else { continue }
                let index = Int((color.hueComponent * CGFloat(bins.count)).rounded()) % bins.count
                bins[index] += color.saturationComponent * color.brightnessComponent
            }
        }
        guard let index = bins.indices.max(by: { bins[$0] < bins[$1] }), bins[index] > 0 else { return nil }
        return CGFloat(index) / CGFloat(bins.count)
    }

    private func hue(at x: CGFloat, variation: CGFloat = 0) -> CGFloat {
        let value: CGFloat
        if let artworkHue {
            value = artworkHue + 0.035 * sin(time * 0.55 + x * 4) + 0.035 * variation
        } else {
            value = x + time * 0.02 + variation * 0.12
        }
        return value - floor(value)
    }

    private func syncTimer() {
        guard framesPerSecond > 0, playing, window != nil, !isHiddenOrHasHiddenAncestor, let progress = track?.progress(at: Date()), progress < 1 else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / Double(framesPerSecond), repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.time += CGFloat(timer.timeInterval)
            self.needsDisplay = true
            if self.track?.progress(at: Date()) == 1 { self.syncTimer() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func ensureStreaks() {
        guard streaks.isEmpty else { return }
        let count = 88
        for _ in 0..<count {
            streaks.append(Streak(
                x: CGFloat.random(in: 0...1),
                heightFrac: CGFloat.random(in: 0.3...1.0),
                hue: CGFloat.random(in: 0...1),
                brightness: CGFloat.random(in: 0.65...1.0),
                phase: CGFloat.random(in: 0...(2 * .pi)),
                sparklePhase: CGFloat.random(in: 0...(2 * .pi)),
                sparkleHeight: CGFloat.random(in: 0.1...0.35)
            ))
        }
        streaks.sort { $0.x < $1.x }
    }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); syncTimer() }
    override func viewDidHide() { super.viewDidHide(); syncTimer() }
    override func viewDidUnhide() { super.viewDidUnhide(); syncTimer() }

    override func draw(_ dirtyRect: NSRect) {
        guard let p = track?.progress(at: Date()) else { return }
        ensureStreaks()
        let dim = playing ? 1.0 : 0.5

        // 已播放区域：点亮并驻留的光柱；越靠近进度头部越亮（指数渐变过渡）
        for streak in streaks {
            let dist = p - streak.x
            guard dist >= 0 else { continue }
            let nearGlow = CGFloat(exp(-Double(dist) * 7.0))   // 头部 1 → 0.25 距离后衰减到近零
            let justLit = min(max(dist / 0.015, 0), 1)          // 头部刚扫过时快速点亮
            let linger = 0.80 + 0.20 * sin(time * 0.9 + streak.phase)
            let baseAlpha = (0.18 + 0.55 * nearGlow) * (0.65 + 0.35 * justLit) * streak.brightness * linger * dim
            let hue = hue(at: streak.x, variation: streak.hue)
            let sat = 0.55 + (1 - nearGlow) * 0.30
            let top = NSColor(hue: hue, saturation: sat, brightness: 1.0, alpha: min(baseAlpha, 0.95))
            let bottom = NSColor(hue: hue, saturation: min(sat + 0.05, 1), brightness: 0.8, alpha: baseAlpha * 0.08)
            let w = 1.1
            // 靠近头部光柱略长，增强「涌向头部」的层次
            let h = bounds.height * streak.heightFrac * (0.80 + 0.20 * nearGlow)
            let rect = NSRect(x: streak.x * bounds.width - w / 2, y: 0, width: w, height: h)
            NSGradient(colors: [top, bottom])?.draw(in: rect, angle: -90)

            // 暂停后保留最后一帧，降低亮度。
            if streak.brightness > 0.6 {
                let twinkle = max(0, sin(time * 2.6 + streak.sparklePhase)) * 0.95 * justLit * dim
                if twinkle > 0.1 {
                    let size = 1.0
                    NSColor(hue: hue, saturation: 0.45, brightness: 1.0, alpha: twinkle).setFill()
                    NSBezierPath(ovalIn: NSRect(
                        x: streak.x * bounds.width - size / 2,
                        y: h * streak.sparkleHeight - size / 2,
                        width: size,
                        height: size
                    )).fill()
                }
            }
        }

        // 头部：只有一层超柔微光晕 + 临近光柱顶端的星光，不再有独立亮柱
        // 暂停时同样保留，略暗
        let x = CGFloat(p) * bounds.width
        let headHue = hue(at: CGFloat(p))
        // 高斯式层叠辉光：4 层由窄到宽逐层减淡，无硬边缘；颜色继承头部彩虹色相
        let bloomPeak: CGFloat = playing ? 1.0 : 0.6
        let layers: [(halfWidth: CGFloat, alpha: CGFloat)] = [
            (1.5, 0.50), (3.5, 0.28), (7, 0.15), (12, 0.06)
        ]
        for layer in layers {
            let rect = NSRect(x: x - layer.halfWidth, y: 0, width: layer.halfWidth * 2, height: bounds.height)
            let path = NSBezierPath(roundedRect: rect, xRadius: layer.halfWidth, yRadius: layer.halfWidth)
            NSGradient(colors: [
                NSColor(hue: headHue, saturation: 0.22, brightness: 1.0, alpha: layer.alpha * bloomPeak),
                NSColor(hue: headHue, saturation: 0.40, brightness: 0.9, alpha: layer.alpha * bloomPeak * 0.10)
            ])?.draw(in: path, angle: -90)
        }

        // 头部星光：临近光柱顶端的闪烁粒，与背景星光同语言
        for streak in streaks where abs(p - streak.x) < 0.045 {
            let twinkle = max(0, sin(time * 2.2 + streak.sparklePhase))
            guard twinkle > 0.15 else { continue }
            let glow = CGFloat(exp(-Double(abs(p - streak.x)) * 7.0))
            let size = 0.6 + streak.brightness * 0.5
            NSColor(hue: headHue, saturation: 0.30, brightness: 1.0, alpha: twinkle * (0.45 + 0.5 * glow) * (playing ? 1 : 0.8)).setFill()
            NSBezierPath(ovalIn: NSRect(
                x: streak.x * bounds.width - size / 2,
                y: bounds.height * streak.heightFrac * (0.80 + 0.20 * glow) - size / 2,
                width: size,
                height: size
            )).fill()
        }
    }
}

// MARK: - 跑马灯文本

/// 歌名和歌手居左，歌词居中。超宽时都从句首开始滚动。
private final class MarqueeLabel: NSView {
    var centersText = false
    var text: String = "" {
        didSet {
            reset()
        }
    }

    var font: NSFont = .systemFont(ofSize: 9.5, weight: .medium) {
        didSet { if font != oldValue { reset() } }
    }
    var textColor: NSColor = .white
    /// true = 暂停滚动（歌曲暂停时），位置冻结，恢复播放后继续
    var scrollPaused = false {
        didSet { if oldValue != scrollPaused { syncTimer() } }
    }

    private let gap: CGFloat = 28
    private var offset: CGFloat = 0
    var scrollOffset: CGFloat { offset }
    private var lastTick: TimeInterval = 0
    private var finishAt: TimeInterval?
    private var singlePass = false
    private var timer: Timer?
    private var measuredSize: NSSize?
    private var textSize: NSSize {
        if let measuredSize { return measuredSize }
        let size = (text as NSString).size(withAttributes: [.font: font])
        measuredSize = size
        return size
    }
    private var textWidth: CGFloat { textSize.width }

    func fitScroll(to seconds: Double?) {
        singlePass = true
        if let seconds {
            // 保留少量尾部阅读时间。按真实时间推进，丢帧后仍能在换句前滚到结尾。
            finishAt = ProcessInfo.processInfo.systemUptime + seconds - min(0.35, seconds * 0.12)
        } else if finishAt == nil {
            finishAt = ProcessInfo.processInfo.systemUptime + 4
        }
        syncTimer()
    }

    private struct Fade {
        let start: TimeInterval
        let duration: TimeInterval
        let text: String
        let origin: NSPoint
        let font: NSFont
        let color: NSColor
    }
    private var fade: Fade?
    var pulse = false {
        didSet {
            if pulse != oldValue { syncTimer(); needsDisplay = true }
        }
    }
    var isPulsing: Bool { pulse && timer?.isValid == true }
    var isFading: Bool { fade != nil && timer?.isValid == true }
    private var scrolling: Bool { needsScroll && (!singlePass || offset < textWidth - bounds.width) }
    var isScrolling: Bool { scrolling && timer?.isValid == true }
    private var origin: NSPoint {
        let x = centersText && !needsScroll ? max(bounds.minX, bounds.midX - textWidth / 2) : bounds.minX - offset
        return NSPoint(x: x, y: bounds.midY - textSize.height / 2)
    }

    func beginFade(duration: TimeInterval) {
        guard window != nil, !isHiddenOrHasHiddenAncestor else { return }
        fade = Fade(start: ProcessInfo.processInfo.systemUptime, duration: duration, text: text,
                    origin: origin, font: font, color: textColor)
        syncTimer()
    }

    func endFade() {
        guard fade != nil else { return }
        fade = nil
        needsDisplay = true
        syncTimer()
    }

    func fits(_ text: String, font: NSFont) -> Bool {
        (text as NSString).size(withAttributes: [.font: font]).width <= bounds.width + 0.5
    }

    private var needsScroll: Bool { textWidth > bounds.width + 0.5 }

    private func reset() {
        measuredSize = nil
        offset = 0
        finishAt = nil
        needsDisplay = true
        syncTimer()
    }

    // 三种文本动效共用一个计时器。仅有间奏音符时以低帧率绘制。
    private func syncTimer() {
        let active = !isHiddenOrHasHiddenAncestor && window != nil && !text.isEmpty && !scrollPaused
        let fps = !active ? 0 : ((scrolling || fade != nil) ? 30 : (pulse ? 10 : 0))
        if fps == 0 {
            timer?.invalidate()
            timer = nil
            return
        }
        let interval = 1.0 / Double(fps)
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate()
        lastTick = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.tick()
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = max(0, now - lastTick)
        if scrolling {
            if singlePass {
                let end = max(0, textWidth - bounds.width)
                let remaining = (finishAt ?? now) - lastTick
                offset = elapsed >= remaining ? end : offset + (end - offset) * (elapsed / remaining)
            } else {
                offset = (offset + elapsed * 16.5).truncatingRemainder(dividingBy: textWidth + gap)
            }
        }
        lastTick = now
        if let fade, now - fade.start >= fade.duration { self.fade = nil }
        if !scrolling && fade == nil { syncTimer() }
        needsDisplay = true
    }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); syncTimer() }
    override func viewDidHide() { super.viewDidHide(); syncTimer() }
    override func viewDidUnhide() { super.viewDidUnhide(); syncTimer() }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { reset() }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !text.isEmpty else { return }
        NSGraphicsContext.current?.saveGraphicsState()
        defer { NSGraphicsContext.current?.restoreGraphicsState() }
        NSBezierPath(rect: bounds).addClip()
        let now = ProcessInfo.processInfo.systemUptime
        var alpha = 1.0
        if let fade {
            alpha = min(1, max(0, (now - fade.start) / fade.duration))
            let oldColor = fade.color.withAlphaComponent(fade.color.alphaComponent * (1 - alpha))
            (fade.text as NSString).draw(at: fade.origin, withAttributes: [.font: fade.font, .foregroundColor: oldColor])
        }
        if isPulsing { alpha *= 0.72 + 0.28 * sin(now * .pi / 0.8) }
        let color = alpha == 1 ? textColor : textColor.withAlphaComponent(textColor.alphaComponent * alpha)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let point = origin
        (text as NSString).draw(at: point, withAttributes: attrs)
        if !singlePass && needsScroll {
            (text as NSString).draw(at: NSPoint(x: point.x + textWidth + gap, y: point.y), withAttributes: attrs)
        }
    }
}
