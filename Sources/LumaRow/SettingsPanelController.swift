import AppKit

/// 运行时接入 macOS 26+ 系统玻璃材质（Liquid Glass）。
/// 项目 SDK（15.x）低于玻璃 API 门控版本，编译期无 NSGlassEffectView，
/// 直接写死旧材质会让面板在 macOS 26/27 上不是系统玻璃样式；
/// 这里按类名动态创建 + KVC 设置 contentView（实测 glass 会自动把 contentView 撳满自身）。
/// 旧系统无此类时回退窗口背景毛玻璃，样式退化为旧版但不破版。
private enum GlassSurface {
    static var available: Bool { NSClassFromString("NSGlassEffectView") != nil }

    /// 整窗玻璃底：content 装入后自动填满宿主。
    static func host(content: NSView) -> NSView {
        if let glassType = NSClassFromString("NSGlassEffectView") as? NSView.Type {
            let glass = glassType.init()
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.setValue(content, forKey: "contentView")
            return glass
        }
        let effect = NSVisualEffectView()
        effect.material = .windowBackground
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: effect.topAnchor),
            content.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: effect.trailingAnchor)
        ])
        return effect
    }
}

/// LumaRow 设置面板：macOS 系统 Settings 侧边栏风（v2 精修）。
/// 无内容区大标题（页面身份 = 侧边栏选中态）、侧边栏悬停态、
/// 行高 36、分隔线内缩对齐文字、版本/状态收进侧边栏底部、退出为弱化红字行。
/// 业务逻辑与旧版一致。
final class SettingsPanelController: NSObject, NSWindowDelegate {
    var onDockEnabledChanged: ((Bool) -> Void)?
    var onMenuBarIconChanged: (() -> Void)?
    private weak var dock: LumaRowController?
    private var window: NSWindow?
    private var navRows: [NavRowView] = []
    private let accent = NSColor.controlAccentColor

    // MARK: 开关（NSSwitch：state == .on 语义与原 checkbox 一致）
    private let enabledSwitch = NSSwitch()
    private let runningOnlySwitch = NSSwitch()
    private let hideFinderSwitch = NSSwitch()
    private let showTrashSwitch = NSSwitch()
    private let showControlStripSwitch = NSSwitch()
    private let menuBarIconSwitch = NSSwitch()
    private let browserControlsSwitch = NSSwitch()
    private let artworkColorsSwitch = NSSwitch()
    private let keepLitSwitch = NSSwitch()
    private lazy var hasBrightnessControl = TouchBarBrightness() != nil
    private let showQuotaSwitch = NSSwitch()
    /// 额度页上的同名开关：NSSwitch 不能同时挂在两个父视图（会“被偷走”）,
    /// 两页各一个实例，toggleChanged → reloadFromSettings 统一回填状态。
    private let quotaPageSwitch = NSSwitch()
    private let showNowPlayingSwitch = NSSwitch()

    private let layoutStrip = TouchBarLayoutStripView()
    private let layoutValueLabel = NSTextField(labelWithString: "")
    private let spacingSlider = NSSlider()
    private let spacingValueLabel = NSTextField(labelWithString: "")
    private let statusFooterLabel = NSTextField(labelWithString: "")
    private let versionFooterLabel = NSTextField(labelWithString: "")

    private let musicSlider = NSSlider()
    private let showLyricsSwitch = NSSwitch()
    private let adaptiveLyricsWidthSwitch = NSSwitch()
    private let neteaseLyricsSwitch = NSSwitch()
    private let autoCalibrateSwitch = NSSwitch()
    private let lyricMotionSwitch = NSSwitch()
    private let gamePowerSwitch = NSSwitch()
    private let compactSlider = NSSlider()
    private let compactValue = NSTextField(labelWithString: "")
    private let offsetValue = NSTextField(labelWithString: "")
    private let earlier = NSButton(title: "+", target: nil, action: nil)
    private let later = NSButton(title: "−", target: nil, action: nil)
    private let resetOffset = NSButton(title: "重置", target: nil, action: nil)
    private let backupLabel = NSTextField(labelWithString: "")
    private let lyricsStatusLabel = NSTextField(labelWithString: "")
    private let musicWidthLabel = NSTextField(labelWithString: "")
    private let quotaUpdated = NSTextField(labelWithString: "")
    private let quotaRefresh = NSButton(title: "立即刷新", target: nil, action: nil)
    private let quotaDetails = NSStackView()

    private let tabView = NSTabView()

    init(dock: LumaRowController) {
        self.dock = dock
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(updateQuotaDetails),
            name: CodexQuotaStore.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshLyricsStatus),
            name: NowPlayingStore.lyricsStatusChanged, object: nil)
    }

    func prepareWindow(section: String? = nil) -> NSWindow {
        let win = window ?? makeWindow()
        window = win
        reloadFromSettings()
        if let section, let index = tabView.tabViewItems.firstIndex(where: { $0.identifier as? String == section }) {
            selectNav(index)
        }
        return win
    }

    func show(quota: Bool = false) {
        let win = prepareWindow(section: quota ? "quota" : nil)
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        win.center()
        DebugLog.write(
            "settingsPanel.visible=\(win.isVisible) enabled=\(Settings.enabled) widget=\(Settings.quotaWidgetWidth) dock=\(Settings.dockViewportWidth) spacing=\(Settings.dockIconSpacing) music=\(Settings.nowPlayingWidgetWidth)"
        )
    }

    // MARK: - 窗口骨架

    private func makeWindow() -> NSWindow {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 536),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "LumaRow 设置"
        win.titlebarAppearsTransparent = true
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.minSize = NSSize(width: 620, height: 520)

        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        // 整窗 Liquid Glass 底（SDK 旧时回退毛玻璃材质）；root 变为玻璃的 contentView
        let backdrop = GlassSurface.host(content: root)

        // 侧边栏（透明浮层：整窗玻璃底下导航行直接浮在玻璃上，对齐 System Settings；
        // 旧系统回退时为无背景普通视图，不破版）
        let sidebar = NSView()
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(sidebar)

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(icon)
        let appTitle = NSTextField(labelWithString: "LumaRow")
        appTitle.font = .systemFont(ofSize: 14, weight: .semibold)
        appTitle.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(appTitle)

        let navs: [(String, String)] = [("通用", "gearshape"), ("布局", "slider.horizontal.3"), ("歌词", "text.quote"), ("额度", "gauge")]
        for (i, nav) in navs.enumerated() {
            let row = makeNavRow(title: nav.0, icon: nav.1, index: i)
            row.translatesAutoresizingMaskIntoConstraints = false
            sidebar.addSubview(row)
            navRows.append(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 10),
                row.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -10),
                row.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 82 + CGFloat(i) * 38),
                row.heightAnchor.constraint(equalToConstant: 30)
            ])
        }

        // 侧边栏底部 footer：状态 + 版本（成熟产品惯例位置）
        let footerSeparator = AppearanceAwareLine()
        footerSeparator.wantsLayer = true
        footerSeparator.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(footerSeparator)

        statusFooterLabel.font = .systemFont(ofSize: 10)
        statusFooterLabel.textColor = .secondaryLabelColor
        statusFooterLabel.lineBreakMode = .byTruncatingTail
        statusFooterLabel.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(statusFooterLabel)

        versionFooterLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        versionFooterLabel.textColor = .secondaryLabelColor
        versionFooterLabel.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(versionFooterLabel)

        // 内容区（无大标题，页面身份 = 侧边栏选中态）
        tabView.tabViewType = .noTabsNoBorder
        tabView.translatesAutoresizingMaskIntoConstraints = false
        tabView.addTabViewItem(makeTab(id: "general", label: "通用", page: makeGeneralPage()))
        tabView.addTabViewItem(makeTab(id: "layout", label: "布局", page: makeLayoutPage()))
        tabView.addTabViewItem(makeTab(id: "lyrics", label: "歌词", page: makeLyricsPage()))
        tabView.addTabViewItem(makeTab(id: "quota", label: "额度", page: makeQuotaPage()))
        root.addSubview(tabView)

        NSLayoutConstraint.activate([
            sidebar.topAnchor.constraint(equalTo: root.topAnchor),
            sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 176),

            icon.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 12),
            icon.centerYAnchor.constraint(equalTo: appTitle.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 34),
            icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
            appTitle.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 46),
            appTitle.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),

            footerSeparator.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 12),
            footerSeparator.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -12),
            footerSeparator.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -46),
            footerSeparator.heightAnchor.constraint(equalToConstant: 1),

            statusFooterLabel.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 16),
            statusFooterLabel.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -12),
            statusFooterLabel.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -30),

            versionFooterLabel.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 16),
            versionFooterLabel.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -12),

            tabView.topAnchor.constraint(equalTo: root.topAnchor, constant: 40),
            tabView.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 24),
            tabView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            tabView.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14)
        ])

        win.contentView = backdrop

        wireToggles()
        wireLayoutControls()
        selectNav(0)
        return win
    }

    private func makeTab(id: String, label: String, page: NSView) -> NSTabViewItem {
        let item = NSTabViewItem(identifier: id)
        item.label = label
        item.view = page
        return item
    }

    // MARK: - 侧边栏导航（含悬停态）

    private final class NavRowView: NSView {
        var onSelect: (() -> Void)?
        var rowIndex: Int = -1
        private var isSelectedRow = false
        private var isHovered = false
        private var accentColor: NSColor = .controlAccentColor
        private var tracking: NSTrackingArea?
        let iconView = NSImageView()
        let titleLabel = NSTextField(labelWithString: "")

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.cornerRadius = 7
            translatesAutoresizingMaskIntoConstraints = false
            iconView.translatesAutoresizingMaskIntoConstraints = false
            titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            addSubview(iconView)
            addSubview(titleLabel)
            NSLayoutConstraint.activate([
                iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
                titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
                titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
            let click = NSClickGestureRecognizer(target: self, action: #selector(clicked))
            addGestureRecognizer(click)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if tracking == nil {
                tracking = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
                addTrackingArea(tracking!)
            }
        }

        override func mouseEntered(with event: NSEvent) {
            isHovered = true
            applyBackground()
        }

        override func mouseExited(with event: NSEvent) {
            isHovered = false
            applyBackground()
        }

        /// 悬停/选中背景跟随外观刷新（含系统切深浅色时重算）
        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            applyBackground()
        }

        private func applyBackground() {
            if isSelectedRow {
                layer?.backgroundColor = accentColor.cgColor
            } else {
                layer?.backgroundColor = isHovered
                    ? NSColor.labelColor.withAlphaComponent(0.06).cgColor
                    : NSColor.clear.cgColor
            }
        }

        @objc private func clicked() { onSelect?() }

        func setSelected(_ selected: Bool, accent: NSColor) {
            isSelectedRow = selected
            accentColor = accent
            applyBackground()
            titleLabel.textColor = selected ? .white : .labelColor
            iconView.contentTintColor = selected ? .white : .secondaryLabelColor
        }
    }

    private func makeNavRow(title: String, icon: String, index: Int) -> NavRowView {
        let row = NavRowView()
        row.rowIndex = index
        row.iconView.image = tintedSymbol(named: icon, pointSize: 12, color: .secondaryLabelColor)
        row.titleLabel.stringValue = title
        row.onSelect = { [weak self] in self?.selectNav(index) }
        return row
    }

    private func selectNav(_ index: Int) {
        for (i, row) in navRows.enumerated() {
            row.setSelected(i == index, accent: accent)
        }
        tabView.selectTabViewItem(at: index)
        if tabView.selectedTabViewItem?.identifier as? String == "quota" { refreshQuota() }
    }

    // MARK: - 页面构建（分组卡片）

    private func sectionLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        return label
    }

    /// 行：图标 + 文字（或自定义视图）+ 弹性空白 + 附件（开关/按钮）
    private func makeRow(icon: String, title: String? = nil, titleColor: NSColor = .labelColor,
                         custom: NSView? = nil, accessory: NSView? = nil) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView(image: tintedSymbol(named: icon, pointSize: 12, color: accent) ?? NSImage())
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.widthAnchor.constraint(equalToConstant: 18).isActive = true
        row.addArrangedSubview(iconView)
        if let title {
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 13)
            label.textColor = titleColor
            row.addArrangedSubview(label)
        }
        if let custom {
            row.addArrangedSubview(custom)
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)
        if let accessory {
            row.addArrangedSubview(accessory)
        }
        return row
    }

    /// layer 颜色跟随外观变化：cgColor 是一次性快照，设置窗口复用（window ?? makeWindow），
    /// 系统切深浅色后不重绘就会白底白字/黑底黑字。
    private final class AppearanceAwareCard: NSView {
        override var wantsUpdateLayer: Bool { true }
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
        }
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
        override func updateLayer() {
            layer?.cornerRadius = 10
            layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
            layer?.borderWidth = 1
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    private final class AppearanceAwareLine: NSView {
        override var wantsUpdateLayer: Bool { true }
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
        }
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
        override func updateLayer() {
            layer?.backgroundColor = NSColor.separatorColor.cgColor
        }
    }

    /// 行高 36；分隔线从文字起点开始（System Settings 细节）
    private func makeCard(rows: [(NSView, CGFloat)]) -> NSView {
        let card = AppearanceAwareCard()
        card.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 16, bottom: 5, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 5),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -5)
        ])

        for (i, entry) in rows.enumerated() {
            let row = entry.0
            stack.addArrangedSubview(row)
            NSLayoutConstraint.activate([
                row.widthAnchor.constraint(equalTo: stack.widthAnchor),
                row.heightAnchor.constraint(equalToConstant: entry.1)
            ])
            if i < rows.count - 1 {
                let wrapper = NSView()
                wrapper.translatesAutoresizingMaskIntoConstraints = false
                let line = AppearanceAwareLine()
                line.wantsLayer = true
                line.translatesAutoresizingMaskIntoConstraints = false
                wrapper.addSubview(line)
                stack.addArrangedSubview(wrapper)
                NSLayoutConstraint.activate([
                    wrapper.widthAnchor.constraint(equalTo: stack.widthAnchor),
                    wrapper.heightAnchor.constraint(equalToConstant: 1),
                    // 内缩：从图标+间距之后的文字起点开始（图标 18 + 间距 8）
                    line.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 26),
                    line.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
                    line.centerYAnchor.constraint(equalTo: wrapper.centerYAnchor),
                    line.heightAnchor.constraint(equalToConstant: 1)
                ])
            }
        }
        return card
    }

    private func page(_ views: [NSView]) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        views.forEach { stack.addArrangedSubview($0) }
        // 卡片等宽元素填满页面宽度
        for view in views where !(view is NSTextField) {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        let page = NSView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: page.topAnchor, constant: 6),
            stack.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -4),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: page.bottomAnchor, constant: -8)
        ])
        return page
    }

    // MARK: - Pages

    private func makeGeneralPage() -> NSView {
        menuBarIconSwitch.setAccessibilityLabel("菜单栏显示图标")
        enabledSwitch.toolTip = "关闭时同时隐藏菜单栏图标。重新打开 LumaRow 即可进入设置。"
        menuBarIconSwitch.toolTip = "仅在 Dock 开启时显示。隐藏后，从「应用程序」重新打开 LumaRow 即可进入设置。"
        browserControlsSwitch.setAccessibilityLabel("浏览器使用原生触控栏")
        browserControlsSwitch.toolTip = "切到浏览器时显示浏览器的原生按钮，切回其他应用后自动恢复 LumaRow。"
        let permissionsRow = makeRow(icon: "lock.shield", title: "检查切换权限…", titleColor: accent)
        let permGesture = NSClickGestureRecognizer(target: self, action: #selector(checkPermissions))
        permissionsRow.addGestureRecognizer(permGesture)

        let quitRow = makeRow(icon: "power", title: "退出 LumaRow", titleColor: .systemRed)
        let quitGesture = NSClickGestureRecognizer(target: self, action: #selector(quitApp))
        quitRow.addGestureRecognizer(quitGesture)

        return page([
            sectionLabel("Dock 显示"),
            makeCard(rows: [
                (makeRow(icon: "dock.rectangle", title: "在 Touch Bar 上显示 Dock", accessory: enabledSwitch), 31),
                (makeRow(icon: "rectangle.stack", title: "只显示正在运行的 App", accessory: runningOnlySwitch), 31),
                (makeRow(icon: "macwindow", title: "隐藏 Finder", accessory: hideFinderSwitch), 31),
                (makeRow(icon: "trash", title: "显示废纸篓", accessory: showTrashSwitch), 31),
                (makeRow(icon: "slider.horizontal.3", title: "显示系统控制条（音量等）", accessory: showControlStripSwitch), 31),
                (makeRow(icon: "globe", title: "浏览器使用原生触控栏", accessory: browserControlsSwitch), 31)
            ]),
            sectionLabel("触控栏组件"),
            makeCard(rows: [
                (makeRow(icon: "gauge", title: "显示 Codex 额度", accessory: showQuotaSwitch), 31),
                (makeRow(icon: "music.note", title: "显示正在播放（音乐）", accessory: showNowPlayingSwitch), 31)
            ]),
            sectionLabel("系统"),
            makeCard(rows: [
                (makeRow(icon: "menubar.rectangle", title: "菜单栏显示图标", accessory: menuBarIconSwitch), 31),
                (permissionsRow, 31),
                (quitRow, 31)
            ])
        ])
    }

    private func makeLayoutPage() -> NSView {
        musicWidthLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        musicWidthLabel.textColor = .secondaryLabelColor
        layoutValueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        layoutValueLabel.textColor = .secondaryLabelColor
        spacingValueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        spacingValueLabel.textColor = .secondaryLabelColor

        artworkColorsSwitch.setAccessibilityLabel("进度背景跟随专辑封面配色")
        keepLitSwitch.setAccessibilityLabel("播放时保持触控栏亮屏")
        keepLitSwitch.toolTip = hasBrightnessControl
            ? "跟随系统「正在播放」。暂停后恢复自动熄屏，不影响主屏休眠和锁屏。"
            : "此系统版本不支持单独调节触控栏亮度。"
        let lightRow = makeRow(icon: "sun.max", title: "播放时保持触控栏亮屏", accessory: keepLitSwitch)
        let colorRow = makeRow(icon: "paintpalette", title: "进度背景跟随专辑封面配色", accessory: artworkColorsSwitch)
        let stripCard = makeCard(rows: [
            (makeRow(icon: "hand.draw", title: "拖动边缘调整宽度，拖动色块调整位置"), 26),
            (layoutStrip, 44),
            (makeRow(icon: "ruler", custom: layoutValueLabel), 22)
        ])

        let musicRow = makeRow(icon: "music.note", title: "音乐宽度", custom: musicSlider, accessory: musicWidthLabel)
        let spacingRow = makeRow(icon: "arrow.left.and.right", title: "图标间距", custom: spacingSlider, accessory: spacingValueLabel)

        return page([
            sectionLabel("Touch Bar 分区"),
            stripCard,
            sectionLabel("尺寸"),
            makeCard(rows: [(musicRow, 36), (spacingRow, 36)]),
            sectionLabel("音乐"),
            makeCard(rows: [(lightRow, 34), (colorRow, 34)]),
            sectionLabel("在侧边栏的「歌词」中调整无歌词时的宽度、时间偏移和动画。")
        ])
    }

    private func makeLyricsPage() -> NSView {
        for (control, name) in [(showLyricsSwitch, "显示歌词"), (adaptiveLyricsWidthSwitch, "歌词宽度自适应"),
                                (neteaseLyricsSwitch, "网易云音乐备用匹配"), (autoCalibrateSwitch, "歌词自动校准"),
                                (lyricMotionSwitch, "歌词切换动画"), (gamePowerSwitch, "游戏低功耗模式")] {
            control.setAccessibilityLabel(name)
        }
        showLyricsSwitch.toolTip = "优先读取本地 LRC。匹配的歌词和酷狗歌名在本机缓存 30 天。"
        adaptiveLyricsWidthSwitch.toolTip = "切歌时保持当前宽度，确认无歌词后才收窄。"
        autoCalibrateSwitch.toolTip = "根据酷狗实时歌词修正同步时间。手动偏移在此基础上叠加。"
        lyricMotionSwitch.toolTip = "控制换句淡入淡出、间奏音符和宽度过渡。遵循系统的减弱动态效果设置。"
        gamePowerSwitch.toolTip = "前台窗口全屏时，背景光效从每秒 30 帧降至 12 帧。歌词独立计时。"
        compactSlider.minValue = Double(Settings.compactWidthRange.lowerBound)
        compactSlider.isContinuous = true
        compactSlider.target = self
        compactSlider.action = #selector(compactWidthChanged(_:))
        compactSlider.setAccessibilityLabel("无歌词时宽度")
        compactSlider.widthAnchor.constraint(greaterThanOrEqualToConstant: 142).isActive = true
        for label in [compactValue, offsetValue] {
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            label.widthAnchor.constraint(equalToConstant: 56).isActive = true
        }
        compactValue.alignment = .right
        offsetValue.alignment = .center
        for (button, step, label) in [(later, -1, "延后 0.1 秒"), (earlier, 1, "提前 0.1 秒"), (resetOffset, 0, "重置时间偏移")] {
            button.tag = step
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.setAccessibilityLabel(label)
            button.toolTip = label
            button.target = self
            button.action = #selector(adjustOffset(_:))
        }
        let offset = NSStackView(views: [later, offsetValue, earlier, resetOffset])
        offset.spacing = 4
        for label in [lyricsStatusLabel, backupLabel] {
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
        }
        return page([
            sectionLabel("显示与动效"),
            makeCard(rows: [
                (makeRow(icon: "text.quote", title: "显示歌词", accessory: showLyricsSwitch), 32),
                (makeRow(icon: "arrow.left.and.right", title: "歌词宽度自适应", accessory: adaptiveLyricsWidthSwitch), 32),
                (makeRow(icon: "ruler", title: "无歌词时宽度", custom: compactSlider, accessory: compactValue), 32),
                (makeRow(icon: "sparkles", title: "歌词切换动画", accessory: lyricMotionSwitch), 32),
                (makeRow(icon: "gamecontroller", title: "游戏低功耗模式", custom: sectionLabel("全屏时降低背景帧率"), accessory: gamePowerSwitch), 32)
            ]),
            sectionLabel("匹配与同步"),
            makeCard(rows: [
                (makeRow(icon: "music.note.list", title: "网易云音乐备用匹配", accessory: neteaseLyricsSwitch), 32),
                (makeRow(icon: "waveform", title: "歌词自动校准", accessory: autoCalibrateSwitch), 32),
                (makeRow(icon: "clock", title: "歌词时间偏移", custom: sectionLabel("正值提前"), accessory: offset), 34)
            ]),
            sectionLabel("本地未命中时发送歌名和歌手至 LRCLIB。无结果时才查询已开启的备用源。"),
            makeCard(rows: [
                (makeRow(icon: "music.note", title: "当前歌词来源", accessory: lyricsStatusLabel), 30),
                (makeRow(icon: "checkmark.circle", title: "同步歌词备用", accessory: backupLabel), 30)
            ])
        ])
    }

    @objc private func refreshLyricsStatus() {
        let store = NowPlayingStore.shared
        let reason: String?
        if !Settings.showNowPlaying { reason = "请先在「通用」开启音乐" }
        else if !Settings.showLyrics { reason = "歌词已关闭" }
        else if !Settings.enabled { reason = "Dock 已隐藏" }
        else { reason = nil }
        lyricsStatusLabel.stringValue = reason ?? store.lyricSource
        backupLabel.stringValue = reason == nil ? store.backupStatus : "—"
    }

    private func makeQuotaPage() -> NSView {
        quotaRefresh.target = self
        quotaRefresh.action = #selector(refreshQuota)
        quotaRefresh.bezelStyle = .rounded
        quotaUpdated.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        quotaUpdated.textColor = .secondaryLabelColor
        quotaDetails.orientation = .vertical
        quotaDetails.alignment = .leading
        quotaDetails.spacing = 8
        let source = makeRow(icon: "internaldrive", title: "本机 Codex 会话", accessory: quotaRefresh)
        source.toolTip = CodexQuotaReader.sessionsURL.path
        return page([
            sectionLabel("Codex 额度"),
            makeCard(rows: [
                (makeRow(icon: "gauge", title: "显示 Codex 额度", accessory: quotaPageSwitch), 36),
                (source, 36),
                (makeRow(icon: "clock", title: "最近记录", accessory: quotaUpdated), 36)
            ]),
            sectionLabel("使用情况"),
            quotaDetails,
            sectionLabel("每 30 秒检查一次本地记录，额度随 Codex 的使用更新。")
        ])
    }

    @objc private func refreshQuota() {
        CodexQuotaStore.shared.refresh(forceScan: true)
        updateQuotaDetails()
    }

    @objc private func updateQuotaDetails() {
        let state = CodexQuotaStore.shared.state
        quotaRefresh.isEnabled = Settings.showQuotaWidgets
        quotaDetails.arrangedSubviews.forEach { $0.removeFromSuperview() }
        func addCard(_ rows: [(NSView, CGFloat)]) {
            let card = makeCard(rows: rows)
            quotaDetails.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: quotaDetails.widthAnchor).isActive = true
        }
        guard case let .available(quota) = state else {
            quotaUpdated.stringValue = state.message
            let message: String
            switch state {
            case .disabled: message = "打开上方开关后检测 Codex 额度。"
            case .missing, .expired: message = "请在 Codex 中使用一次对话，再点“立即刷新”。"
            case .unreadable: message = "无法读取本机 Codex 会话目录，请检查读取权限。"
            default: message = "正在读取最近一次额度记录…"
            }
            addCard([(makeRow(icon: "info.circle", title: message), 40)])
            return
        }
        let format = DateFormatter()
        format.dateFormat = "M 月 d 日 HH:mm:ss"
        quotaUpdated.stringValue = format.string(from: quota.recordedAt)
        format.dateFormat = "M 月 d 日 HH:mm"
        for limit in quota.windows {
            let progress = NSProgressIndicator()
            progress.style = .bar
            progress.isIndeterminate = false
            progress.minValue = 0
            progress.maxValue = 100
            progress.doubleValue = limit.used
            let remaining = NSTextField(labelWithString: "剩余 \(100 - Int(limit.used.rounded()))%")
            remaining.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            let title = "\(limit.period)额度 · 已用 \(limit.percent)"
            addCard([(makeRow(icon: "chart.pie", title: title, accessory: remaining), 30),
                     (progress, 12),
                     (makeRow(icon: "arrow.clockwise", title: "\(format.string(from: limit.reset)) 重置",
                              titleColor: .secondaryLabelColor), 30)])
        }
    }

    // MARK: - Wiring

    private func wireToggles() {
        for sw in [enabledSwitch, runningOnlySwitch, hideFinderSwitch, showTrashSwitch,
                   showControlStripSwitch, showQuotaSwitch, quotaPageSwitch, showNowPlayingSwitch, showLyricsSwitch, neteaseLyricsSwitch,
                   browserControlsSwitch, artworkColorsSwitch, keepLitSwitch, menuBarIconSwitch, adaptiveLyricsWidthSwitch,
                   autoCalibrateSwitch, lyricMotionSwitch, gamePowerSwitch] {
            sw.target = self
            sw.action = #selector(toggleChanged(_:))
        }
        enabledSwitch.tag = 1
        runningOnlySwitch.tag = 2
        hideFinderSwitch.tag = 3
        showTrashSwitch.tag = 4
        showControlStripSwitch.tag = 5
        showQuotaSwitch.tag = 6
        quotaPageSwitch.tag = 6
        showNowPlayingSwitch.tag = 7
        showLyricsSwitch.tag = 8
        neteaseLyricsSwitch.tag = 9
        browserControlsSwitch.tag = 10
        artworkColorsSwitch.tag = 11
        keepLitSwitch.tag = 12
        menuBarIconSwitch.tag = 13
        adaptiveLyricsWidthSwitch.tag = 14
        autoCalibrateSwitch.tag = 15
        lyricMotionSwitch.tag = 16
        gamePowerSwitch.tag = 17
    }

    private func wireLayoutControls() {
        layoutStrip.translatesAutoresizingMaskIntoConstraints = false
        layoutStrip.onWidgetWidthChanged = { [weak self] key, width, commit in
            self?.applyWidgetWidth(key: key, width: width, present: commit)
        }
        musicSlider.minValue = Double(Settings.nowPlayingWidgetWidthRange.lowerBound)
        musicSlider.isContinuous = true
        musicSlider.target = self
        musicSlider.action = #selector(musicSliderChanged(_:))
        musicSlider.translatesAutoresizingMaskIntoConstraints = false
        musicSlider.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
        musicSlider.setAccessibilityLabel("音乐宽度")
        layoutStrip.onLayoutCommitted = { [weak self] in
            self?.dock?.reloadWidgets()
        }

        spacingSlider.minValue = Double(Settings.dockIconSpacingRange.lowerBound)
        spacingSlider.maxValue = Double(Settings.dockIconSpacingRange.upperBound)
        spacingSlider.isContinuous = true
        spacingSlider.target = self
        spacingSlider.action = #selector(spacingSliderChanged(_:))
        spacingSlider.translatesAutoresizingMaskIntoConstraints = false
        spacingSlider.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
    }

    func syncVisibilitySwitches() {
        let available = TouchBarBridge.isAvailable
        enabledSwitch.isEnabled = available
        enabledSwitch.state = available && Settings.enabled ? .on : .off
        menuBarIconSwitch.isEnabled = Settings.enabled
        menuBarIconSwitch.state = Settings.menuBarIconVisible ? .on : .off
    }

    private func reloadFromSettings() {
        syncVisibilitySwitches()
        runningOnlySwitch.state = Settings.showPinned ? .off : .on
        hideFinderSwitch.state = Settings.hideFinder ? .on : .off
        showTrashSwitch.state = Settings.showTrash ? .on : .off
        showControlStripSwitch.state = Settings.showControlStrip ? .on : .off
        browserControlsSwitch.state = Settings.browserControls ? .on : .off
        artworkColorsSwitch.state = Settings.artworkColors ? .on : .off
        artworkColorsSwitch.isEnabled = Settings.showNowPlaying
        keepLitSwitch.state = hasBrightnessControl && Settings.keepTouchBarLit ? .on : .off
        keepLitSwitch.isEnabled = hasBrightnessControl && Settings.showNowPlaying
        showQuotaSwitch.state = Settings.showQuotaWidgets ? .on : .off
        quotaPageSwitch.state = showQuotaSwitch.state
        showNowPlayingSwitch.state = Settings.showNowPlaying ? .on : .off

        updateQuotaDetails()
        showLyricsSwitch.state = Settings.showLyrics ? .on : .off
        showLyricsSwitch.isEnabled = Settings.showNowPlaying
        adaptiveLyricsWidthSwitch.state = Settings.adaptiveLyricsWidth ? .on : .off
        adaptiveLyricsWidthSwitch.isEnabled = Settings.showNowPlaying && Settings.showLyrics
        neteaseLyricsSwitch.state = Settings.neteaseLyrics ? .on : .off
        neteaseLyricsSwitch.isEnabled = Settings.showNowPlaying && Settings.showLyrics
        autoCalibrateSwitch.state = Settings.autoCalibrateLyrics ? .on : .off
        lyricMotionSwitch.state = Settings.animateLyrics ? .on : .off
        gamePowerSwitch.state = Settings.gamePowerSaving ? .on : .off
        autoCalibrateSwitch.isEnabled = Settings.showNowPlaying && Settings.showLyrics
        lyricMotionSwitch.isEnabled = autoCalibrateSwitch.isEnabled
        gamePowerSwitch.isEnabled = Settings.showNowPlaying
        refreshLyricsStatus()
        spacingSlider.doubleValue = Double(Settings.dockIconSpacing)
        refreshValueLabels()

        statusFooterLabel.stringValue = "触控栏模式：\(TouchBarSetup.modeDescription)"
        versionFooterLabel.stringValue = AppVersion.detailLine
    }

    private func refreshValueLabels() {
        let quota = Settings.showQuotaWidgets ? Settings.quotaWidgetWidth : 0
        let music = Settings.showNowPlaying ? Settings.nowPlayingWidgetWidth : 0
        let withLyrics = Settings.showLyrics && Settings.showNowPlaying
        let musicLabel = withLyrics && Settings.adaptiveLyricsWidth ? "音乐（有歌词）" : "音乐"
        layoutValueLabel.stringValue = "额度 \(quota)pt · \(musicLabel) \(music)pt · Dock \(Settings.dockViewportWidth)pt"
        if withLyrics && !Settings.adaptiveLyricsWidth {
            layoutValueLabel.stringValue += " · 歌词优先整句显示"
        }
        spacingValueLabel.stringValue = "\(Settings.dockIconSpacing)pt"
        musicSlider.minValue = Double(Settings.musicWidthMinimum)
        musicSlider.maxValue = Double(Settings.musicWidthLimit)
        musicSlider.doubleValue = Double(Settings.nowPlayingWidgetWidth)
        musicWidthLabel.stringValue = "\(Settings.nowPlayingWidgetWidth)pt"
        compactSlider.maxValue = max(compactSlider.minValue, Double(min(Settings.compactWidthRange.upperBound, Settings.nowPlayingWidgetWidth)))
        compactSlider.doubleValue = min(compactSlider.maxValue, Double(Settings.compactMusicWidth))
        compactSlider.isEnabled = withLyrics && Settings.adaptiveLyricsWidth
        compactValue.stringValue = "\(Int(compactSlider.doubleValue)) pt"
        let steps = Settings.lyricOffsetSteps
        offsetValue.stringValue = steps == 0 ? "0.0 秒" : String(format: "%+.1f 秒", Double(steps) / 10)
        earlier.isEnabled = withLyrics && steps < Settings.offsetRange.upperBound
        later.isEnabled = withLyrics && steps > Settings.offsetRange.lowerBound
        resetOffset.isEnabled = withLyrics && steps != 0
        layoutStrip.needsDisplay = true
        layoutStrip.window?.invalidateCursorRects(for: layoutStrip)
    }

    private func applyWidgetWidth(key: String, width: CGFloat, present: Bool) {
        if key == "nowplaying" {
            Settings.nowPlayingWidgetWidth = Int(width.rounded())
        } else if key == "quotas" {
            Settings.quotaWidgetWidth = Int(width.rounded())
        }
        refreshValueLabels()
        dock?.applyWidthsFromSettings(present: present)
    }

    @objc private func musicSliderChanged(_ sender: NSSlider) {
        applyWidgetWidth(key: "nowplaying", width: CGFloat(sender.doubleValue),
                         present: NSApp.currentEvent?.type != .leftMouseDragged)
    }

    @objc private func compactWidthChanged(_ sender: NSSlider) {
        Settings.compactMusicWidth = Int(sender.doubleValue.rounded())
        refreshValueLabels()
        dock?.applyWidthsFromSettings(present: NSApp.currentEvent?.type != .leftMouseDragged)
    }

    @objc private func adjustOffset(_ sender: NSButton) {
        Settings.lyricOffsetSteps = sender.tag == 0 ? 0 : Settings.lyricOffsetSteps + sender.tag
        refreshValueLabels()
        dock?.applyLyricSettings()
    }

    @objc private func spacingSliderChanged(_ sender: NSSlider) {
        Settings.dockIconSpacing = Int(sender.doubleValue.rounded())
        refreshValueLabels()
        dock?.applyIconSpacingFromSettings()
    }

    @objc private func toggleChanged(_ sender: NSSwitch) {
        switch sender.tag {
        case 1:
            onDockEnabledChanged?(sender.state == .on)
        case 2:
            Settings.showPinned = sender.state != .on
            dock?.reloadFromSettings()
        case 3:
            Settings.hideFinder = sender.state == .on
            dock?.reloadFromSettings()
        case 4:
            Settings.showTrash = sender.state == .on
            dock?.reloadFromSettings()
        case 5:
            Settings.showControlStrip = sender.state == .on
            dock?.reloadLayout()
        case 6:
            Settings.showQuotaWidgets = sender.state == .on
            dock?.reloadWidgets()
        case 7:
            Settings.showNowPlaying = sender.state == .on
            dock?.reloadWidgets()
        case 8:
            Settings.showLyrics = sender.state == .on
            dock?.reloadWidgets()
        case 9:
            Settings.neteaseLyrics = sender.state == .on
            dock?.reloadWidgets()
        case 10:
            Settings.browserControls = sender.state == .on
            dock?.reloadLayout()
        case 11:
            Settings.artworkColors = sender.state == .on
            dock?.reloadWidgets()
        case 12:
            Settings.keepTouchBarLit = sender.state == .on
            dock?.reloadWidgets()
        case 13:
            Settings.showMenuBarIcon = sender.state == .on
            onMenuBarIconChanged?()
        case 14:
            Settings.adaptiveLyricsWidth = sender.state == .on
            dock?.applyWidthsFromSettings(present: true)
        case 15:
            Settings.autoCalibrateLyrics = sender.state == .on
            dock?.applyLyricSettings()
        case 16:
            Settings.animateLyrics = sender.state == .on
            dock?.applyLyricSettings()
        case 17:
            Settings.gamePowerSaving = sender.state == .on
            dock?.refreshMusicPresentation()
        default:
            break
        }
        reloadFromSettings()
    }

    @objc private func checkPermissions() {
        AppSwitcher.promptAccessibilityIfNeeded()
        let status = AppSwitcher.permissionStatus()
        DebugLog.write("permissions ax=\(status.ax) automation=\(status.automation) detail=\(status.detail)")

        let sky = SkyLightBridge.isAvailable
        let alert = NSAlert()
        alert.messageText = "权限状态"
        alert.informativeText = """
        自动化(System Events): \(status.automation ? "已开启" : "未开启")
        跨桌面接口(SkyLight): \(sky ? "可用" : "不可用")
        辅助功能: \(status.ax ? "已开启" : "未开启") ← 恢复最小化窗口必需

        未开启时请到 系统设置 → 隐私与安全性 勾选 LumaRow。
        """
        alert.alertStyle = status.automation && sky && status.ax ? .informational : .warning
        alert.addButton(withTitle: "好")
        if status.automation && sky && status.ax {
            alert.addButton(withTitle: "打开隐私设置")
        }
        if let window {
            alert.beginSheetModal(for: window) { resp in
                if resp == .alertSecondButtonReturn {
                    self.openPrivacySettings()
                }
            }
        } else {
            let resp = alert.runModal()
            if resp == .alertSecondButtonReturn {
                self.openPrivacySettings()
            }
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    private func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - Layout strip

/// 每个组件朝向 Dock 的一侧都可拖动调宽，拖动色块本身则调整顺序。
final class TouchBarLayoutStripView: NSView {
    var onWidgetWidthChanged: ((String, CGFloat, Bool) -> Void)?
    /// 拖拽落定（顺序或左右侧变化）后回调，Touch Bar 立即重排
    var onLayoutCommitted: (() -> Void)?

    private let handleWidth: CGFloat = 8

    private enum DragMode {
        case none
        case resize(key: String, initial: CGFloat, originX: CGFloat, direction: CGFloat)
        case chip(key: String, cursorX: CGFloat)
    }

    private var dragMode: DragMode = .none
    /// 拖拽中的落点预览：side + 插入序号
    private var dropPreview: (side: String, index: Int)?

    override var isFlipped: Bool { true }

    private var contentWidth: CGFloat { CGFloat(Settings.dockContentWidth) }
    private var scale: CGFloat { max(1, bounds.width - 2) / max(contentWidth, 1) }

    private struct Chip {
        let key: String
        let name: String
        let width: CGFloat
        let color: NSColor
    }

    /// 当前展示的组件芯片（按启用状态 + 设置顺序）
    private var chips: [Chip] {
        var list: [Chip] = []
        if Settings.showQuotaWidgets {
            list.append(Chip(key: "quotas", name: "额度", width: CGFloat(Settings.quotaWidgetWidth), color: .systemBlue))
        }
        if Settings.showNowPlaying {
            list.append(Chip(key: "nowplaying", name: "音乐", width: CGFloat(Settings.nowPlayingWidgetWidth), color: .systemPurple))
        }
        return Settings.orderedWidgetKeys(list.map(\.key)).compactMap { key in list.first { $0.key == key } }
    }

    // MARK: - 布局几何

    private struct ChipRect {
        let chip: Chip
        let rect: NSRect
        let side: String
    }

    /// 当前（或预览态）的芯片矩形 + Dock 区；拖拽中的芯片从原区抽出。
    private func geometry() -> (chips: [ChipRect], dockRect: NSRect) {
        let inner = bounds.insetBy(dx: 1, dy: 4)
        let height = inner.height

        var visible = chips
        if case let .chip(key, _) = dragMode {
            visible = visible.filter { $0.key != key }
        }

        // 芯片总宽超限（挤压 Dock）时按比例压缩绘制宽度，避免画布溢出
        let totalPt = visible.reduce(CGFloat(0)) { $0 + $1.width }
        let availablePt = contentWidth - CGFloat(Settings.dockMinWidth)
        let chipScale = totalPt > availablePt ? availablePt / max(totalPt, 1) : 1

        var leftRects: [ChipRect] = []
        var rightRects: [ChipRect] = []
        for chip in visible {
            let side = Settings.widgetSide(for: chip.key)
            let rect = NSRect(x: 0, y: 0, width: chip.width * scale * chipScale, height: height)
            if side == "right" { rightRects.append(ChipRect(chip: chip, rect: rect, side: side)) }
            else { leftRects.append(ChipRect(chip: chip, rect: rect, side: side)) }
        }

        // 从左往右摆放
        var x = inner.minX
        for index in leftRects.indices {
            var rect = leftRects[index].rect
            rect.origin.x = x
            rect.origin.y = inner.minY
            leftRects[index] = ChipRect(chip: leftRects[index].chip, rect: rect, side: "left")
            x += rect.width
        }
        let leftEnd = x

        var rightStart = inner.maxX
        for index in rightRects.indices.reversed() {
            var rect = rightRects[index].rect
            rect.origin.x = rightStart - rect.width
            rect.origin.y = inner.minY
            rightRects[index] = ChipRect(chip: rightRects[index].chip, rect: rect, side: "right")
            rightStart = rect.origin.x
        }

        let dockRect = NSRect(x: leftEnd, y: inner.minY, width: max(0, rightStart - leftEnd), height: height)

        return (leftRects + rightRects, dockRect)
    }

    private func handle(for chip: ChipRect) -> NSRect {
        let edge = chip.side == "right" ? chip.rect.minX : chip.rect.maxX
        return NSRect(x: edge - handleWidth / 2, y: chip.rect.minY,
                      width: handleWidth, height: chip.rect.height)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        for chip in geometry().chips {
            addCursorRect(handle(for: chip).insetBy(dx: -4, dy: 0), cursor: .resizeLeftRight)
        }
    }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let inner = bounds.insetBy(dx: 1, dy: 4)
        let (chipRects, dockRect) = geometry()

        // 三区背景
        let leftZoneWidth = chipRects.filter { $0.side == "left" }.reduce(CGFloat(0)) { $0 + $1.rect.width }
        let rightZoneWidth = chipRects.filter { $0.side == "right" }.reduce(CGFloat(0)) { $0 + $1.rect.width }
        NSColor.systemBlue.withAlphaComponent(0.14).setFill()
        NSRect(x: inner.minX, y: inner.minY, width: leftZoneWidth, height: inner.height).fill()
        NSColor.systemPurple.withAlphaComponent(0.14).setFill()
        NSRect(x: dockRect.maxX, y: inner.minY, width: rightZoneWidth, height: inner.height).fill()
        NSColor.systemGray.withAlphaComponent(0.20).setFill()
        dockRect.fill()

        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.labelColor.withAlphaComponent(0.85)
        ]
        if dockRect.width > 60 {
            ("Dock（顶满）" as NSString).draw(
                at: NSPoint(x: dockRect.midX - 28, y: dockRect.midY - 7),
                withAttributes: labelAttrs
            )
        }
        // 芯片
        for chipRect in chipRects {
            drawChip(chipRect.chip, in: chipRect.rect, dimmed: false)
        }

        // 拖拽中的芯片幽灵 + 落点指示
        if case let .chip(key, cursorX) = dragMode,
           let dragged = chips.first(where: { $0.key == key }) {
            let ghostWidth = dragged.width * scale
            let ghostRect = NSRect(x: cursorX - ghostWidth / 2, y: inner.minY + 2, width: ghostWidth, height: inner.height - 4)
            drawChip(dragged, in: ghostRect, dimmed: false)

            if let preview = dropPreview {
                let x = insertionLineX(preview: preview, dragged: dragged, geometry: (chipRects, dockRect))
                NSColor.controlAccentColor.withAlphaComponent(0.9).setFill()
                NSRect(x: x - 1.5, y: inner.minY + 2, width: 3, height: inner.height - 4).fill()
            }
        }

        if case .chip = dragMode { return }
        for chip in chipRects {
            let grip = handle(for: chip).insetBy(dx: 1, dy: 5)
            NSColor.labelColor.withAlphaComponent(0.68).setFill()
            NSBezierPath(roundedRect: grip, xRadius: 3, yRadius: 3).fill()
        }

        let path = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
        NSColor.separatorColor.setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    private func drawChip(_ chip: Chip, in rect: NSRect, dimmed: Bool) {
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 1.5, dy: 2), xRadius: 5, yRadius: 5)
        chip.color.withAlphaComponent(dimmed ? 0.35 : 0.55).setFill()
        path.fill()
        chip.color.withAlphaComponent(0.9).setStroke()
        path.lineWidth = 1
        path.stroke()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(dimmed ? 0.6 : 0.95)
        ]
        let size = (chip.name as NSString).size(withAttributes: attrs)
        if rect.width >= size.width + 6 {
            (chip.name as NSString).draw(
                at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2),
                withAttributes: attrs
            )
        }
    }

    /// 落点指示线的 x：按预览插入位置计算（芯片已被抽出的几何）
    private func insertionLineX(
        preview: (side: String, index: Int),
        dragged: Chip,
        geometry: ([ChipRect], NSRect)
    ) -> CGFloat {
        let (chipRects, dockRect) = geometry
        let innerMinX = bounds.insetBy(dx: 1, dy: 4).minX
        let zone = chipRects.filter { $0.side == preview.side }
        if preview.index == 0 {
            return zone.first?.rect.minX ?? (preview.side == "left" ? innerMinX : dockRect.maxX)
        }
        if preview.index >= zone.count {
            return preview.side == "left" ? dockRect.minX : (zone.last?.rect.maxX ?? dockRect.maxX)
        }
        return zone[preview.index].rect.minX
    }

    // MARK: - 交互

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let chipRects = geometry().chips
        if let hit = chipRects.first(where: { handle(for: $0).insetBy(dx: -4, dy: 0).contains(point) }) {
            dragMode = .resize(key: hit.chip.key, initial: hit.chip.width, originX: point.x,
                               direction: hit.side == "right" ? -1 : 1)
            return
        }
        if let hit = chipRects.first(where: { $0.rect.insetBy(dx: -2, dy: 0).contains(point) }) {
            dragMode = .chip(key: hit.chip.key, cursorX: point.x)
            dropPreview = computeDrop(at: point)
            needsDisplay = true
            return
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        switch dragMode {
        case .resize:
            update(from: event, commit: false)
        case let .chip(key, _):
            dragMode = .chip(key: key, cursorX: point.x)
            dropPreview = computeDrop(at: point)
            needsDisplay = true
        case .none:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        switch dragMode {
        case .resize:
            update(from: event, commit: true)
            dragMode = .none
        case let .chip(key, _):
            let point = convert(event.locationInWindow, from: nil)
            commitChipDrag(key: key, at: point)
            dragMode = .none
            dropPreview = nil
            needsDisplay = true
        case .none:
            break
        }
    }

    /// 鼠标 x → 落点（侧 + 插入序号）；拖拽芯片过 Dock 区中线即换侧，仅拖拽中生效，不会误触发调宽。
    private func computeDrop(at point: CGPoint) -> (side: String, index: Int)? {
        guard case .chip = dragMode else { return nil }
        let (chipRects, dockRect) = geometry()
        let side: String = point.x < dockRect.midX ? "left" : "right"
        let zone = chipRects.filter { $0.side == side }
        var index = 0
        for chipRect in zone {
            if point.x > chipRect.rect.midX { index += 1 }
        }
        return (side, index)
    }

    private func commitChipDrag(key: String, at point: CGPoint) {
        guard let drop = computeDrop(at: point) else { return }
        var leftKeys = chips.filter { Settings.widgetSide(for: $0.key) != "right" && $0.key != key }.map(\.key)
        var rightKeys = chips.filter { Settings.widgetSide(for: $0.key) == "right" && $0.key != key }.map(\.key)
        if drop.side == "left" {
            leftKeys.insert(key, at: min(drop.index, leftKeys.count))
        } else {
            rightKeys.insert(key, at: min(drop.index, rightKeys.count))
        }

        Settings.saveWidgetOrder(leftKeys + rightKeys)
        Settings.setWidgetSide(drop.side == "left" ? "left" : "right", for: key)
        window?.invalidateCursorRects(for: self)
        onLayoutCommitted?()
    }

    private func update(from event: NSEvent, commit: Bool) {
        let point = convert(event.locationInWindow, from: nil)
        guard case let .resize(key, initial, originX, direction) = dragMode else { return }
        let width = initial + (point.x - originX) * direction / scale
        onWidgetWidthChanged?(key, width, commit)
        needsDisplay = true
    }
}
