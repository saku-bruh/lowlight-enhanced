import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let dimmer: Dimmer
    private let scheduler: Scheduler
    private lazy var scheduleSettingsController = ScheduleSettingsWindowController(scheduler: scheduler)
    private var statusItem: NSStatusItem!

    private let titleLabel = NSTextField(labelWithString: "Level: Below min 10/20")
    private let slider = NSSlider(value: 10, minValue: 0, maxValue: 21, target: nil, action: nil)
    private var scheduleMenuItem: NSMenuItem!
    private var scheduleSubmenu: NSMenu!
    private var scheduleStatusItem: NSMenuItem!
    private var scheduleFallbackItem: NSMenuItem!
    private var openLocationSettingsItem: NSMenuItem!
    private var loginItem: NSMenuItem!

    init(dimmer: Dimmer) {
        self.dimmer = dimmer
        self.scheduler = Scheduler(dimmer: dimmer)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "moon.stars", accessibilityDescription: "Lowlight")

        let menu = NSMenu()
        menu.delegate = self

        let headerItem = NSMenuItem()
        headerItem.view = makeHeaderControlView()
        menu.addItem(headerItem)

        menu.addItem(.separator())

        scheduleMenuItem = NSMenuItem(title: "Schedule", action: nil, keyEquivalent: "")
        scheduleSubmenu = NSMenu()
        scheduleMenuItem.submenu = scheduleSubmenu
        menu.addItem(scheduleMenuItem)

        scheduleStatusItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        scheduleStatusItem.isEnabled = false
        menu.addItem(scheduleStatusItem)

        scheduleFallbackItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        scheduleFallbackItem.isEnabled = false
        menu.addItem(scheduleFallbackItem)

        openLocationSettingsItem = addItem(to: menu, "Open Location Settings…", #selector(openLocationSettings))

        menu.addItem(.separator())
        loginItem = addItem(to: menu, "Open at Login", #selector(toggleLogin))
        menu.addItem(.separator())
        let versionItem = NSMenuItem(title: "Lowlight 2.0.0", action: nil, keyEquivalent: "")
        versionItem.isEnabled = false
        menu.addItem(versionItem)
        addItem(to: menu, "Quit Lowlight", #selector(quit), key: "q")
        statusItem.menu = menu
        LoginItem.migrateLegacyAgent()

        dimmer.onStateUpdate = { [weak self] in
            DispatchQueue.main.async {
                self?.updateUI()
            }
        }

        dimmer.onExternalChange = { [weak self] pos in
            DispatchQueue.main.async {
                self?.scheduler.userMovedSlider(to: pos)
            }
        }

        scheduler.onScheduleUpdate = { [weak self] in
            DispatchQueue.main.async {
                self?.updateUI()
                self?.updateScheduleUI()
            }
        }

        updateUI()
        updateScheduleUI()

        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: "didOnboard") ||
            (isInstalled && defaults.bool(forKey: "needsLoginOffer") && !LoginItem.isEnabled) {
            DispatchQueue.main.async { self.onboard() }
        }
    }

    private func makeHeaderControlView() -> NSView {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 68))

        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.frame = NSRect(x: 14, y: 44, width: 252, height: 18)

        slider.frame = NSRect(x: 14, y: 22, width: 252, height: 20)
        slider.minValue = 0
        slider.maxValue = 21
        slider.numberOfTickMarks = 0
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(sliderMoved)
        slider.doubleValue = Double(dimmer.position)

        let offLabel = NSTextField(labelWithString: "Off")
        offLabel.font = .systemFont(ofSize: 9.5)
        offLabel.textColor = .tertiaryLabelColor
        offLabel.frame = NSRect(x: 14, y: 4, width: 40, height: 14)

        let subLabel = NSTextField(labelWithString: "Below min (1–20)")
        subLabel.font = .systemFont(ofSize: 9.5)
        subLabel.textColor = .tertiaryLabelColor
        subLabel.alignment = .center
        subLabel.frame = NSRect(x: 65, y: 4, width: 140, height: 14)

        let sysLabel = NSTextField(labelWithString: "System")
        sysLabel.font = .systemFont(ofSize: 9.5)
        sysLabel.textColor = .tertiaryLabelColor
        sysLabel.alignment = .right
        sysLabel.frame = NSRect(x: 210, y: 4, width: 56, height: 14)

        [titleLabel, slider, offLabel, subLabel, sysLabel].forEach(view.addSubview)
        return view
    }

    private func updateUI() {
        slider.doubleValue = Double(dimmer.position)
        titleLabel.stringValue = "Level: \(dimmer.levelLabel)"
    }

    private func updateScheduleUI() {
        switch scheduler.mode {
        case .off:
            scheduleMenuItem.title = "Schedule: Off"
            scheduleMenuItem.state = .off
        case .custom:
            scheduleMenuItem.title = "Schedule: Custom (\(scheduler.formattedCustomRange))"
            scheduleMenuItem.state = .on
        case .sunsetToSunrise:
            scheduleMenuItem.title = "Schedule: Sunset – Sunrise"
            scheduleMenuItem.state = .on
        }

        scheduleSubmenu.removeAllItems()

        let offItem = NSMenuItem(title: "Off", action: #selector(selectScheduleModeOff), keyEquivalent: "")
        offItem.target = self
        offItem.state = (scheduler.mode == .off) ? .on : .off
        scheduleSubmenu.addItem(offItem)

        let sunsetItem = NSMenuItem(title: "Sunset to Sunrise", action: #selector(selectScheduleModeSunset), keyEquivalent: "")
        sunsetItem.target = self
        sunsetItem.state = (scheduler.mode == .sunsetToSunrise) ? .on : .off
        scheduleSubmenu.addItem(sunsetItem)

        let customItem = NSMenuItem(title: "Custom (\(scheduler.formattedCustomRange))", action: #selector(selectScheduleModeCustom), keyEquivalent: "")
        customItem.target = self
        customItem.state = (scheduler.mode == .custom) ? .on : .off
        scheduleSubmenu.addItem(customItem)

        scheduleSubmenu.addItem(.separator())
        let editItem = NSMenuItem(title: "Edit Custom Hours…", action: #selector(openScheduleSettings), keyEquivalent: "")
        editItem.target = self
        scheduleSubmenu.addItem(editItem)

        if scheduler.mode == .sunsetToSunrise {
            if let solarTimes = scheduler.solarTimesSummary {
                scheduleStatusItem.title = "    " + solarTimes
                scheduleStatusItem.isHidden = false
                scheduleFallbackItem.isHidden = true
                openLocationSettingsItem.isHidden = true
            } else if LocationManager.shared.isDenied {
                scheduleStatusItem.title = "    Location denied"
                scheduleStatusItem.isHidden = false
                scheduleFallbackItem.title = "    Location unavailable, using \(scheduler.formattedCustomRange)"
                scheduleFallbackItem.isHidden = false
                openLocationSettingsItem.isHidden = false
            } else {
                scheduleStatusItem.title = "    Waiting for location"
                scheduleStatusItem.isHidden = false
                scheduleFallbackItem.title = "    Location unavailable, using \(scheduler.formattedCustomRange)"
                scheduleFallbackItem.isHidden = false
                openLocationSettingsItem.isHidden = true
            }
        } else {
            scheduleStatusItem.isHidden = true
            scheduleFallbackItem.isHidden = true
            openLocationSettingsItem.isHidden = true
        }
    }

    @objc private func selectScheduleModeOff() {
        scheduler.mode = .off
        updateScheduleUI()
        updateUI()
    }

    @objc private func selectScheduleModeSunset() {
        scheduler.mode = .sunsetToSunrise
        updateScheduleUI()
        updateUI()
    }

    @objc private func selectScheduleModeCustom() {
        scheduler.mode = .custom
        updateScheduleUI()
        updateUI()
    }

    @objc private func openScheduleSettings() {
        scheduleSettingsController.showSettings()
    }

    @objc private func openLocationSettings() {
        LocationManager.openLocationSettings()
    }

    @objc private func sliderMoved() {
        let rounded = max(0, min(21, Int(slider.doubleValue.rounded())))
        if slider.doubleValue != Double(rounded) {
            slider.doubleValue = Double(rounded)
        }
        if rounded != dimmer.position {
            dimmer.position = rounded
            titleLabel.stringValue = "Level: \(dimmer.levelLabel)"
            scheduler.userMovedSlider(to: rounded)
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        dimmer.syncWithHardware()
        updateUI()
        updateScheduleUI()
        loginItem.state = LoginItem.isEnabled ? .on : .off
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMenu()
        return false
    }

    private func onboard() {
        UserDefaults.standard.set(true, forKey: "didOnboard")
        UserDefaults.standard.set(!isInstalled, forKey: "needsLoginOffer")
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Lowlight is active in your menu bar"
        alert.informativeText = "Lowlight controls your MacBook keyboard backlight with discrete steps below Apple's minimum."
        if isInstalled {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Open at Login"
            alert.suppressionButton?.state = .on
        } else {
            alert.informativeText += " To open it at login, move Lowlight to Applications first."
        }
        alert.runModal()
        let login = alert.suppressionButton?.state == .on
        if isInstalled && login != LoginItem.isEnabled { setLogin(login) }
        DispatchQueue.main.async { self.showMenu() }
    }

    private var isInstalled: Bool {
        let path = Bundle.main.bundlePath
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return !path.contains("/AppTranslocation/") &&
            (path.hasPrefix("/Applications/") || path.hasPrefix(home + "/Applications/"))
    }

    private var statusItemOnScreen: Bool {
        guard let window = statusItem.button?.window, window.occlusionState.contains(.visible),
              let screen = window.screen else { return false }
        guard let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else { return true }
        let x = window.frame.midX
        return x < left.maxX || x > right.minX
    }

    private func showMenu() {
        if statusItemOnScreen {
            statusItem.button?.performClick(nil)
            return
        }
        NSApp.activate()
        statusItem.menu?.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @discardableResult
    private func addItem(to menu: NSMenu, _ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
        return item
    }

    func applicationWillTerminate(_ notification: Notification) {
        dimmer.releaseToFloor()
        LoginItem.removeLegacyAgent()
    }

    @objc private func toggleLogin() {
        setLogin(!LoginItem.isEnabled)
    }

    private func setLogin(_ enabled: Bool) {
        guard !LoginItem.setEnabled(enabled) else { return }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Couldn't Turn \(enabled ? "On" : "Off") Open at Login"
        alert.informativeText = "\(enabled ? "Add" : "Remove") Lowlight in System Settings > General > Login Items & Extensions."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "OK")
        if alert.runModal() == .alertFirstButtonReturn {
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
