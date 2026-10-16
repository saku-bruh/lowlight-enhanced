import AppKit

enum Setting: Equatable {
    case off
    case sub(Int)
    case system

    init(position p: Int) {
        let clamped = max(0, min(21, p))
        if clamped == 0 {
            self = .off
        } else if clamped <= 20 {
            self = .sub(clamped)
        } else {
            self = .system
        }
    }

    var position: Int {
        switch self {
        case .off: return 0
        case .sub(let step): return step
        case .system: return 21
        }
    }

    var label: String {
        switch self {
        case .off: return "Off"
        case .sub(let step): return "Below min \(step)/\(Dimmer.subSteps)"
        case .system: return "System (Apple)"
        }
    }
}

final class Dimmer {
    static let subSteps: Int = 20
    private static let approachMs = 300.0

    private enum Motion { case none, fastDown, fastUp, slowDown }

    let backlight: Backlight
    private(set) var setting: Setting = .off
    var onStateUpdate: (() -> Void)?
    var onExternalChange: ((Int) -> Void)?

    private var timer: Timer?
    private var motion: Motion = .none
    private var activity: NSObjectProtocol?
    private var targetDuty = 0
    private var suspended = false
    private var wasIdle = false
    private var globalEventMonitor: Any?

    // MARK: - System State Persistence

    private static let keySystemBrightness = "systemKeyboardBrightness"
    private static let keySystemAutoEnabled = "systemKeyboardAutoEnabled"

    var savedSystemBrightness: Float {
        get {
            let val = UserDefaults.standard.float(forKey: Dimmer.keySystemBrightness)
            return (val > 0.001) ? val : 0.5
        }
        set {
            if newValue > 0.001 {
                UserDefaults.standard.set(newValue, forKey: Dimmer.keySystemBrightness)
            }
        }
    }

    var savedSystemAutoEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: Dimmer.keySystemAutoEnabled) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: Dimmer.keySystemAutoEnabled)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Dimmer.keySystemAutoEnabled)
        }
    }

    var levelLabel: String {
        switch setting {
        case .off:
            return "Off"
        case .sub(let step):
            return "Below min \(step)/\(Dimmer.subSteps)"
        case .system:
            let pct = Int((savedSystemBrightness * 100).rounded())
            if savedSystemAutoEnabled {
                return "System (Auto, \(pct)%)"
            } else {
                return "System (\(pct)%)"
            }
        }
    }

    private var floorDuty: Int {
        get {
            let val = UserDefaults.standard.integer(forKey: "floorDuty")
            return (val >= 10 && val <= 10_000) ? val : 54
        }
        set {
            if newValue >= 10 && newValue <= 10_000 {
                UserDefaults.standard.set(newValue, forKey: "floorDuty")
            }
        }
    }

    var position: Int {
        get {
            if UserDefaults.standard.object(forKey: "sliderPosition") == nil {
                return 10 // Default on fresh launch: Below min 10/20
            }
            return max(0, min(21, UserDefaults.standard.integer(forKey: "sliderPosition")))
        }
        set {
            let clamped = max(0, min(21, newValue))
            UserDefaults.standard.set(clamped, forKey: "sliderPosition")
            applySetting(Setting(position: clamped))
        }
    }

    init(backlight: Backlight) {
        self.backlight = backlight

        let initialSetting = Setting(position: position)
        if initialSetting == .system {
            let curB = backlight.brightness
            if curB > 0.001 {
                savedSystemBrightness = curB
            }
            savedSystemAutoEnabled = backlight.isAutoBrightnessEnabled
        } else {
            if UserDefaults.standard.object(forKey: Dimmer.keySystemBrightness) == nil {
                let curB = backlight.brightness
                savedSystemBrightness = (curB > 0.001) ? curB : 0.5
                savedSystemAutoEnabled = backlight.isAutoBrightnessEnabled
            }
        }

        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.reapplyCurrentSetting()
            }
        }
        DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.reapplyCurrentSetting()
        }

        nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.suspend(true)
        }
        nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.suspend(true)
        }

        // Return from keyboard idle timeout: detect user activity (key press or mouse click)
        globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.wasIdle else { return }
            self.wasIdle = false
            self.reapplyCurrentSetting()
        }

        // Apply saved position once on launch
        applySetting(initialSetting, isLaunch: true)
    }

    deinit {
        if let monitor = globalEventMonitor {
            NSEvent.removeMonitor(monitor)
        }
        releaseToFloor()
    }

    // MARK: - Discrete Brightness Mapping (from upstream)

    static func stepFraction(_ step: Int) -> Double {
        let n = subSteps
        let i = max(1, min(n, step))
        let t = Double(i - 1) / Double(n - 1)
        return (2.0 + 44.0 * pow(t, 1.5)) / 54.0
    }

    static func duty(for step: Int, floor: Int) -> Int {
        let fraction = stepFraction(step)
        return max(2, min(floor - 1, Int((fraction * Double(floor)).rounded())))
    }

    func duty(for step: Int) -> Int {
        Dimmer.duty(for: step, floor: floorDuty)
    }

    static func step(forFraction fraction: Double) -> Int {
        var closestStep = 1
        var minDiff = Double.infinity
        for s in 1...subSteps {
            let sf = stepFraction(s)
            let diff = abs(sf - fraction)
            if diff < minDiff {
                minDiff = diff
                closestStep = s
            }
        }
        return closestStep
    }

    // MARK: - Level Control

    func applySetting(_ newSetting: Setting, isLaunch: Bool = false) {
        let wasSub: Bool
        if case .sub = setting { wasSub = true } else { wasSub = false }

        // Capture system state only when leaving System mode
        if setting == .system && newSetting != .system {
            let curB = backlight.brightness
            if curB > 0.001 {
                savedSystemBrightness = curB
            }
            savedSystemAutoEnabled = backlight.isAutoBrightnessEnabled
            backlight.setAutoBrightnessEnabled(false)
        } else if isLaunch && newSetting != .system {
            backlight.setAutoBrightnessEnabled(false)
        } else if newSetting != .system {
            if backlight.isAutoBrightnessEnabled {
                backlight.setAutoBrightnessEnabled(false)
            }
        }

        setting = newSetting

        switch newSetting {
        case .off:
            stopHold()
            backlight.setNative(0)

        case .sub(let step):
            targetDuty = duty(for: step)
            motion = .none

            if activity == nil {
                activity = ProcessInfo.processInfo.beginActivity(
                    options: .userInitiatedAllowingIdleSystemSleep,
                    reason: "Holding keyboard backlight"
                )
            }

            if !wasSub {
                // Wake up hardware directly towards target duty without flashing to Apple's minimum
                let span = max(1, floorDuty - 2)
                let ms = Int(Dimmer.approachMs * Double(span) / Double(max(1, targetDuty - 2)))
                fade(.fastUp, to: Backlight.nativeMinBrightness, ms: ms, commit: true)
            }

            schedule(wasSub ? 0.04 : 0.08)

        case .system:
            // 1. Cancel pending fades and timers first
            stopHold()

            // 2. Set the brightness % with a normal committed set
            let target = max(Backlight.nativeMinBrightness, min(1.0, savedSystemBrightness))
            fade(.none, to: target, ms: 200, commit: true)

            // 3. Restore auto on/off state exactly as it was (and re-arm system controller if auto was on)
            if savedSystemAutoEnabled {
                backlight.setAutoBrightnessEnabled(false)
                usleep(50_000)
                backlight.setAutoBrightnessEnabled(true)
            } else {
                backlight.setAutoBrightnessEnabled(false)
            }

            // 4. Read the real value back and use it as the source of truth
            let realB = backlight.brightness
            if realB > 0.001 {
                savedSystemBrightness = realB
            }
            savedSystemAutoEnabled = backlight.isAutoBrightnessEnabled

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self, self.setting == .system else { return }
                let settledB = self.backlight.brightness
                if settledB > 0.001 {
                    self.savedSystemBrightness = settledB
                }
                self.savedSystemAutoEnabled = self.backlight.isAutoBrightnessEnabled
                self.onStateUpdate?()
            }
        }

        onStateUpdate?()
    }

    private func reapplyCurrentSetting() {
        switch setting {
        case .off:
            backlight.setAutoBrightnessEnabled(false)
            backlight.setNative(0)
        case .sub(let step):
            backlight.setAutoBrightnessEnabled(false)
            targetDuty = duty(for: step)
            motion = .none
            fade(.fastUp, to: Backlight.nativeMinBrightness, ms: 800, commit: true)
            schedule(0.08)
        case .system:
            let b = backlight.brightness
            if b > 0.001 {
                savedSystemBrightness = b
            }
            savedSystemAutoEnabled = backlight.isAutoBrightnessEnabled
        }
        onStateUpdate?()
    }

    // MARK: - Read-Only Hardware Sync (Refreshed on menu open)

    func syncWithHardware() {
        // Don't let keyboard idle timeout flip the label to Off
        let isIdle = backlight.isIdleDimmed
        if isIdle { return }

        let b = backlight.brightness
        let auto = backlight.isAutoBrightnessEnabled

        if setting == .system {
            if b > 0.001 {
                savedSystemBrightness = b
            }
            savedSystemAutoEnabled = auto
        }

        let detected: Setting

        if b >= Backlight.nativeMinBrightness - 0.005 {
            detected = .system
        } else if case .sub = setting {
            // While actively holding a sub-step, Lowlight controls the backlight.
            // CoreBrightness is at 0.0 as expected; remain on current sub-step.
            return
        } else if b <= 0.001 {
            // Brightness is 0 and we are not in a sub-step -> Off
            detected = .off
        } else {
            // Real level between 0 and Apple's minimum: find closest step
            let fraction = Double(b / Backlight.nativeMinBrightness)
            let s = Dimmer.step(forFraction: fraction)
            detected = .sub(s)
        }

        if detected == .system && setting != .system {
            if b > 0.001 {
                savedSystemBrightness = b
            }
            savedSystemAutoEnabled = auto
        }

        guard detected != setting else {
            onStateUpdate?()
            return
        }

        // Read-only synchronization: update state, slider, and label without writing to hardware
        if case .sub = setting, detected != setting {
            stopHold()
        }

        setting = detected
        UserDefaults.standard.set(detected.position, forKey: "sliderPosition")

        onStateUpdate?()
        onExternalChange?(detected.position)
    }

    func releaseToFloor() {
        stopHold()
        guard setting != .system else { return }

        let target = max(Backlight.nativeMinBrightness, min(1.0, savedSystemBrightness))
        backlight.fade(to: target, ms: 200, commit: true)

        if savedSystemAutoEnabled {
            backlight.setAutoBrightnessEnabled(false)
            usleep(50_000)
            backlight.setAutoBrightnessEnabled(true)
        } else {
            backlight.setAutoBrightnessEnabled(false)
        }
    }

    private func suspend(_ on: Bool) {
        suspended = on
        if on {
            timer?.invalidate()
            timer = nil
        } else {
            if case .sub = setting {
                motion = .none
                schedule(0.08)
            }
        }
    }

    private func stopHold() {
        timer?.invalidate()
        timer = nil
        motion = .none
        wasIdle = false
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    private func schedule(_ seconds: TimeInterval) {
        timer?.invalidate()
        guard !suspended else { timer = nil; return }
        let t = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in self?.tick() }
        t.tolerance = seconds * 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        timer = nil
        guard case .sub = setting else { return }
        guard !suspended else { return }

        if backlight.isLidClosed {
            motion = .fastUp
            schedule(0.5)
            return
        }

        // Idle timeout detection: Do not fight macOS while keyboard is idle
        if backlight.isIdleDimmed {
            wasIdle = true
            motion = .none
            schedule(0.5)
            return
        }

        // Return from idle: restore chosen step once
        if wasIdle {
            wasIdle = false
            reapplyCurrentSetting()
            return
        }

        guard let d = backlight.duty else {
            fade(.fastUp, to: Backlight.nativeMinBrightness, ms: 800, commit: true)
            schedule(0.05)
            return
        }

        let err = d - targetDuty
        if abs(err) <= 1 {
            if motion != .slowDown {
                fade(.slowDown, to: 0, ms: Backlight.slowestFadeMs)
            }
            // Steady state hold: monitor duty without writing
            schedule(1.0)
        } else if err > 0 {
            let ms = Int(Dimmer.approachMs * Double(d) / Double(err))
            fade(.fastDown, to: 0, ms: ms)
            schedule(0.08)
        } else {
            let span = max(1, floorDuty - d)
            let ms = Int(Dimmer.approachMs * Double(span) / Double(-err))
            fade(.fastUp, to: Backlight.nativeMinBrightness, ms: ms)
            schedule(0.08)
        }
    }

    private func fade(_ m: Motion, to value: Float, ms: Int, commit: Bool = false) {
        backlight.fade(to: value, ms: min(max(ms, 20), Backlight.slowestFadeMs), commit: commit)
        motion = m
    }
}
