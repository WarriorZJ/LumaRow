import Foundation

enum SettingsKey {
    static let enabled = "enabled"
    static let showPinned = "showPinned"
    static let hideFinder = "hideFinder"
    static let showTrash = "showTrash"
    static let showControlStrip = "showControlStrip"
    static let showMenuBarIcon = "showMenuBarIcon"
    static let browserControls = "browserControls"
    static let artworkColors = "artworkColors"
    static let keepTouchBarLit = "keepTouchBarLit"
    static let maxVisibleApps = "maxVisibleApps" // 旧键，仅迁移用
    static let showQuotaWidgets = "showQuotaWidgets"
    static let showNowPlaying = "showNowPlaying"
    static let showLyrics = "showLyrics"
    static let adaptiveLyricsWidth = "adaptiveLyricsWidth"
    static let compactMusicWidth = "compactMusicWidth"
    static let autoCalibrateLyrics = "autoCalibrateLyrics"
    static let lyricOffsetSteps = "lyricOffsetSteps"
    static let animateLyrics = "animateLyrics"
    static let gamePowerSaving = "gamePowerSaving"
    static let neteaseLyrics = "neteaseLyrics"
    static let dockIconSpacing = "dockIconSpacing"
    static let quotaWidgetWidth = "quotaWidgetWidth"
    static let nowPlayingWidgetWidth = "nowPlayingWidgetWidth"
    static let widgetOrderKeys = "widgetOrderKeys"
    static let widgetSides = "widgetSides"
}

enum Settings {
    private static let defaults = UserDefaults.standard

    /// 图标槽固定 40pt，只调间距
    static let dockTileWidth = 40
    static let dockIconPointSize: CGFloat = 24
    static let dockIconSpacingRange = 0 ... 12
    static let quotaWidgetWidthRange = 100 ... 420
    static let nowPlayingWidgetWidthRange = 110 ... 300
    static let lyricWidgetWidthRange = 188 ... 420
    static let nowPlayingWidgetDefaultWidth = 210
    static let compactWidthRange = 160 ... 300
    static let offsetRange = -50 ... 50
    /// Dock 吃满剩余宽度时的下限，避免被额度区挤没
    static let dockMinWidth = 160

    /// present 后实测的 App 区总宽；有值时优先于经验常量。
    private static var measuredContentWidth: Int?

    static func registerDefaults() {
        migrateDockBarSettings()
        defaults.register(defaults: [
            SettingsKey.enabled: true,
            SettingsKey.showPinned: true,
            SettingsKey.hideFinder: true,
            SettingsKey.showTrash: true,
            SettingsKey.showControlStrip: true,
            SettingsKey.showMenuBarIcon: true,
            SettingsKey.browserControls: true,
            SettingsKey.artworkColors: true,
            SettingsKey.keepTouchBarLit: true,
            SettingsKey.maxVisibleApps: 10,
            SettingsKey.showQuotaWidgets: true,
            SettingsKey.showNowPlaying: false,
            SettingsKey.showLyrics: false,
            SettingsKey.adaptiveLyricsWidth: true,
            SettingsKey.compactMusicWidth: 200,
            SettingsKey.autoCalibrateLyrics: true,
            SettingsKey.lyricOffsetSteps: 0,
            SettingsKey.animateLyrics: true,
            SettingsKey.gamePowerSaving: true,
            SettingsKey.neteaseLyrics: false,
            SettingsKey.nowPlayingWidgetWidth: Settings.nowPlayingWidgetDefaultWidth
        ])
    }

    /// 只在新版应用首次启动时迁移用户选过的组件设置。旧版和测试进程的偏好互相独立。
    private static func migrateDockBarSettings() {
        let flag = "didMigrateDockBarSettings"
        guard Bundle.main.bundleIdentifier == "io.lumarow.mac", !defaults.bool(forKey: flag) else { return }
        defer { defaults.set(true, forKey: flag) }
        guard let previous = defaults.persistentDomain(forName: "com.yanghuanrong.dockbar") else { return }
        let keys = [
            SettingsKey.showPinned, SettingsKey.hideFinder, SettingsKey.showTrash, SettingsKey.showControlStrip,
            SettingsKey.browserControls, SettingsKey.artworkColors, SettingsKey.keepTouchBarLit,
            SettingsKey.showQuotaWidgets, SettingsKey.showNowPlaying, SettingsKey.showLyrics, SettingsKey.neteaseLyrics,
            SettingsKey.dockIconSpacing, SettingsKey.quotaWidgetWidth, SettingsKey.nowPlayingWidgetWidth,
            SettingsKey.widgetOrderKeys, SettingsKey.widgetSides, "localLyricsSource"
        ]
        for key in keys where defaults.object(forKey: key) == nil {
            if let value = previous[key] { defaults.set(value, forKey: key) }
        }
    }

    static var showMenuBarIcon: Bool {
        get { defaults.bool(forKey: SettingsKey.showMenuBarIcon) }
        set { defaults.set(newValue, forKey: SettingsKey.showMenuBarIcon) }
    }

    // Dock 关闭时暂时隐藏，重新开启时保留用户对菜单栏图标的选择。
    static var menuBarIconVisible: Bool { enabled && showMenuBarIcon }

    static var enabled: Bool {
        get { defaults.bool(forKey: SettingsKey.enabled) }
        set { defaults.set(newValue, forKey: SettingsKey.enabled) }
    }

    /// true = 显示 Dock 固定 App；false = 只显示正在运行的 App
    static var showPinned: Bool {
        get { defaults.bool(forKey: SettingsKey.showPinned) }
        set { defaults.set(newValue, forKey: SettingsKey.showPinned) }
    }

    static var hideFinder: Bool {
        get { defaults.bool(forKey: SettingsKey.hideFinder) }
        set { defaults.set(newValue, forKey: SettingsKey.hideFinder) }
    }

    static var showTrash: Bool {
        get { defaults.bool(forKey: SettingsKey.showTrash) }
        set { defaults.set(newValue, forKey: SettingsKey.showTrash) }
    }

    /// true = 右侧保留系统 Control Strip（音量等）；false = Dock 占满整条
    static var showControlStrip: Bool {
        get { defaults.bool(forKey: SettingsKey.showControlStrip) }
        set { defaults.set(newValue, forKey: SettingsKey.showControlStrip) }
    }

    static var browserControls: Bool {
        get { defaults.bool(forKey: SettingsKey.browserControls) }
        set { defaults.set(newValue, forKey: SettingsKey.browserControls) }
    }

    static var artworkColors: Bool {
        get { defaults.bool(forKey: SettingsKey.artworkColors) }
        set { defaults.set(newValue, forKey: SettingsKey.artworkColors) }
    }

    static var keepTouchBarLit: Bool {
        get { defaults.bool(forKey: SettingsKey.keepTouchBarLit) }
        set { defaults.set(newValue, forKey: SettingsKey.keepTouchBarLit) }
    }

    /// 显示本机 Codex 额度
    static var showQuotaWidgets: Bool {
        get { defaults.bool(forKey: SettingsKey.showQuotaWidgets) }
        set { defaults.set(newValue, forKey: SettingsKey.showQuotaWidgets) }
    }

    /// Dock 左侧显示正在播放（音乐）组件；默认关，需要系统 Now Playing 通道可用
    static var showNowPlaying: Bool {
        get { defaults.bool(forKey: SettingsKey.showNowPlaying) }
        set { defaults.set(newValue, forKey: SettingsKey.showNowPlaying) }
    }

    /// 开启后允许以歌名和歌手查询同步歌词。
    static var showLyrics: Bool {
        get { defaults.bool(forKey: SettingsKey.showLyrics) }
        set { defaults.set(newValue, forKey: SettingsKey.showLyrics) }
    }

    static var adaptiveLyricsWidth: Bool {
        get { defaults.bool(forKey: SettingsKey.adaptiveLyricsWidth) }
        set { defaults.set(newValue, forKey: SettingsKey.adaptiveLyricsWidth) }
    }

    static var compactMusicWidth: Int {
        get { compactWidthRange.clamp(defaults.integer(forKey: SettingsKey.compactMusicWidth)) }
        set { defaults.set(compactWidthRange.clamp(newValue), forKey: SettingsKey.compactMusicWidth) }
    }

    static var autoCalibrateLyrics: Bool {
        get { defaults.bool(forKey: SettingsKey.autoCalibrateLyrics) }
        set { defaults.set(newValue, forKey: SettingsKey.autoCalibrateLyrics) }
    }

    /// 每档 0.1 秒，正数提前。存整数避免反复加减产生误差。
    static var lyricOffsetSteps: Int {
        get { offsetRange.clamp(defaults.integer(forKey: SettingsKey.lyricOffsetSteps)) }
        set { defaults.set(offsetRange.clamp(newValue), forKey: SettingsKey.lyricOffsetSteps) }
    }

    static var animateLyrics: Bool {
        get { defaults.bool(forKey: SettingsKey.animateLyrics) }
        set { defaults.set(newValue, forKey: SettingsKey.animateLyrics) }
    }

    static var gamePowerSaving: Bool {
        get { defaults.bool(forKey: SettingsKey.gamePowerSaving) }
        set { defaults.set(newValue, forKey: SettingsKey.gamePowerSaving) }
    }

    static var neteaseLyrics: Bool {
        get { defaults.bool(forKey: SettingsKey.neteaseLyrics) }
        set { defaults.set(newValue, forKey: SettingsKey.neteaseLyrics) }
    }

    // 歌词打开时给左侧两行歌曲信息和右侧歌词各留一个可读区域。
    static var musicWidthMinimum: Int {
        showLyrics && showNowPlaying ? lyricWidgetWidthRange.lowerBound : nowPlayingWidgetWidthRange.lowerBound
    }

    /// 音乐组件轨道宽度（pt）
    static var nowPlayingWidgetWidth: Int {
        get {
            let value = defaults.object(forKey: SettingsKey.nowPlayingWidgetWidth) as? Int
                ?? defaults.integer(forKey: SettingsKey.nowPlayingWidgetWidth)
            return clampNowPlayingWidth(value == 0 ? nowPlayingWidgetDefaultWidth : value)
        }
        set {
            defaults.set(clampNowPlayingWidth(newValue), forKey: SettingsKey.nowPlayingWidgetWidth)
        }
    }

    /// 自定义区域总宽（额度+Dock）。优先用实测；否则用偏大的经验值顶满到 Control Strip 前的 `<`。
    static var touchBarContentWidth: Int {
        if let measuredContentWidth {
            return measuredContentWidth
        }
        // 启动早期用上次持久化的实测值，避免回退值偏大导致 item 总宽超标、最右侧 item 被系统隐藏（黑屏）
        if let saved = defaults.object(forKey: "measuredContentWidth") as? Int, saved >= 500 {
            measuredContentWidth = saved
            return saved
        }
        // 无任何实测记录时的回退：略小于 FunctionRow 根宽
        return showControlStrip ? 820 : 1085
    }

    static func updateMeasuredContentWidth(_ width: Int) {
        let clamped = max(500, min(1100, width))
        guard measuredContentWidth != clamped else { return }
        measuredContentWidth = clamped
        // 持久化：下次启动直接用实测值，不经历「回退 820 → 溢出 → reconcile」的黑屏窗口
        defaults.set(clamped, forKey: "measuredContentWidth")
        DebugLog.write("Settings.measuredContentWidth=\(clamped) persisted")
    }

    /// Dock 图标间距（pt）；图标大小固定，不开放调整
    static var dockIconSpacing: Int {
        get {
            let value = defaults.object(forKey: SettingsKey.dockIconSpacing) as? Int
                ?? defaults.integer(forKey: SettingsKey.dockIconSpacing)
            // 未写过时默认 2（与旧版 stack spacing 一致）；object==nil 时 integer 为 0，需区分「显式 0」
            if defaults.object(forKey: SettingsKey.dockIconSpacing) == nil {
                return 2
            }
            return dockIconSpacingRange.clamp(value)
        }
        set {
            defaults.set(dockIconSpacingRange.clamp(newValue), forKey: SettingsKey.dockIconSpacing)
        }
    }

    /// 额度 widget 轨道宽度（pt）；上限保证 Dock 至少 dockMinWidth
    static var quotaWidgetWidth: Int {
        get {
            let value = defaults.object(forKey: SettingsKey.quotaWidgetWidth) as? Int
                ?? defaults.integer(forKey: SettingsKey.quotaWidgetWidth)
            return clampWidgetWidth(value == 0 ? 220 : value)
        }
        set {
            defaults.set(clampWidgetWidth(newValue), forKey: SettingsKey.quotaWidgetWidth)
        }
    }

    /// Dock 可视区宽度：吃满「总宽 − 组件」，右侧多留安全余量（esc 占位 + item 间距未计入，
    /// 余量不足时最右侧 item 会被系统 hidden + 0×0，表现为黑屏不显示）。
    // 额度和音乐同时出现时，系统会在第三个 item 前再留一段空隙。
    static var dockContentWidth: Int {
        actionsViewportWidth - (showQuotaWidgets && showNowPlaying ? 12 : 0)
    }

    static var dockViewportWidth: Int {
        dockViewportWidth(musicWidth: nowPlayingWidgetWidth)
    }

    /// 临时收窄音乐区时，空位全部归 Dock，不改变布局编辑器的宽度和额度上限。
    static func dockViewportWidth(musicWidth: Int) -> Int {
        let widget = (showQuotaWidgets ? quotaWidgetWidth : 0) + (showNowPlaying ? musicWidth : 0)
        return max(dockMinWidth, dockContentWidth - widget)
    }

    /// 长按二级操作条可视区宽度：操作条独占整条自定义区（不显示左右小部件），
    /// 直接吃满总宽（仅保留 esc 占位安全余量），不扣除小部件宽度。
    static var actionsViewportWidth: Int {
        max(dockMinWidth, touchBarContentWidth - 24)
    }

    // 在实测可用宽度中预留 Dock 和系统间隙。切换显示模式不会覆盖用户保存的宽度。
    private static var widgetBudget: Int { dockContentWidth - dockMinWidth }

    static var musicWidthLimit: Int {
        let range = showLyrics && showNowPlaying ? lyricWidgetWidthRange : nowPlayingWidgetWidthRange
        return min(range.upperBound, widgetBudget - (showQuotaWidgets ? quotaWidgetWidthRange.lowerBound : 0))
    }

    static var quotaWidthLimit: Int {
        min(quotaWidgetWidthRange.upperBound, widgetBudget - (showNowPlaying ? nowPlayingWidgetWidth : 0))
    }

    private static func clampWidgetWidth(_ value: Int) -> Int {
        min(max(value, quotaWidgetWidthRange.lowerBound), quotaWidthLimit)
    }

    private static func clampNowPlayingWidth(_ value: Int) -> Int {
        min(max(value, musicWidthMinimum), musicWidthLimit)
    }

    // MARK: - Widget 排序与左右位置

    /// 组件展示顺序（widget key 列表）；未出现的新组件追加在末尾。
    static var widgetOrderKeys: [String] {
        get { defaults.stringArray(forKey: SettingsKey.widgetOrderKeys) ?? [] }
        set { defaults.set(newValue, forKey: SettingsKey.widgetOrderKeys) }
    }

    /// 组件位置："left"（Dock 左侧）/ "right"（Dock 右侧、系统控制条前）。默认全左。
    static func widgetSide(for key: String) -> String {
        let sides = defaults.dictionary(forKey: SettingsKey.widgetSides) as? [String: String]
        return sides?[key] ?? "left"
    }

    static func setWidgetSide(_ side: String, for key: String) {
        var sides = (defaults.dictionary(forKey: SettingsKey.widgetSides) as? [String: String]) ?? [:]
        sides[key] = side
        defaults.set(sides, forKey: SettingsKey.widgetSides)
    }

    /// 排除用户列表里的未知 key 后，按保存顺序返回；未记录过的 key 按传入相对顺序接尾。
    static func orderedWidgetKeys(_ registered: [String]) -> [String] {
        let saved = widgetOrderKeys
        guard !saved.isEmpty else { return registered }
        var result: [String] = []
        var seen = Set<String>()
        for key in saved where registered.contains(key) && !seen.contains(key) {
            result.append(key)
            seen.insert(key)
        }
        for key in registered where !seen.contains(key) {
            result.append(key)
        }
        return result
    }

    static func saveWidgetOrder(_ keys: [String]) {
        widgetOrderKeys = keys
    }
}

private extension ClosedRange where Bound == Int {
    func clamp(_ value: Int) -> Int {
        Swift.min(Swift.max(value, lowerBound), upperBound)
    }
}
