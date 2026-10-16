import AppKit

final class ScheduleSettingsWindowController: NSWindowController {
    private let scheduler: Scheduler
    private var modePopUp: NSPopUpButton!
    private var fromLabel: NSTextField!
    private var fromPicker: NSDatePicker!
    private var toLabel: NSTextField!
    private var toPicker: NSDatePicker!
    private var infoLabel: NSTextField!

    init(scheduler: Scheduler) {
        self.scheduler = scheduler

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 290, height: 180),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Schedule"
        window.isReleasedWhenClosed = false
        super.init(window: window)

        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        guard let window, let contentView = window.contentView else { return }

        let scheduleTitle = NSTextField(labelWithString: "Schedule:")
        scheduleTitle.frame = NSRect(x: 20, y: 140, width: 70, height: 20)
        scheduleTitle.font = .systemFont(ofSize: 13, weight: .medium)
        contentView.addSubview(scheduleTitle)

        modePopUp = NSPopUpButton(frame: NSRect(x: 95, y: 138, width: 175, height: 24), pullsDown: false)
        modePopUp.addItems(withTitles: ["Off", "Custom", "Sunset to Sunrise"])
        modePopUp.target = self
        modePopUp.action = #selector(modeChanged)
        contentView.addSubview(modePopUp)

        fromLabel = NSTextField(labelWithString: "From:")
        fromLabel.frame = NSRect(x: 20, y: 95, width: 45, height: 20)
        fromLabel.font = .systemFont(ofSize: 12)
        contentView.addSubview(fromLabel)

        fromPicker = makeTimePicker(hour: scheduler.fromHour, minute: scheduler.fromMinute, action: #selector(fromChanged))
        fromPicker.frame = NSRect(x: 70, y: 93, width: 100, height: 24)
        contentView.addSubview(fromPicker)

        toLabel = NSTextField(labelWithString: "To:")
        toLabel.frame = NSRect(x: 20, y: 60, width: 45, height: 20)
        toLabel.font = .systemFont(ofSize: 12)
        contentView.addSubview(toLabel)

        toPicker = makeTimePicker(hour: scheduler.toHour, minute: scheduler.toMinute, action: #selector(toChanged))
        toPicker.frame = NSRect(x: 70, y: 58, width: 100, height: 24)
        contentView.addSubview(toPicker)

        infoLabel = NSTextField(wrappingLabelWithString: "")
        infoLabel.frame = NSRect(x: 20, y: 52, width: 250, height: 68)
        infoLabel.font = .systemFont(ofSize: 11)
        infoLabel.textColor = .secondaryLabelColor
        contentView.addSubview(infoLabel)

        let doneButton = NSButton(title: "Done", target: self, action: #selector(doneClicked))
        doneButton.frame = NSRect(x: 202, y: 12, width: 68, height: 26)
        doneButton.bezelStyle = .rounded
        doneButton.keyEquivalent = "\r"
        contentView.addSubview(doneButton)

        updateVisibleControls()
    }

    private func makeTimePicker(hour: Int, minute: Int, action: Selector) -> NSDatePicker {
        let picker = NSDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = .hourMinute
        picker.target = self
        picker.action = action
        picker.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)

        var comp = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        comp.hour = hour
        comp.minute = minute
        comp.second = 0
        if let d = Calendar.current.date(from: comp) {
            picker.dateValue = d
        }
        return picker
    }

    private func updateVisibleControls() {
        switch scheduler.mode {
        case .off:
            modePopUp.selectItem(at: 0)
            fromLabel.isHidden = true
            fromPicker.isHidden = true
            toLabel.isHidden = true
            toPicker.isHidden = true
            infoLabel.isHidden = false
            infoLabel.stringValue = "Schedule is turned off."

        case .custom:
            modePopUp.selectItem(at: 1)
            fromLabel.isHidden = false
            fromPicker.isHidden = false
            toLabel.isHidden = false
            toPicker.isHidden = false
            infoLabel.isHidden = true

        case .sunsetToSunrise:
            modePopUp.selectItem(at: 2)
            fromLabel.isHidden = true
            fromPicker.isHidden = true
            toLabel.isHidden = true
            toPicker.isHidden = true
            infoLabel.isHidden = false

            if let summary = scheduler.solarTimesSummary {
                infoLabel.stringValue = "Automatically turns on at sunset and off at sunrise.\n\n\(summary)"
            } else if scheduler.isLocationUnavailableFallback {
                infoLabel.stringValue = "Location permission is needed to determine sunset & sunrise times.\n\nUsing custom schedule (\(scheduler.formattedRange)) until location is available."
            } else {
                infoLabel.stringValue = "Automatically turns on at sunset and off at sunrise."
            }
        }
    }

    func showSettings() {
        var cFrom = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        cFrom.hour = scheduler.fromHour
        cFrom.minute = scheduler.fromMinute
        cFrom.second = 0
        if let d = Calendar.current.date(from: cFrom) { fromPicker.dateValue = d }

        var cTo = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        cTo.hour = scheduler.toHour
        cTo.minute = scheduler.toMinute
        cTo.second = 0
        if let d = Calendar.current.date(from: cTo) { toPicker.dateValue = d }

        updateVisibleControls()
        window?.center()
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func modeChanged() {
        switch modePopUp.indexOfSelectedItem {
        case 0:
            scheduler.mode = .off
        case 1:
            scheduler.mode = .custom
        case 2:
            scheduler.mode = .sunsetToSunrise
        default:
            break
        }
        updateVisibleControls()
    }

    @objc private func fromChanged() {
        let comp = Calendar.current.dateComponents([.hour, .minute], from: fromPicker.dateValue)
        if let h = comp.hour, let m = comp.minute {
            scheduler.fromHour = h
            scheduler.fromMinute = m
        }
    }

    @objc private func toChanged() {
        let comp = Calendar.current.dateComponents([.hour, .minute], from: toPicker.dateValue)
        if let h = comp.hour, let m = comp.minute {
            scheduler.toHour = h
            scheduler.toMinute = m
        }
    }

    @objc private func doneClicked() {
        fromChanged()
        toChanged()
        window?.close()
    }
}
