import AppKit

/// 通用 Touch Bar 小部件协议。
protocol TouchBarWidget: AnyObject {
    var id: NSTouchBarItem.Identifier { get }
    /// 设置里用于排序 / 定位的短 key（如 "quotas"、"nowplaying"）。
    var widgetKey: String { get }
    var isEnabled: Bool { get }
    func start()
    func stop()
    func reload()
    /// 仅按 Settings 重排宽度；默认等同 reload。
    func applyLayout()
    func makeItem() -> NSTouchBarItem
    /// item 的内容视图，供黑屏自检走父视图链检查容器状态；无法提供时返回 nil（跳过检查）。
    var contentView: NSView? { get }
}

extension TouchBarWidget {
    func applyLayout() { reload() }
    var contentView: NSView? { nil }

    /// 默认从 identifier 末段推导，避免每个实现都重复声明。
    var widgetKey: String {
        id.rawValue.split(separator: ".").last.map(String.init) ?? id.rawValue
    }
}

/// 组装已启用小部件，按 Settings 顺序排在 Dock 左侧或右侧。
final class WidgetHost {
    private(set) var widgets: [TouchBarWidget]
    var onStripNeedsUpdate: (() -> Void)?

    init(widgets: [TouchBarWidget]) {
        self.widgets = widgets
    }

    func start() {
        widgets.forEach { $0.start() }
    }

    func stop() {
        widgets.forEach { $0.stop() }
    }

    func reloadSettings() {
        widgets.forEach { $0.reload() }
        onStripNeedsUpdate?()
    }

    /// 只同步布局宽度，不触发额度文件读取（拖动分隔条时用）。
    func applyLayout() {
        widgets.forEach { $0.applyLayout() }
    }

    /// 按用户设置排序（未设置的按注册顺序接尾）。
    private func orderedWidgets() -> [TouchBarWidget] {
        let order = Settings.orderedWidgetKeys(widgets.map(\.widgetKey))
        return order.compactMap { key in widgets.first { $0.widgetKey == key } }
    }

    /// Dock 左侧小部件 identifiers（按设置顺序）。
    func leadingIdentifiers() -> [NSTouchBarItem.Identifier] {
        orderedWidgets().filter { $0.isEnabled && Settings.widgetSide(for: $0.widgetKey) != "right" }.map(\.id)
    }

    /// Dock 右侧（系统控制条前）小部件 identifiers（按设置顺序）。
    func trailingIdentifiers() -> [NSTouchBarItem.Identifier] {
        orderedWidgets().filter { $0.isEnabled && Settings.widgetSide(for: $0.widgetKey) == "right" }.map(\.id)
    }

    func makeItem(for identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        widgets.first(where: { $0.id == identifier })?.makeItem()
    }

    /// 注册的 widget key（按当前设置顺序），供设置面板构建排序 UI。
    func registeredWidgetKeys() -> [String] {
        orderedWidgets().map(\.widgetKey)
    }

    func debugSnapshot() -> String {
        orderedWidgets().map { w in
            let view = w.contentView
            let width = Int(view?.bounds.width ?? 0)
            let visible = view?.window != nil && view?.isHiddenOrHasHiddenAncestor == false
            return "\(w.widgetKey):enabled=\(w.isEnabled) side=\(Settings.widgetSide(for: w.widgetKey)) width=\(width) visible=\(visible)"
        }.joined(separator: ",")
    }
}

/// 向 NSTouchBar 报告固定 intrinsic 宽度，避免 item 被拉满。
/// 系统 remount 后常把 frame 清成 0，这里拒绝零尺寸并在 layout 时回调同步子视图。
class FixedWidthTouchBarView: NSView {
    var fixedWidth: CGFloat = 200
    var fixedHeight: CGFloat = 30
    var onLayout: (() -> Void)?

    override var intrinsicContentSize: NSSize {
        NSSize(width: fixedWidth, height: fixedHeight)
    }

    override var frame: NSRect {
        get { super.frame }
        set {
            var next = newValue
            if next.width <= 1 { next.size.width = fixedWidth }
            if next.height <= 1 { next.size.height = fixedHeight }
            super.frame = next
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let width = newSize.width > 1 ? newSize.width : fixedWidth
        let height = newSize.height > 1 ? newSize.height : fixedHeight
        super.setFrameSize(NSSize(width: width, height: height))
    }

    override func layout() {
        if bounds.width <= 1 || bounds.height <= 1 {
            super.setFrameSize(NSSize(width: fixedWidth, height: fixedHeight))
        }
        super.layout()
        onLayout?()
    }
}

/// 原生按钮保留鼠标和辅助功能操作。Touch Bar 直接触摸只在抬起时派发一次。
class WidgetButton: NSButton {
    var onTap: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title = ""
        isBordered = false
        imagePosition = .imageOnly
        allowedTouchTypes = [.direct]
        target = self
        action = #selector(tapped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func tapped() { onTap?() }

    override func touchesBegan(with event: NSEvent) {
        isHighlighted = true
    }

    override func touchesMoved(with event: NSEvent) {
        if let touch = event.touches(for: self).first, !bounds.contains(touch.location(in: self)) {
            isHighlighted = false
        }
    }

    override func touchesEnded(with event: NSEvent) {
        let fire = isHighlighted
        isHighlighted = false
        if fire { tapped() }
    }

    override func touchesCancelled(with event: NSEvent) { isHighlighted = false }
}
