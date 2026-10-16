import AppKit
import CoreLocation

enum ScheduleMode: String, CaseIterable {
    case off = "off"
    case custom = "custom"
    case sunsetToSunrise = "sunsetToSunrise"

    var title: String {
        switch self {
        case .off: return "Off"
        case .custom: return "Custom"
        case .sunsetToSunrise: return "Sunset to Sunrise"
        }
    }
}

final class Scheduler {
    private let dimmer: Dimmer
    private var boundaryTimer: Timer?
    private var nextExpectedBoundaryDate: Date?
    private var lastKnownInWindow: Bool?
    var onScheduleUpdate: (() -> Void)?

    var mode: ScheduleMode {
        get {
            if let saved = UserDefaults.standard.string(forKey: "scheduleMode"),
               let m = ScheduleMode(rawValue: saved) {
                return m
            }
            if UserDefaults.standard.bool(forKey: "scheduleEnabled") {
                return .custom
            }
            return .off
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "scheduleMode")
            UserDefaults.standard.set(newValue != .off, forKey: "scheduleEnabled")
            if newValue == .sunsetToSunrise {
                LocationManager.shared.requestAuthorizationAndFetchLocation()
            }
            scheduleSettingChanged()
        }
    }

    var isEnabled: Bool {
        get { mode != .off }
        set {
            if newValue {
                if mode == .off { mode = .custom }
            } else {
                mode = .off
            }
        }
    }

    var isLocationUnavailableFallback: Bool {
        guard mode == .sunsetToSunrise else { return false }
        let hasLocation = LocationManager.shared.cachedCoordinate != nil
        if hasLocation { return false }
        let status = LocationManager.shared.authorizationStatus
        return status == .denied || status == .restricted || status == .notDetermined
    }

    var fromHour: Int {
        get {
            if UserDefaults.standard.object(forKey: "scheduleFromHour") == nil { return 22 }
            return max(0, min(23, UserDefaults.standard.integer(forKey: "scheduleFromHour")))
        }
        set {
            UserDefaults.standard.set(max(0, min(23, newValue)), forKey: "scheduleFromHour")
            scheduleSettingChanged()
        }
    }

    var fromMinute: Int {
        get {
            max(0, min(59, UserDefaults.standard.integer(forKey: "scheduleFromMinute")))
        }
        set {
            UserDefaults.standard.set(max(0, min(59, newValue)), forKey: "scheduleFromMinute")
            scheduleSettingChanged()
        }
    }

    var toHour: Int {
        get {
            if UserDefaults.standard.object(forKey: "scheduleToHour") == nil { return 7 }
            return max(0, min(23, UserDefaults.standard.integer(forKey: "scheduleToHour")))
        }
        set {
            UserDefaults.standard.set(max(0, min(23, newValue)), forKey: "scheduleToHour")
            scheduleSettingChanged()
        }
    }

    var toMinute: Int {
        get {
            max(0, min(59, UserDefaults.standard.integer(forKey: "scheduleToMinute")))
        }
        set {
            UserDefaults.standard.set(max(0, min(59, newValue)), forKey: "scheduleToMinute")
            scheduleSettingChanged()
        }
    }

    var targetLowlightPosition: Int {
        get {
            if UserDefaults.standard.object(forKey: "scheduleLowlightPosition") == nil {
                let current = dimmer.position
                return (current >= 0 && current <= 20) ? current : 10
            }
            return max(0, min(20, UserDefaults.standard.integer(forKey: "scheduleLowlightPosition")))
        }
        set {
            if newValue >= 0 && newValue <= 20 {
                UserDefaults.standard.set(newValue, forKey: "scheduleLowlightPosition")
            }
        }
    }

    var formattedCustomRange: String {
        String(format: "%02d:%02d – %02d:%02d", fromHour, fromMinute, toHour, toMinute)
    }

    var formattedRange: String {
        switch mode {
        case .off:
            return "Off"
        case .custom:
            return "Custom (\(formattedCustomRange))"
        case .sunsetToSunrise:
            return "Sunset – Sunrise"
        }
    }

    var solarTimesSummary: String? {
        guard let coord = LocationManager.shared.cachedCoordinate else { return nil }
        let cond = SolarCalculator.solarTimes(for: Date(), coordinate: coord, timeZone: .current)
        switch cond {
        case .normal(let sunrise, let sunset):
            let df = DateFormatter()
            df.timeZone = .current
            df.dateFormat = "HH:mm"
            return "Sunset \(df.string(from: sunset)) · Sunrise \(df.string(from: sunrise))"
        case .polarDay:
            return "Polar Day (Midnight Sun)"
        case .polarNight:
            return "Polar Night (Darkness)"
        }
    }

    init(dimmer: Dimmer) {
        self.dimmer = dimmer

        // Location callbacks
        LocationManager.shared.onLocationUpdated = { [weak self] _ in
            DispatchQueue.main.async {
                self?.scheduleSettingChanged()
            }
        }
        LocationManager.shared.onAuthorizationChanged = { [weak self] _ in
            DispatchQueue.main.async {
                self?.scheduleSettingChanged()
            }
        }

        // Observe system clock and time zone changes
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(systemClockOrTimeZoneChanged),
            name: .NSSystemClockDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(systemClockOrTimeZoneChanged),
            name: .NSSystemTimeZoneDidChange,
            object: nil
        )

        // Observe wake and unlock notifications
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            nc.addObserver(self, selector: #selector(systemWoke), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(systemWoke),
            name: NSNotification.Name("com.apple.screenIsUnlocked"),
            object: nil
        )

        // Initial launch check: apply immediately if schedule is on
        if isEnabled {
            let inWindow = isInWindow()
            lastKnownInWindow = inWindow
            if inWindow {
                dimmer.position = targetLowlightPosition
            } else {
                dimmer.position = 21
            }
            armBoundaryTimer()
        }
    }

    deinit {
        boundaryTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }

    // MARK: - Window & Boundary Computations

    func isInWindow(at date: Date = Date()) -> Bool {
        guard isEnabled else { return false }

        if mode == .sunsetToSunrise && !isLocationUnavailableFallback,
           let coord = LocationManager.shared.cachedCoordinate {
            return SolarCalculator.isNight(at: date, coordinate: coord, timeZone: .current)
        }

        // Custom time window logic (also used as fallback)
        let cal = Calendar.current
        let currentMinutes = cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date)
        let startMinutes = fromHour * 60 + fromMinute
        let endMinutes = toHour * 60 + toMinute

        if startMinutes == endMinutes {
            return false
        } else if startMinutes < endMinutes {
            return currentMinutes >= startMinutes && currentMinutes < endMinutes
        } else {
            return currentMinutes >= startMinutes || currentMinutes < endMinutes
        }
    }

    func nextBoundaryDate(from date: Date = Date()) -> Date {
        if mode == .sunsetToSunrise && !isLocationUnavailableFallback,
           let coord = LocationManager.shared.cachedCoordinate {
            return SolarCalculator.nextBoundary(from: date, coordinate: coord, timeZone: .current)
        }

        // Custom hours boundary logic
        let cal = Calendar.current
        let active = isInWindow(at: date)
        let targetHour = active ? toHour : fromHour
        let targetMinute = active ? toMinute : fromMinute

        var comp = cal.dateComponents([.year, .month, .day], from: date)
        comp.hour = targetHour
        comp.minute = targetMinute
        comp.second = 0

        guard let targetDate = cal.date(from: comp) else {
            return date.addingTimeInterval(3600)
        }

        if targetDate > date {
            return targetDate
        } else {
            return cal.date(byAdding: .day, value: 1, to: targetDate) ?? date.addingTimeInterval(86400)
        }
    }

    // MARK: - Boundary Scheduling (No Polling, Single One-Shot Timer)

    private func armBoundaryTimer() {
        boundaryTimer?.invalidate()
        boundaryTimer = nil

        guard isEnabled else {
            nextExpectedBoundaryDate = nil
            return
        }

        let now = Date()
        let targetDate = nextBoundaryDate(from: now)
        nextExpectedBoundaryDate = targetDate

        // Add 0.2s padding past boundary to ensure isInWindow() has crossed into new minute
        let fireDate = targetDate.addingTimeInterval(0.2)
        let interval = max(1.0, fireDate.timeIntervalSince(now))

        let timer = Timer(timeInterval: interval, target: self, selector: #selector(boundaryTimerFired), userInfo: nil, repeats: false)
        timer.tolerance = 1.0
        RunLoop.main.add(timer, forMode: .common)
        boundaryTimer = timer
    }

    @objc private func boundaryTimerFired() {
        boundaryTimer = nil
        nextExpectedBoundaryDate = nil
        evaluateBoundaryTransition(force: true)
        armBoundaryTimer()
    }

    private func evaluateBoundaryTransition(force: Bool = false) {
        guard isEnabled else { return }
        let currentInWindow = isInWindow()

        if force || lastKnownInWindow != currentInWindow {
            lastKnownInWindow = currentInWindow
            if currentInWindow {
                // Reached start boundary: apply chosen lowlight level
                let pos = targetLowlightPosition
                dimmer.position = pos
            } else {
                // Reached end boundary: restore to System
                dimmer.position = 21
            }
            onScheduleUpdate?()
        }
    }

    // MARK: - Recomputation Triggers

    func scheduleSettingChanged() {
        if isEnabled {
            let currentInWindow = isInWindow()
            lastKnownInWindow = currentInWindow
            if currentInWindow {
                dimmer.position = targetLowlightPosition
            } else {
                dimmer.position = 21
            }
            armBoundaryTimer()
        } else {
            boundaryTimer?.invalidate()
            boundaryTimer = nil
            nextExpectedBoundaryDate = nil
            lastKnownInWindow = nil
        }
        onScheduleUpdate?()
    }

    @objc private func systemClockOrTimeZoneChanged() {
        guard isEnabled else { return }
        if mode == .sunsetToSunrise {
            LocationManager.shared.refreshLocation()
        }
        evaluateBoundaryTransition(force: false)
        armBoundaryTimer()
    }

    @objc private func systemWoke() {
        guard isEnabled else { return }
        if mode == .sunsetToSunrise {
            LocationManager.shared.refreshLocation()
        }
        let now = Date()
        let boundaryPassed: Bool
        if let expected = nextExpectedBoundaryDate {
            boundaryPassed = now >= expected
        } else {
            boundaryPassed = true
        }

        evaluateBoundaryTransition(force: boundaryPassed)
        armBoundaryTimer()
    }

    func userMovedSlider(to position: Int) {
        if position >= 0 && position <= 20 {
            targetLowlightPosition = position
        }
    }
}
