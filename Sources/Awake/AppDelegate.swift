import AppKit
import ServiceManagement

private enum Key {
    static let defaultDuration = "defaultDuration"
    static let allowDisplaySleep = "allowDisplaySleep"
    static let lidClosed = "lidClosed"
    static let batteryThreshold = "batteryThreshold"
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let defaults = UserDefaults.standard
    private let caffeinate = Caffeinate()
    private let battery = Battery()
    private var sleepSwitch = SleepSwitch()
    private var statusItem: NSStatusItem!
    /// End of the running activation, nil if it is indefinite or there is none.
    private var endDate: Date?
    private var endTimer: Timer?
    private var signalSources: [DispatchSourceSignal] = []

    private var isActive: Bool { caffeinate.isRunning }

    func applicationDidFinishLaunching(_ notification: Notification) {
        defaults.register(defaults: [Key.defaultDuration: 0])
        handleSignals()

        // Before anything else: a crash may have left system sleep disabled.
        if let error = sleepSwitch.reset() {
            showAlert("System sleep is still disabled", "Awake could not restore it.\n\n\(error)")
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(iconClicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        updateIcon()

        caffeinate.onExit = { [weak self] in self?.deactivate() }
        battery.onChange = { [weak self] in self?.checkBattery() }
        battery.startMonitoring()

        // For testing from a terminal: open -a Awake --args --activate
        if CommandLine.arguments.contains("--activate") {
            activate(seconds: defaults.integer(forKey: Key.defaultDuration))
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        caffeinate.stop()
        if let error = sleepSwitch.restore() {
            // The run loop is about to end, so this alert cannot be deferred.
            runAlert("System sleep is still disabled", "Awake could not restore it.\n\n\(error)")
        }
    }

    /// `kill` and `pkill` skip `applicationWillTerminate`, so restore sleep here too.
    private func handleSignals() {
        for number in [SIGTERM, SIGINT] {
            // A no-op handler and not SIG_IGN, which `caffeinate` would inherit and then ignore `terminate()`.
            signal(number) { _ in }
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    self?.caffeinate.stop()
                    _ = self?.sleepSwitch.restore()
                    exit(0)
                }
            }
            source.resume()
            signalSources.append(source)
        }
    }

    // MARK: - Activation

    private func activate(seconds: Int) {
        let threshold = defaults.integer(forKey: Key.batteryThreshold)
        if battery.blocks(threshold: threshold) {
            showAlert("Awake did not activate",
                      "The Mac is on battery, at or below the \(threshold)% threshold.")
            return
        }
        guard startCaffeinate(seconds: seconds) else { return }
        schedule(end: seconds > 0 ? Date(timeIntervalSinceNow: TimeInterval(seconds)) : nil)
        updateIcon()
        if defaults.bool(forKey: Key.lidClosed) {
            disableSystemSleep()
        }
    }

    private func deactivate() {
        caffeinate.stop()
        schedule(end: nil)
        updateIcon()
        restoreSystemSleep()
    }

    /// We end a timed activation ourselves: `caffeinate -t` drops its assertion on time, but its process can exit
    /// several seconds late.
    private func schedule(end: Date?) {
        endTimer?.invalidate()
        endTimer = nil
        endDate = end
        guard let end else { return }
        let timer = Timer(fire: end, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.deactivate() }
        }
        RunLoop.main.add(timer, forMode: .common)
        endTimer = timer
    }

    private func startCaffeinate(seconds: Int) -> Bool {
        do {
            try caffeinate.start(seconds: seconds, allowDisplaySleep: defaults.bool(forKey: Key.allowDisplaySleep))
            return true
        } catch {
            showAlert("Awake could not start caffeinate", error.localizedDescription)
            return false
        }
    }

    private func disableSystemSleep() {
        if let error = sleepSwitch.disable() {
            showAlert("Lid-closed mode is unavailable",
                      "The Mac stays awake only while the lid is open. See the README for the sudoers rule.\n\n\(error)")
        }
    }

    private func restoreSystemSleep() {
        if let error = sleepSwitch.restore() {
            showAlert("System sleep is still disabled", "Awake could not restore it.\n\n\(error)")
        }
    }

    private func checkBattery() {
        if isActive && battery.blocks(threshold: defaults.integer(forKey: Key.batteryThreshold)) {
            deactivate()
        }
    }

    // MARK: - Status item

    private func updateIcon() {
        let image = NSImage(systemSymbolName: isActive ? "cup.and.saucer.fill" : "cup.and.saucer",
                            accessibilityDescription: isActive ? "Awake: active" : "Awake: inactive")
        image?.isTemplate = true
        statusItem.button?.image = image
    }

    @objc private func iconClicked() {
        guard let event = NSApp.currentEvent else { return }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            // Attached only while open, so that a left-click stays ours.
            statusItem.menu = makeMenu()
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        } else if isActive {
            deactivate()
        } else {
            activate(seconds: defaults.integer(forKey: Key.defaultDuration))
        }
    }

    // MARK: - Menu

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()

        if isActive {
            let status = endDate.map { remainingTitle($0.timeIntervalSinceNow) } ?? "Active indefinitely"
            menu.addItem(withTitle: status, action: nil, keyEquivalent: "")
            menu.addItem(item("Deactivate", #selector(deactivateChosen)))
            menu.addItem(.separator())
        }

        menu.addItem(submenu("Activate for", durationPresets.map {
            item(durationTitle($0), #selector(durationChosen), value: $0)
        }))
        let defaultDuration = defaults.integer(forKey: Key.defaultDuration)
        menu.addItem(submenu("Default duration", durationPresets.map {
            item(durationTitle($0), #selector(defaultDurationChosen), value: $0, checked: $0 == defaultDuration)
        }))
        menu.addItem(.separator())

        menu.addItem(item("Allow display sleep", #selector(allowDisplaySleepToggled),
                          checked: defaults.bool(forKey: Key.allowDisplaySleep)))
        menu.addItem(item("Keep awake with lid closed", #selector(lidClosedToggled),
                          checked: defaults.bool(forKey: Key.lidClosed)))
        let threshold = defaults.integer(forKey: Key.batteryThreshold)
        menu.addItem(submenu("Battery threshold", batteryThresholds.map {
            item($0 == 0 ? "Off" : "\($0)%", #selector(thresholdChosen), value: $0, checked: $0 == threshold)
        }))
        let login = item("Start at login", #selector(startAtLoginToggled))
        switch SMAppService.mainApp.status {
        case .enabled: login.state = .on
        case .requiresApproval: login.state = .mixed
        default: login.state = .off
        }
        menu.addItem(login)
        menu.addItem(.separator())

        menu.addItem(NSMenuItem(title: "Quit Awake", action: #selector(NSApplication.terminate), keyEquivalent: "q"))
        return menu
    }

    private func item(_ title: String, _ action: Selector, value: Int? = nil, checked: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.tag = value ?? 0
        item.state = checked ? .on : .off
        return item
    }

    private func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        parent.submenu = NSMenu()
        items.forEach { parent.submenu?.addItem($0) }
        return parent
    }

    @objc private func deactivateChosen() {
        deactivate()
    }

    @objc private func durationChosen(_ sender: NSMenuItem) {
        activate(seconds: sender.tag)
    }

    @objc private func defaultDurationChosen(_ sender: NSMenuItem) {
        defaults.set(sender.tag, forKey: Key.defaultDuration)
    }

    @objc private func allowDisplaySleepToggled() {
        defaults.set(!defaults.bool(forKey: Key.allowDisplaySleep), forKey: Key.allowDisplaySleep)
        // Restart with the time that is left, so the change applies to the running activation.
        if isActive {
            let left = endDate.map { max(1, Int($0.timeIntervalSinceNow.rounded(.up))) } ?? 0
            if !startCaffeinate(seconds: left) { deactivate() }
        }
    }

    @objc private func lidClosedToggled() {
        let enabled = !defaults.bool(forKey: Key.lidClosed)
        defaults.set(enabled, forKey: Key.lidClosed)
        guard isActive else { return }
        if enabled {
            disableSystemSleep()
        } else {
            restoreSystemSleep()
        }
    }

    @objc private func thresholdChosen(_ sender: NSMenuItem) {
        defaults.set(sender.tag, forKey: Key.batteryThreshold)
        checkBattery()
    }

    @objc private func startAtLoginToggled() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled: try service.unregister()
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            default: try service.register()
            }
        } catch {
            showAlert("Could not change the login item", error.localizedDescription)
        }
    }

    // MARK: - Alerts

    /// Shows the alert after the current work is done. It goes through the run loop rather than the main dispatch
    /// queue, so that timer ends and signals are still handled while the alert is open.
    private func showAlert(_ title: String, _ text: String) {
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated { self?.runAlert(title, text) }
        }
    }

    private func runAlert(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
