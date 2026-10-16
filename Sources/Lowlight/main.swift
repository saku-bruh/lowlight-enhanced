import AppKit

if CommandLine.arguments.contains("--enable-login") ||
   CommandLine.arguments.contains("--disable-login") {
    let on = CommandLine.arguments.contains("--enable-login")
    let ok = LoginItem.setEnabled(on)
    print("login item \(on ? "enabled" : "disabled"): \(ok ? "ok" : "FAILED") (status \(LoginItem.status.rawValue))")
    exit(ok ? 0 : 1)
}

guard let backlight = Backlight() else {
    print("No controllable keyboard backlight (needs an Apple Silicon MacBook).")
    if !CommandLine.arguments.contains("--duty") {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Lowlight can't control this keyboard"
        alert.informativeText = "Lowlight needs an Apple Silicon MacBook with a built-in backlit keyboard. If this Mac has one, a macOS update may have changed the private API it uses."
        let loginOn = LoginItem.isEnabled || LoginItem.hasLegacyAgent
        if loginOn {
            alert.informativeText += " Open at Login has been turned off."
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0.0"
        alert.informativeText += "\n\nLowlight \(version)"
        alert.addButton(withTitle: "Quit")
        _ = alert.runModal()
        if loginOn {
            LoginItem.setEnabled(false)
            LoginItem.removeLegacyAgent()
        }
    }
    exit(0)
}

if CommandLine.arguments.contains("--duty") {
    print(backlight.duty.map { "\($0)" } ?? "off", "brightness", backlight.brightness)
    exit(0)
}

let bundleID = Bundle.main.bundleIdentifier ?? "dev.isaacharper.lowlight"
if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
    .contains(where: { $0.processIdentifier != getpid() }) {
    exit(0)
}

let dimmer = Dimmer(backlight: backlight)
let app = NSApplication.shared
let delegate = AppDelegate(dimmer: dimmer)
app.delegate = delegate
app.setActivationPolicy(.accessory)

signal(SIGTERM, SIG_IGN)
let sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
sigterm.setEventHandler {
    RunLoop.main.perform(inModes: [.common]) { NSApp.terminate(nil) }
    CFRunLoopWakeUp(CFRunLoopGetMain())
}
sigterm.resume()

app.run()
