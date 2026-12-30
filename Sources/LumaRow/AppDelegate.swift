import AppKit
import ApplicationServices

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private weak var statusToggleItem: NSMenuItem?
    private let dock = LumaRowController()
    private lazy var settingsPanel: SettingsPanelController = {
        let panel = SettingsPanelController(dock: dock)
        panel.onDockEnabledChanged = { [weak self] enabled in self?.setDockEnabled(enabled) }
        panel.onMenuBarIconChanged = { [weak self] in self?.updateStatusItem() }
        return panel
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !ensureSingleInstance() {
            NSApp.terminate(nil)
            return
        }

        Settings.registerDefaults()
        updateStatusItem()

        if !TouchBarBridge.isAvailable {
            showAlert(
                title: "无法使用 Touch Bar 接口",
                message: "当前系统找不到 Touch Bar 私有接口，Dock 无法显示。请确认本机带有 Touch Bar。"
            )
        } else if TouchBarSetup.modeHidesDock {
            showAlert(
                title: "系统触控栏模式会挡住 Dock",
                message: "当前设置为「\(TouchBarSetup.modeDescription)」。\n请到 系统设置 → 键盘 → 触控栏显示，改为「App 控制」或「展开的控制条」，然后重新打开本应用。"
            )
        }

        dock.onQuotaTap = { [weak self] in self?.settingsPanel.show(quota: true) }
        dock.start()
        AppSwitcher.ensurePermissions()
        if !Settings.menuBarIconVisible { showSettings() }

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("io.lumarow.mac.debug.switch"),
            object: nil,
            queue: .main
        ) { note in
            let bundleID = (note.userInfo?["bundleID"] as? String) ?? "com.apple.finder"
            DebugLog.write("debug.notification bundleID=\(bundleID)")
            _ = AppSwitcher.launch(bundleIdentifier: bundleID, fallbackURL: nil)
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("io.lumarow.mac.debug.probe-close"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.dock.debugProbeCloseControls()
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("io.lumarow.mac.debug.simulate-fn-cycle"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.dock.debugSimulateFnCycleAndProbe()
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("io.lumarow.mac.debug.show-settings"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.showSettings()
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("io.lumarow.mac.debug.long-press"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.dock.debugSimulateLongPressActions()
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("io.lumarow.mac.debug.probe-widgets"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.dock.debugProbeWidgets()
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("io.lumarow.mac.debug.probe-dock"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.dock.debugProbeDock()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        dock.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    private func updateStatusItem() {
        guard Settings.menuBarIconVisible else {
            if let item = statusItem { NSStatusBar.system.removeStatusItem(item) }
            statusItem = nil
            statusMenu = nil
            return
        }
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            // 菜单栏保留应用图标的 L 与三根音量柱，使用系统模板色。
            let icon = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
                NSColor.black.setFill()
                func stroke(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
                    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: width, height: height),
                                 xRadius: 1.1, yRadius: 1.1).fill()
                }
                stroke(1, 2, 2.5, 14)
                stroke(1, 2, 16, 2.5)
                stroke(6, 7, 2, 5)
                stroke(10, 7, 2, 9)
                stroke(14, 7, 2, 4)
                return true
            }
            icon.isTemplate = true
            icon.accessibilityDescription = "LumaRow"
            button.image = icon
            button.toolTip = "点击打开 LumaRow 设置，右键显示菜单"
            button.target = self
            button.action = #selector(statusIconClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        let menu = NSMenu()
        let toggle = NSMenuItem(title: "隐藏 Dock", action: #selector(toggleDockFromMenu), keyEquivalent: "h")
        toggle.target = self
        menu.addItem(toggle)
        statusToggleItem = toggle
        let settings = NSMenuItem(title: "设置…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出 LumaRow", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
        menu.delegate = self
        statusMenu = menu
        statusItem = item
    }

    @objc private func statusIconClicked(_ button: NSStatusBarButton) {
        if let event = NSApp.currentEvent,
           event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            let y = button.isFlipped ? button.bounds.maxY : button.bounds.minY
            statusMenu?.popUp(positioning: nil, at: NSPoint(x: 0, y: y), in: button)
        } else {
            showSettings()
        }
    }

    /// 菜单弹出前同步开关文案（设置面板/菜单栏两侧改的都能反映）
    func menuNeedsUpdate(_ menu: NSMenu) {
        statusToggleItem?.title = Settings.enabled ? "隐藏 Dock" : "显示 Dock"
    }

    @objc private func toggleDockFromMenu() {
        setDockEnabled(!Settings.enabled)
    }

    private func setDockEnabled(_ enabled: Bool) {
        Settings.enabled = enabled
        updateStatusItem()
        settingsPanel.syncVisibilitySwitches()
        if enabled { dock.start() } else { dock.stop() }
        DebugLog.write("dock.enabled=\(enabled) menuBarIcon=\(statusItem != nil)")
    }

    @objc private func showSettings() {
        DebugLog.write("settingsPanel.show")
        settingsPanel.show()
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    private func ensureSingleInstance() -> Bool {
        let bundleID = Bundle.main.bundleIdentifier ?? "io.lumarow.mac"
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        if let other = running.first {
            other.activate(options: [.activateIgnoringOtherApps])
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name("io.lumarow.mac.debug.show-settings"),
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
            return false
        }
        return true
    }
}
