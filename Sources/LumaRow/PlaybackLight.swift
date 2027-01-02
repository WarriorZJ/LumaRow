import AppKit
import IOKit

/// 只操作 Touch Bar 的临时空闲档位，保留用户设置的亮度和系统的自动调光。
protocol TouchBarDimming {
    var step: Int { get }
    func setStep(_ step: Int) -> Bool
}

final class TouchBarBrightness: TouchBarDimming {
    private typealias ReadID = @convention(c) (AnyObject, Selector) -> Int32
    private typealias Read = @convention(c) (AnyObject, Selector) -> Int
    private typealias Write = @convention(c) (AnyObject, Selector, Int, Float) -> Bool

    private static let framework = dlopen("/System/Library/PrivateFrameworks/DFRBrightness.framework/DFRBrightness", RTLD_NOW)
    private let client: NSObject
    private let displayID = NSSelectorFromString("getDFRDisplayID")
    private let get = NSSelectorFromString("getDimmingStep")
    private let set = NSSelectorFromString("dimToStep:withPeriod:")
    private let readID: ReadID
    private let read: Read
    private let write: Write

    init?() {
        // 私有接口的签名可能随 macOS 变化，不匹配时不写入任何亮度状态。
        guard Self.framework != nil,
              let type = NSClassFromString("DFRBrightnessClient") as? NSObject.Type else { return nil }
        func method(_ selector: Selector, _ signature: String) -> IMP? {
            guard let m = class_getInstanceMethod(type, selector),
                  let encoding = method_getTypeEncoding(m), String(cString: encoding) == signature else { return nil }
            return method_getImplementation(m)
        }
        guard let id = method(displayID, "i16@0:8"), let getStep = method(get, "q16@0:8"),
              let setStep = method(set, "B28@0:8q16f24") else { return nil }
        client = type.init()
        readID = unsafeBitCast(id, to: ReadID.self)
        read = unsafeBitCast(getStep, to: Read.self)
        write = unsafeBitCast(setStep, to: Write.self)
    }

    var step: Int { read(client, get) }

    func setStep(_ step: Int) -> Bool {
        guard readID(client, displayID) > 0, [1, 2, 4].contains(step) else { return false }
        return write(client, set, step, 0.12)
    }
}

/// 在播放期间把系统的变暗或熄屏档位调回正常。没有模拟输入，也不申请系统电源断言。
final class PlaybackLight {
    private let panel: TouchBarDimming?
    private let canLight: () -> Bool
    private let lastInput: () -> TimeInterval?
    private var timer: Timer?
    private var track: NowPlayingStore.Track?
    private var previous: (step: Int, input: TimeInterval)?
    var active: Bool { timer != nil }

    init(panel: TouchBarDimming? = TouchBarBrightness(),
         canLight: @escaping () -> Bool = PlaybackLight.sessionIsActive,
         lastInput: @escaping () -> TimeInterval? = PlaybackLight.lastInputTime) {
        self.panel = panel
        self.canLight = canLight
        self.lastInput = lastInput
    }

    func update(_ track: NowPlayingStore.Track?) {
        guard panel != nil, let track, track.playing, !track.title.isEmpty || track.playerLyric != nil,
              track.progress(at: Date()) != 1 else { stop(); return }
        self.track = track
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.check()
        }
        timer.tolerance = 0.1
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        check()
    }

    func check() {
        guard let panel, let track else { return }
        if track.progress(at: Date()) == 1 { stop(); return }
        let step = panel.step
        guard step == 2 || step == 4 else { return }
        guard canLight(), let input = lastInput() else { previous = nil; return }
        // 只在系统实际进入空闲档位时写入，避免重复调节。
        if panel.setStep(1) { previous = (step, input) }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        track = nil
        defer { previous = nil }
        // 播放期间有新的输入时由系统接管，不能把正在操作的触控栏调暗。
        guard let panel, let previous, panel.step == 1, canLight(),
              let input = lastInput(), abs(input - previous.input) < 0.25 else { return }
        _ = panel.setStep(previous.step)
    }

    private static func sessionIsActive() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session[kCGSessionOnConsoleKey] as? Bool == true,
              session["CGSSessionScreenIsLocked"] as? Bool != true,
              CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return false }
        var screens = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(screens.count), &screens, &count) == .success else { return false }
        return screens.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) != 0 && CGDisplayIsAsleep($0) == 0 }
    }

    /// 只读取距上次输入的时间，不读取按键或鼠标事件内容。
    private static func lastInputTime() -> TimeInterval? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let idle = IORegistryEntryCreateCFProperty(service, "HIDIdleTime" as CFString,
            kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber else { return nil }
        return ProcessInfo.processInfo.systemUptime - idle.doubleValue * 1e-9
    }
}
