import AppKit

/// 只显示 Codex。点按可打开额度详情，未检测到记录时也保留可见的入口。
final class QuotaBoardWidget: NSObject, TouchBarWidget {
    let id = NSTouchBarItem.Identifier("io.lumarow.mac.widget.quotas")
    var isEnabled: Bool { Settings.showQuotaWidgets }
    var contentView: NSView? { viewport }

    private let viewport = FixedWidthTouchBarView()
    private let chip = CodexQuotaChip()
    private var timer: Timer?
    private lazy var item: NSCustomTouchBarItem = {
        let item = NSCustomTouchBarItem(identifier: id)
        item.view = viewport
        return item
    }()

    init(onTap: @escaping () -> Void) {
        super.init()
        viewport.addSubview(chip)
        chip.autoresizingMask = [.width, .height]
        chip.onTap = onTap
        chip.setAccessibilityLabel("查看 Codex 额度")
        NotificationCenter.default.addObserver(self, selector: #selector(updateChip),
            name: CodexQuotaStore.didChange, object: nil)
    }

    func start() { reload() }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func reload() {
        applyLayout()
        if !isEnabled {
            stop()
            CodexQuotaStore.shared.refresh()
        } else if timer == nil {
            CodexQuotaStore.shared.refresh()
            let clock = Timer(timeInterval: 30, repeats: true) { _ in CodexQuotaStore.shared.refresh() }
            timer = clock
            RunLoop.main.add(clock, forMode: .common)
        }
    }

    @objc private func updateChip() {
        chip.stateInfo = CodexQuotaStore.shared.state
    }

    func applyLayout() {
        viewport.fixedWidth = CGFloat(Settings.quotaWidgetWidth)
        viewport.setFrameSize(viewport.intrinsicContentSize)
        viewport.invalidateIntrinsicContentSize()
        chip.frame = viewport.bounds
        chip.needsDisplay = true
    }

    func makeItem() -> NSTouchBarItem {
        applyLayout()
        return item
    }
}

private final class CodexQuotaChip: WidgetButton {
    var stateInfo: CodexQuotaState = .loading {
        didSet { needsDisplay = true }
    }

    private static let resetDate: DateFormatter = {
        let format = DateFormatter()
        format.dateFormat = "M/d HH:mm"
        return format
    }()

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.withAlphaComponent(isHighlighted ? 0.26 : 0.12).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        let accent = NSColor(calibratedRed: 0.42, green: 0.88, blue: 0.76, alpha: 1)
        var heading = "Codex"
        var detail = stateInfo.message
        var windows: [CodexQuota.Window] = []
        if case let .available(quota) = stateInfo {
            windows = quota.windows
            if bounds.width >= 185, let first = windows.first {
                heading += "   \(Self.resetDate.string(from: first.reset)) 重置"
            }
            if bounds.width < 160, windows.count == 2 {
                // NSButton 的坐标从上往下，第一行显示与外圈对应的周期。
                detail = windows[0].usageText
                heading = windows[1].usageText
            } else {
                detail = windows.map(\.usageText).joined(separator: "  ")
            }
        }
        let center = NSPoint(x: 15, y: bounds.midY)
        for index in 0..<max(1, windows.count) {
            let radius = CGFloat(9 - 4 * index)
            let ring = NSBezierPath()
            ring.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
            ring.lineWidth = 2.5
            NSColor.white.withAlphaComponent(0.18).setStroke()
            ring.stroke()
            guard index < windows.count, windows[index].used > 0 else { continue }
            let used = windows[index].used
            let progress = NSBezierPath()
            progress.appendArc(withCenter: center, radius: radius, startAngle: 90,
                               endAngle: 90 - 3.6 * used, clockwise: true)
            progress.lineWidth = 2.5
            progress.lineCapStyle = .round
            let color = used >= 80 ? NSColor.systemRed : (used >= 60 ? .systemOrange : accent)
            color.withAlphaComponent(index == 0 ? 1 : 0.75).setStroke()
            progress.stroke()
        }
        let label = heading as NSString
        let text = detail as NSString
        let width = bounds.width - 32
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        let size = min(10, 10 * width / max(1, text.size(withAttributes: [.font: font]).width))
        label.draw(at: NSPoint(x: 29, y: 15), withAttributes: [
            .font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: accent
        ])
        text.draw(at: NSPoint(x: 29, y: 2), withAttributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium),
            .foregroundColor: NSColor.white
        ])
    }
}
