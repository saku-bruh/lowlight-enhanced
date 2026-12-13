import Foundation
import IOKit

final class Backlight {
    static let nativeMinBrightness: Float = 0.0625
    static let slowestFadeMs = 65_535

    private typealias GetF = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias SetF = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool
    private typealias GetD = @convention(c) (AnyObject, Selector, UInt64) -> Double
    private typealias SetD = @convention(c) (AnyObject, Selector, Double, UInt64) -> Bool
    private typealias SetFade = @convention(c) (AnyObject, Selector, Float, Int32, Bool, UInt64) -> Bool
    private typealias GetB = @convention(c) (AnyObject, Selector, UInt64) -> Bool
    private typealias SetB = @convention(c) (AnyObject, Selector, Bool, UInt64) -> Bool

    private let client: NSObject
    private let keyboard: UInt64
    private let getBrightness: GetF
    private let setBrightnessMethod: SetF
    private let setFade: SetFade
    private let getIdleDimTime: GetD
    private let pwm: io_service_t
    private let rootDomain: io_service_t

    private let selBrightness = NSSelectorFromString("brightnessForKeyboard:")
    private let selSetBrightness = NSSelectorFromString("setBrightness:forKeyboard:")
    private let selFade = NSSelectorFromString("setBrightness:fadeSpeed:commit:forKeyboard:")
    private let selIdleDimTime = NSSelectorFromString("idleDimTimeForKeyboard:")
    private let selAutoEnabled = NSSelectorFromString("isAutoBrightnessEnabledForKeyboard:")
    private let selEnableAuto = NSSelectorFromString("enableAutoBrightness:forKeyboard:")
    private let selSetIdleDimTime = NSSelectorFromString("setIdleDimTime:forKeyboard:")
    private let selDimmed = NSSelectorFromString("isBacklightDimmedOnKeyboard:")
    private let setIdleDimTime: SetD?

    private var lidPort: IONotificationPortRef?
    private var lidNotification: io_object_t = 0
    private var lidWasClosed = false
    /// Called on the main queue with `true` when the lid closes and `false` when it opens.
    var onLidChange: ((Bool) -> Void)? {
        didSet { startLidMonitoring() }
    }

    init?() {
        guard dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW) != nil,
              let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else { return nil }
        let client = cls.init()
        guard client.responds(to: NSSelectorFromString("copyKeyboardBacklightIDs")),
              let ids = client.perform(NSSelectorFromString("copyKeyboardBacklightIDs"))?
                .takeRetainedValue() as? [NSNumber],
              let first = ids.first,
              client.responds(to: selBrightness),
              client.responds(to: selSetBrightness),
              client.responds(to: selFade),
              client.responds(to: selIdleDimTime) else { return nil }
        let pwm = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching("kbd-backlight"))
        guard pwm != 0 else { return nil }

        self.client = client
        self.keyboard = first.uint64Value
        self.getBrightness = unsafeBitCast(client.method(for: selBrightness), to: GetF.self)
        self.setBrightnessMethod = unsafeBitCast(client.method(for: selSetBrightness), to: SetF.self)
        self.setFade = unsafeBitCast(client.method(for: selFade), to: SetFade.self)
        self.getIdleDimTime = unsafeBitCast(client.method(for: selIdleDimTime), to: GetD.self)
        if client.responds(to: NSSelectorFromString("setIdleDimTime:forKeyboard:")) {
            self.setIdleDimTime = unsafeBitCast(client.method(for: NSSelectorFromString("setIdleDimTime:forKeyboard:")), to: SetD.self)
        } else {
            self.setIdleDimTime = nil
        }
        self.pwm = pwm
        self.rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching("IOPMrootDomain"))
    }

    deinit {
        if lidNotification != 0 { IOObjectRelease(lidNotification) }
        if let lidPort { IONotificationPortDestroy(lidPort) }
        IOObjectRelease(pwm)
        IOObjectRelease(rootDomain)
    }

    var brightness: Float { getBrightness(client, selBrightness, keyboard) }

    func setNative(_ value: Float) {
        let clamped = value <= 0 ? 0 : max(Backlight.nativeMinBrightness, min(1.0, value))
        _ = setBrightnessMethod(client, selSetBrightness, clamped, keyboard)
    }

    func fade(to value: Float, ms: Int, commit: Bool) {
        _ = setFade(client, selFade, value, Int32(clamping: ms), commit, keyboard)
    }

    var duty: Int? {
        guard (property("enabled") as? Bool) == true,
              let high = (property("high-period") as? NSNumber)?.intValue,
              high >= 0 && high <= 10_000 else { return nil }
        return high
    }

    func wakeFromIdle() {
        let orig = getIdleDimTime(client, selIdleDimTime, keyboard)
        if orig > 0, let setIdleDimTime {
            _ = setIdleDimTime(client, selSetIdleDimTime, 0.0, keyboard)
            setNative(Backlight.nativeMinBrightness)
            _ = setIdleDimTime(client, selSetIdleDimTime, orig, keyboard)
        } else {
            setNative(Backlight.nativeMinBrightness)
        }
    }

    var isIdleDimmed: Bool {
        let dimAfter = getIdleDimTime(client, selIdleDimTime, keyboard)
        guard dimAfter > 0, let idle = userIdleSeconds else { return false }
        return idle >= dimAfter
    }

    /// True while macOS itself is holding the keyboard dimmed. Fades have no effect until `wakeFromIdle()`.
    var isDimmedBySystem: Bool {
        guard client.responds(to: selDimmed) else { return false }
        return unsafeBitCast(client.method(for: selDimmed), to: GetB.self)(client, selDimmed, keyboard)
    }

    var userIdleSeconds: Double? {
        let hid = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        defer { if hid != 0 { IOObjectRelease(hid) } }
        guard hid != 0,
              let ns = IORegistryEntryCreateCFProperty(hid, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? NSNumber else { return nil }
        return ns.doubleValue / 1e9
    }

    // With sleep disabled (e.g. Amphetamine), opening the lid posts no wake or unlock
    // notification, so watch the clamshell state directly.
    private func startLidMonitoring() {
        guard lidPort == nil, rootDomain != 0, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        lidPort = port
        lidWasClosed = isLidClosed
        IONotificationPortSetDispatchQueue(port, .main)
        IOServiceAddInterestNotification(port, rootDomain, kIOGeneralInterest, { refcon, _, _, _ in
            guard let refcon else { return }
            Unmanaged<Backlight>.fromOpaque(refcon).takeUnretainedValue().checkLid()
        }, Unmanaged.passUnretained(self).toOpaque(), &lidNotification)
    }

    private func checkLid() {
        let closed = isLidClosed
        guard closed != lidWasClosed else { return }
        lidWasClosed = closed
        onLidChange?(closed)
    }

    var isLidClosed: Bool {
        rootDomain != 0 && (IORegistryEntryCreateCFProperty(rootDomain, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool) == true
    }

    var isAutoBrightnessEnabled: Bool {
        get {
            guard client.responds(to: selAutoEnabled) else { return false }
            return unsafeBitCast(client.method(for: selAutoEnabled), to: GetB.self)(client, selAutoEnabled, keyboard)
        }
        set {
            setAutoBrightnessEnabled(newValue)
        }
    }

    func setAutoBrightnessEnabled(_ newValue: Bool) {
        guard client.responds(to: selEnableAuto) else { return }
        _ = unsafeBitCast(client.method(for: selEnableAuto), to: SetB.self)(client, selEnableAuto, newValue, keyboard)
    }

    private func property(_ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(pwm, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}
