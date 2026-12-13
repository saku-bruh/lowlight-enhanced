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
    private var postWakeTimers: [Timer] = []
    private var wakeTime: Date = Date()
    private var wakeWorkItem: DispatchWorkItem?
    private var lastUndim = Date.distantPast
    private var restoreSystemAfterLid = false

    // MARK: - System State Persistence

    private static let keySystemBrightness = "systemKeyboardBrightness"
    private static let keySystemAutoEnabled = "systemKeyboardAutoEnabled"

    var savedSystemBrightness: Float {
        get {
            if UserDefaults.standard.object(forKey: Dimmer.keySystemBrightness) == nil {
                return 0.5
            }
            let val = UserDefaults.standard.float(forKey: Dimmer.keySystemBrightness)
            return (val > 0.001 && val <= 1.0) ? val : 0.5
        }
        set {
            if newValue > 0.001 && newValue <= 1.0 {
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
                self?.handleWakeOrUnlockEvent()
            }
        }
        DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.handleWakeOrUnlockEvent()
        }

        nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.cancelPostWakeChecks()
            self?.suspend(true)
        }
        nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.cancelPostWakeChecks()
            self?.suspend(true)
        }

        backlight.onLidChange = { [weak self] closed in
            self?.handleLidChange(closed: closed)
        }

        // Apply saved position once on launch
        applySetting(initialSetting, isLaunch: true)
    }

    deinit {
        wakeWorkItem?.cancel()
        wakeWorkItem = nil
        cancelPostWakeChecks()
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

    // MARK: - Read-Only Status Refresh

    func refreshSystemStatus() {
        guard setting == .system else { return }
        if backlight.isIdleDimmed { return }
        let b = backlight.brightness
        if b > 0.001 {
            savedSystemBrightness = b
        }
        savedSystemAutoEnabled = backlight.isAutoBrightnessEnabled
    }

    // MARK: - Level Control

    func applySetting(_ newSetting: Setting, isLaunch: Bool = false) {
        suspended = false
        wasIdle = false
        wakeTime = Date()
        // Capture system state only when leaving System mode
        if setting == .system && newSetting != .system {
            let curB = backlight.brightness
            if curB > 0.08 {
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
            cancelPostWakeChecks()
            stopHold()
            backlight.setNative(0)

        case .sub(let step):
            cancelPostWakeChecks()
            targetDuty = duty(for: step)
            motion = .none

            if activity == nil {
                activity = ProcessInfo.processInfo.beginActivity(
                    options: .userInitiatedAllowingIdleSystemSleep,
                    reason: "Holding keyboard backlight"
                )
            }

            let span = max(1, floorDuty - 2)
            let ms = Int(Dimmer.approachMs * Double(span) / Double(max(1, targetDuty - 2)))
            fade(.fastUp, to: Backlight.nativeMinBrightness, ms: ms, commit: true)
            schedule(0.04)

        case .system:
            cancelPostWakeChecks()
            stopHold()
            backlight.wakeFromIdle()

            let target = max(Backlight.nativeMinBrightness, min(1.0, savedSystemBrightness))
            fade(.none, to: target, ms: 200, commit: true)

            if savedSystemAutoEnabled {
                backlight.setAutoBrightnessEnabled(false)
                usleep(50_000)
                backlight.setAutoBrightnessEnabled(true)
            } else {
                backlight.setAutoBrightnessEnabled(false)
            }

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
        suspended = false
        switch setting {
        case .off:
            if backlight.isAutoBrightnessEnabled {
                backlight.setAutoBrightnessEnabled(false)
            }
            backlight.setNative(0)
        case .sub(let step):
            backlight.wakeFromIdle()
            if backlight.isAutoBrightnessEnabled {
                backlight.setAutoBrightnessEnabled(false)
            }
            targetDuty = duty(for: step)
            motion = .none
            let span = max(1, floorDuty - 2)
            let ms = Int(Dimmer.approachMs * Double(span) / Double(max(1, targetDuty - 2)))
            fade(.fastUp, to: Backlight.nativeMinBrightness, ms: ms, commit: true)
            schedule(0.04)
        case .system:
            let target = max(Backlight.nativeMinBrightness, min(1.0, savedSystemBrightness))
            backlight.wakeFromIdle()
            fade(.none, to: target, ms: 200, commit: true)
            if savedSystemAutoEnabled {
                backlight.setAutoBrightnessEnabled(false)
                usleep(50_000)
                backlight.setAutoBrightnessEnabled(true)
            } else {
                backlight.setAutoBrightnessEnabled(false)
            }
        }
        onStateUpdate?()
    }

    // MARK: - Post-Wake Recovery Checks

    private func handleLidChange(closed: Bool) {
        if closed {
            wakeWorkItem?.cancel()
            cancelPostWakeChecks()
            // Leave the keyboard alone afterwards if it was already dark in System mode.
            restoreSystemAfterLid = setting == .system && !backlight.isDimmedBySystem && backlight.brightness > 0.001
            if restoreSystemAfterLid { refreshSystemStatus() }
        } else if !suspended {
            // If the displays are asleep, the screen wake notification does this instead.
            handleWakeOrUnlockEvent()
        }
    }

    private func handleWakeOrUnlockEvent() {
        if setting == .system {
            suspended = false
            guard restoreSystemAfterLid, !backlight.isLidClosed else { return }
            restoreSystemAfterLid = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, self.setting == .system, !self.backlight.isLidClosed else { return }
                self.reapplyCurrentSetting()
            }
            return
        }
        wakeTime = Date()
        wasIdle = false
        wakeWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.setting != .system else { return }
            self.reapplyCurrentSetting()
            self.schedulePostWakeChecks()
        }
        wakeWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    private func schedulePostWakeChecks() {
        cancelPostWakeChecks()
        guard setting != .system else { return }

        let delays: [TimeInterval] = [0.8, 2.0, 4.0, 8.0, 12.0]
        for delay in delays {
            let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
                self?.performPostWakeCheck()
            }
            t.tolerance = 0.2
            RunLoop.main.add(t, forMode: .common)
            postWakeTimers.append(t)
        }
    }

    private func cancelPostWakeChecks() {
        for t in postWakeTimers { t.invalidate() }
        postWakeTimers.removeAll()
    }

    private func performPostWakeCheck() {
        guard setting != .system else { return }

        let realAuto = backlight.isAutoBrightnessEnabled
        let realLevel = backlight.brightness

        switch setting {
        case .off:
            if realAuto || realLevel > 0.001 {
                reapplyCurrentSetting()
            }
        case .sub(let step):
            var needsReapply = false
            if realAuto {
                backlight.setAutoBrightnessEnabled(false)
                needsReapply = true
            }
            let currentDuty = backlight.duty ?? 0
            let expectedDuty = duty(for: step)
            if currentDuty == 0 || abs(currentDuty - expectedDuty) > 5 || needsReapply {
                reapplyCurrentSetting()
            }
        case .system:
            let target = max(Backlight.nativeMinBrightness, min(1.0, savedSystemBrightness))
            backlight.wakeFromIdle()
            fade(.none, to: target, ms: 200, commit: true)
            if savedSystemAutoEnabled {
                backlight.setAutoBrightnessEnabled(false)
                usleep(50_000)
                backlight.setAutoBrightnessEnabled(true)
            } else {
                backlight.setAutoBrightnessEnabled(false)
            }
        }
    }

    func releaseToFloor() {
        cancelPostWakeChecks()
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
            wakeWorkItem?.cancel()
            wakeWorkItem = nil
            cancelPostWakeChecks()
            timer?.invalidate()
            timer = nil
            if setting != .system {
                backlight.setNative(0)
            }
        } else {
            if case .sub = setting {
                motion = .none
                schedule(0.04)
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

        let isRecentlyAwoken = Date().timeIntervalSince(wakeTime) < 5.0
        if !isRecentlyAwoken && backlight.isIdleDimmed {
            wasIdle = true
            motion = .none
            schedule(0.2)
            return
        }

        if wasIdle {
            wasIdle = false
            wakeTime = Date()
            reapplyCurrentSetting()
            return
        }

        // macOS can keep the keyboard dimmed after the user is back. Fades do nothing then.
        if backlight.isDimmedBySystem, let idle = backlight.userIdleSeconds, idle < 2,
           Date().timeIntervalSince(lastUndim) > 1 {
            lastUndim = Date()
            reapplyCurrentSetting()
            return
        }

        guard let d = backlight.duty else {
            let span = max(1, floorDuty - 2)
            let ms = Int(Dimmer.approachMs * Double(span) / Double(max(1, targetDuty - 2)))
            fade(.fastUp, to: Backlight.nativeMinBrightness, ms: ms, commit: true)
            schedule(0.15)
            return
        }

        let err = d - targetDuty
        if abs(err) <= 1 {
            if motion != .slowDown {
                fade(.slowDown, to: 0, ms: Backlight.slowestFadeMs)
            }
            if backlight.isAutoBrightnessEnabled {
                backlight.setAutoBrightnessEnabled(false)
            }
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
