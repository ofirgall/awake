import Combine
import Foundation
import ServiceManagement

/// The state that the icon, the control panel and the welcome window show. `AppDelegate` owns and writes it.
@MainActor
final class AwakeModel: ObservableObject {
    @Published var isActive = false
    /// End of the running activation, nil if it is indefinite or there is none.
    @Published var endDate: Date?
    /// The clock of the countdown, ticking while the panel is open.
    @Published var now = Date()
    @Published var defaultDuration = 0
    @Published var allowDisplaySleep = false
    @Published var lidClosed = false
    @Published var batteryThreshold = 0
    @Published var login = SMAppService.Status.notRegistered
    /// Nil until the first check is done.
    @Published var sleepRuleInstalled: Bool?
    /// Nil while macOS is still placing the item.
    @Published var icon: IconVisibility?
    @Published var menuBarAutoHides = false

    var statusText: String {
        statusLine(active: isActive, secondsLeft: endDate.map { $0.timeIntervalSince(now) })
    }

    /// Publishes only real changes, so that a periodic refresh does not redraw anything.
    func set<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<AwakeModel, Value>, _ value: Value) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }

    func setActivation(_ active: Bool, end: Date?) {
        set(\.now, Date())
        set(\.endDate, end)
        set(\.isActive, active)
    }

    func tick() {
        now = Date()
    }
}

/// What the control panel and the welcome window ask of the app.
@MainActor
protocol AwakeActions: AnyObject {
    /// Reads again what can change outside the app: the icon, the sudoers rule and the login item.
    func refreshState()
    func toggleActivation()
    func setDefaultDuration(_ seconds: Int)
    func setAllowDisplaySleep(_ allowed: Bool)
    func setLidClosed(_ enabled: Bool)
    func setBatteryThreshold(_ percent: Int)
    func toggleStartAtLogin()
    func openMenuBarSettings()
    func moveIconRight()
    func showWelcome()
    func quit()
}
