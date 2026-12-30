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
    private var lyrics: TimedLyrics?
    private var lineTimer: Timer?
    private let lookup: LyricsLookup
    private var lookupTask: Task<Void, Never>?
    private var requestedSong: LyricsSource.Song?
    private var useFallback = false
    private var showingLine = false
    private var splitLayout: Bool { Settings.showLyrics && isEnabled && currentTrack?.song.title.isEmpty == false }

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
        "lyrics status=\(store.lyricsStatus.rawValue) lines=\(lyrics?.lines.count ?? 0) showing=\(showingLine) left=\(Int(titleLabel.frame.width)) right=\(Int(lyricLabel.frame.width)) font=\(lyricSize) scrolling=\(isLyricScrolling) keepLit=\(playbackLight?.active == true)"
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
        playbackLight?.stop()
        lookupTask?.cancel()
        requestedSong = nil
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
        titleLabel.font = .systemFont(ofSize: 10, weight: .medium)
        titleLabel.textColor = .white
        viewport.addSubview(lightWall)
        viewport.addSubview(coverView)
        viewport.addSubview(titleLabel)
        artistLabel.textColor = NSColor.white.withAlphaComponent(0.74)
        viewport.addSubview(artistLabel)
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

    private func layoutSubviews() {
        let width = CGFloat(Settings.nowPlayingWidgetWidth)
        viewport.fixedWidth = width
        viewport.setFrameSize(viewport.intrinsicContentSize)
        viewport.invalidateIntrinsicContentSize()
        let split = splitLayout
        let buttonWidth: CGFloat = split ? 28 : (width >= 170 ? 32 : 28)
        let infoWidth = width - 3 * buttonWidth
        // 逐步给封面留位置，避免调宽时歌词区突然变窄。
        let textX: CGFloat = split ? min(29, 4 + floor(max(0, width - CGFloat(Settings.lyricWidgetWidthRange.lowerBound)) * 0.45)) : 29
        let coverSize = floor(textX - 9)
        let showCover = coverSize >= 12
        let showTitle = split || infoWidth >= 62
        let showArtist = split && currentTrack?.song.artist.isEmpty == false
        let available = infoWidth - textX - 3
        let song = currentTrack?.song
        titleLabel.font = .systemFont(ofSize: split ? 11 : 10, weight: split ? .semibold : .medium)
        artistLabel.font = .systemFont(ofSize: 10, weight: .regular)
        let songWidth = ((song?.title ?? "") as NSString).size(withAttributes: [.font: titleLabel.font]).width
        let artistWidth = ((song?.artist ?? "") as NSString).size(withAttributes: [.font: artistLabel.font]).width
        let preferred = ceil(max(32, songWidth, artistWidth)) + 1
        let showLine = split && lyrics != nil
        let leftWidth = showLine ? min(preferred, 68, floor(available * 0.36)) : max(0, available)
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
        currentTrack = track
        updateLight()
        refreshLyrics()
        rebuild()
    }

    private func updateLight() {
        let enabled = Settings.enabled && isEnabled && Settings.keepTouchBarLit
        playbackLight?.update(enabled ? currentTrack : nil)
    }

    private func rebuild() {
        layoutSubviews()
        let track = currentTrack
        let playing = track?.playing == true
        playButton.image = tintedSymbol(named: playing ? "pause.fill" : "play.fill", pointSize: 14, color: .white)
        playButton.setAccessibilityLabel(playing ? "暂停" : "播放")
        syncLine()
        if coverView.artwork !== track?.artwork { coverView.artwork = track?.artwork }
        lightWall.apply(track)
    }

    private func refreshLyrics() {
        let active = Settings.enabled && isEnabled && Settings.showLyrics
        let song = currentTrack?.song
        let hasTitle = song?.title.isEmpty == false
        let canSync = currentTrack?.hasProgress == true
        let wanted = active && hasTitle && canSync ? song : nil
        if wanted == nil {
            store.lyricsStatus = active && hasTitle && !canSync ? .noProgress : .waiting
        }
        let fallback = Settings.neteaseLyrics
        guard wanted != requestedSong || fallback != useFallback else { return }
        useFallback = fallback
        lookupTask?.cancel()
        lineTimer?.invalidate()
        lyrics = nil
        requestedSong = wanted
        guard let wanted else { return }
        store.lyricsStatus = .searching
        lookupTask = Task { @MainActor [weak self, lookup] in
            do {
                let found = try await lookup.lyrics(for: wanted, allowNetease: fallback)
                guard !Task.isCancelled, let self, self.requestedSong == wanted else { return }
                self.lyrics = found
                self.store.lyricsStatus = found == nil ? .missing : .synced
                self.rebuild()
            } catch {
                guard !Task.isCancelled, let self, self.requestedSong == wanted else { return }
                self.store.lyricsStatus = .unavailable
                self.rebuild()
            }
        }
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
        lineTimer?.invalidate()
        lineTimer = nil
        let playing = currentTrack?.playing == true
        var title = playing ? "正在播放" : "未在播放"
        var singer = ""
        var lineText = ""
        var seconds: Double?
        showingLine = false
        if let track = currentTrack, !track.title.isEmpty {
            if splitLayout {
                title = track.song.title
                singer = track.song.artist
            } else {
                title = track.artist.isEmpty ? track.title : "\(track.title) · \(track.artist)"
            }
            if let lyrics {
                let elapsed = track.position(at: Date())
                let line = lyrics.position(at: elapsed)
                lineText = line.text ?? "♪"
                showingLine = line.text != nil
                if playing, let next = line.next {
                    let delay = max(0.02, (next - elapsed) / max(0.01, track.playbackRate))
                    seconds = delay
                    let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in self?.syncLine() }
                    lineTimer = timer
                    RunLoop.main.add(timer, forMode: .common)
                }
            }
        }
        if titleLabel.text != title { titleLabel.text = title }
        if artistLabel.text != singer { artistLabel.text = singer }
        let font = showingLine ? lyricFont(for: lineText) : NSFont.systemFont(ofSize: 11, weight: .medium)
        if lyricLabel.font != font { lyricLabel.font = font }
        if lyricLabel.text != lineText { lyricLabel.text = lineText }
        lyricLabel.fitScroll(to: seconds)
        lyricLabel.textColor = showingLine ? .white : NSColor.white.withAlphaComponent(0.62)
        lyricLabel.needsDisplay = true
        for label in [titleLabel, artistLabel, lyricLabel] { label.scrollPaused = !playing }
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

    override var isFlipped: Bool { true }

    func apply(_ track: NowPlayingStore.Track?) {
        let cover = Settings.artworkColors ? track?.artwork : nil
        if sampledCover !== cover || (cover == nil && artworkHue != nil) {
            sampledCover = cover
            artworkHue = cover.flatMap(Self.dominantHue)
        }
        self.track = track
        syncTimer()
        needsDisplay = true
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
        guard playing, window != nil, let progress = track?.progress(at: Date()), progress < 1 else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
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

    override func viewDidMoveToWindow() {
        syncTimer()
    }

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
        didSet {
            syncTimer()
        }
    }

    /// 两轮滚动之间的空隙
    private var gap: CGFloat = 28
    private var offset: CGFloat = 0
    private var speed: CGFloat = 0.55
    private var singlePass = false
    func fitScroll(to seconds: Double?) {
        singlePass = true
        let duration = max(0.5, (seconds ?? 4) - 0.35)
        speed = min(5, max(0.55, (textWidth - bounds.width - offset) / (30 * duration)))
    }
    private var timer: Timer?

    var isScrolling: Bool { timer?.isValid == true }

    private var textWidth: CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    func fits(_ text: String, font: NSFont) -> Bool {
        (text as NSString).size(withAttributes: [.font: font]).width <= bounds.width + 0.5
    }

    private var needsScroll: Bool { !fits(text, font: font) }

    private func reset() {
        offset = 0
        needsDisplay = true
        syncTimer()
    }

    private func syncTimer() {
        let complete = singlePass && offset >= textWidth - bounds.width
        let shouldRun = !isHidden && !complete && needsScroll && window != nil && !text.isEmpty && !scrollPaused
        if shouldRun, timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                self?.tick()
            }
            if let timer {
                RunLoop.main.add(timer, forMode: .common)
            }
        } else if !shouldRun, timer != nil {
            timer?.invalidate()
            timer = nil
        }
    }

    @objc private func tick() {
        guard !scrollPaused else { return }
        let total = textWidth + gap
        offset += speed
        if singlePass && offset >= textWidth - bounds.width {
            offset = max(0, textWidth - bounds.width)
            timer?.invalidate()
            timer = nil
        } else if offset >= total { offset = 0 }
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        syncTimer()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        reset()
    }

    override func draw(_ dirtyRect: NSRect) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
        guard !text.isEmpty else { return }

        if !needsScroll {
            let size = (text as NSString).size(withAttributes: attrs)
            let x = centersText ? max(bounds.minX, bounds.midX - size.width / 2) : bounds.minX
            (text as NSString).draw(
                at: NSPoint(x: x, y: bounds.midY - size.height / 2),
                withAttributes: attrs
            )
            return
        }

        NSGraphicsContext.current?.saveGraphicsState()
        NSBezierPath(rect: bounds).addClip()
        let total = textWidth + gap
        let y = bounds.midY - (text as NSString).size(withAttributes: attrs).height / 2
        (text as NSString).draw(at: NSPoint(x: bounds.minX - offset, y: y), withAttributes: attrs)
        if !singlePass {
            (text as NSString).draw(at: NSPoint(x: bounds.minX - offset + total, y: y), withAttributes: attrs)
        }
        NSGraphicsContext.current?.restoreGraphicsState()
    }
}
