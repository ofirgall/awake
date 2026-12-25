import AppKit
import os
import ServiceManagement

private let log = Logger(subsystem: "com.ofirgall.awake", category: "onboarding")

/// Names the status item, so that macOS keeps its position under a key we know.
private let statusItemName = "awake"

private enum Key {
    static let defaultDuration = "defaultDuration"
    static let allowDisplaySleep = "allowDisplaySleep"
    static let lidClosed = "lidClosed"
    static let batteryThreshold = "batteryThreshold"
    static let welcomeShown = "welcomeShown"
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
    private lazy var welcome = WelcomeWindow(actions: self)
    private var iconCheck: Timer?
    /// When we created the status item. macOS takes a moment to place it.
    private var statusItemCreated = Date.distantPast
    /// The window opens by itself for a hidden icon only once per launch.
    private var reportedHiddenIcon = false
    private var lastIconReport = ""
    private var sleepRuleInstalled: Bool?
    private var checkingSleepRule = false

    private var isActive: Bool { caffeinate.isRunning }

    func applicationDidFinishLaunching(_ notification: Notification) {
        defaults.register(defaults: [Key.defaultDuration: 0])
        handleSignals()

        // Before anything else: a crash may have left system sleep disabled.
        if let error = sleepSwitch.reset() {
            showAlert("System sleep is still disabled", "Awake could not restore it.\n\n\(error)")
        }

        makeStatusItem()

        caffeinate.onExit = { [weak self] in self?.deactivate() }
        battery.onChange = { [weak self] in self?.checkBattery() }
        battery.startMonitoring()

        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        scheduleIconCheck()
        if !defaults.bool(forKey: Key.welcomeShown) {
            defaults.set(true, forKey: Key.welcomeShown)
            showWelcome()
        }

        // For testing from a terminal: open -a Awake --args --activate
        if CommandLine.arguments.contains("--activate") {
            activate(seconds: defaults.integer(forKey: Key.defaultDuration))
        }
    }

    /// Opening Awake again while it runs (Finder, Raycast, `open -a`) shows the welcome window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWelcome()
        return false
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

    private func makeStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        // Name it before it replaces an old item: releasing that one erases the saved position of the name.
        item.autosaveName = statusItemName
        statusItem = item
        statusItemCreated = Date()
        statusItem.button?.target = self
        statusItem.button?.action = #selector(iconClicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        updateIcon()
    }

    /// Reads where the icon is, and logs it when that changes.
    private func currentIconVisibility() -> IconVisibility {
        let window = statusItem.button?.window
        let onScreen = window?.occlusionState.contains(.visible) ?? false
        let screens = NSScreen.screens.map {
            ScreenGeometry(frame: $0.frame, rightOfNotch: $0.auxiliaryTopRightArea?.minX)
        }
        let autoHides = defaults.bool(forKey: "_HIHideMenuBar")
        let visibility = iconVisibility(
            itemVisible: statusItem.isVisible, window: window?.frame, onScreen: onScreen, screens: screens,
            menuBarAutoHides: autoHides)
        let report = "icon \(visibility.rawValue): isVisible=\(statusItem.isVisible) "
            + "frame=\(window.map { NSStringFromRect($0.frame) } ?? "nil") occlusionVisible=\(onScreen) "
            + "menuBarAutoHides=\(autoHides) screens="
            + screens.map { "\(NSStringFromRect($0.frame)) rightOfNotch=\($0.rightOfNotch ?? -1)" }.joined(separator: ", ")
        if report != lastIconReport {
            lastIconReport = report
            log.notice("\(report, privacy: .public)")
        }
        return visibility
    }

    /// macOS places the item a moment after we create it, so look a few seconds later.
    private func scheduleIconCheck() {
        iconCheck?.invalidate()
        let timer = Timer(timeInterval: 3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIcon() }
        }
        RunLoop.main.add(timer, forMode: .common)
        iconCheck = timer
    }

    private func checkIcon() {
        // Nothing is on screen while it is locked or asleep, so the answer would mean nothing.
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        if session?["CGSSessionScreenIsLocked"] as? Bool == true || CGDisplayIsAsleep(CGMainDisplayID()) != 0 {
            scheduleIconCheck()
            return
        }
        guard currentIconVisibility() != .visible, !reportedHiddenIcon else { return }
        reportedHiddenIcon = true
        showWelcome()
    }

    @objc private func screensChanged() {
        scheduleIconCheck()
    }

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

        menu.addItem(item("Welcome…", #selector(showWelcome)))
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
        setLidClosed(!defaults.bool(forKey: Key.lidClosed))
    }

    @objc private func thresholdChosen(_ sender: NSMenuItem) {
        setBatteryThreshold(sender.tag)
    }

    @objc private func startAtLoginToggled() {
        toggleStartAtLogin()
    }

    // MARK: - Welcome window

    @objc private func showWelcome() {
        welcome.show()
    }

    /// `sudo` can take a moment, so it runs off the main thread and the window catches up.
    private func checkSleepRule() {
        guard !checkingSleepRule else { return }
        checkingSleepRule = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let installed = hasSleepRule()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.checkingSleepRule = false
                    if self.sleepRuleInstalled != installed {
                        self.sleepRuleInstalled = installed
                        log.notice("lid-closed permission installed=\(installed)")
                        self.welcome.refresh()
                    }
                }
            }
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

/// The settings, shared by the menu and the welcome window.
extension AppDelegate: WelcomeActions {
    func welcomeState() -> WelcomeState {
        checkSleepRule()
        return WelcomeState(
            icon: Date().timeIntervalSince(statusItemCreated) < 2.5 ? nil : currentIconVisibility(),
            menuBarAutoHides: defaults.bool(forKey: "_HIHideMenuBar"),
            sleepRuleInstalled: sleepRuleInstalled,
            login: SMAppService.mainApp.status,
            lidClosed: defaults.bool(forKey: Key.lidClosed),
            batteryThreshold: defaults.integer(forKey: Key.batteryThreshold))
    }

    func setLidClosed(_ enabled: Bool) {
        defaults.set(enabled, forKey: Key.lidClosed)
        if isActive {
            if enabled {
                disableSystemSleep()
            } else {
                restoreSystemSleep()
            }
        }
        welcome.refresh()
    }

    func setBatteryThreshold(_ percent: Int) {
        defaults.set(percent, forKey: Key.batteryThreshold)
        checkBattery()
        welcome.refresh()
    }

    func toggleStartAtLogin() {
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
        welcome.refresh()
    }

    func openMenuBarSettings() {
        // The pane is called Menu Bar since macOS 26, and still has the Control Center identifier.
        if let url = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Asks for the rightmost free position, which pushes another item off instead of ours.
    func moveIconRight() {
        NSStatusBar.system.removeStatusItem(statusItem)
        let position = "NSStatusItem Preferred Position \(statusItemName)"
        defaults.set(0, forKey: position)
        makeStatusItem()
        // Saved again for the next launch, after the old item is gone.
        DispatchQueue.main.async { [defaults] in defaults.set(0, forKey: position) }
        log.notice("asked for the rightmost position")
    }
}
