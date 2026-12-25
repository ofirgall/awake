import Testing
@testable import Awake
import CoreGraphics

@Test(arguments: durationPresets, [false, true])
func caffeinate(seconds: Int, allowDisplaySleep: Bool) {
    let arguments = caffeinateArguments(seconds: seconds, allowDisplaySleep: allowDisplaySleep, pid: 42)
    let flags = [allowDisplaySleep ? "-i" : "-di", "-w", "42"]
    #expect(arguments == (seconds == 0 ? flags : flags + ["-t", "\(seconds)"]))
}

@Test func presets() {
    #expect(durationPresets.map(durationTitle) == ["5 min", "15 min", "30 min", "1 h", "2 h", "5 h", "Indefinitely"])
}

@Test func remaining() {
    #expect(remainingTitle(1) == "1 min remaining")
    #expect(remainingTitle(299) == "5 min remaining")
    #expect(remainingTitle(3600) == "1 h 0 min remaining")
    #expect(remainingTitle(5400) == "1 h 30 min remaining")
}

@Test func batteryBelowAtAndAboveThreshold() {
    #expect(batteryBlocks(onBattery: true, charge: 19, threshold: 20))
    #expect(batteryBlocks(onBattery: true, charge: 20, threshold: 20))
    #expect(!batteryBlocks(onBattery: true, charge: 21, threshold: 20))
}

@Test func batteryIgnoredOnACWhenOffOrAbsent() {
    #expect(!batteryBlocks(onBattery: false, charge: 5, threshold: 20))
    #expect(!batteryBlocks(onBattery: true, charge: 0, threshold: 0))
    #expect(!batteryBlocks(onBattery: true, charge: nil, threshold: 20))
}

@Test func sleepDisabled() {
    #expect(parseSleepDisabled("System-wide power settings:\n SleepDisabled\t\t1\n"))
    #expect(!parseSleepDisabled("System-wide power settings:\n SleepDisabled\t\t0\n"))
    #expect(!parseSleepDisabled(" sleep                1\n"))
}

@Test func sleepRuleListing() {
    let listing = "User a may run the following commands on b:\n    (ALL) ALL\n    \(sleepRuleCommands)\n"
    #expect(parseSleepRule(listing))
    #expect(!parseSleepRule("    (ALL) ALL\n"))
    #expect(!parseSleepRule("    (root) NOPASSWD: /usr/bin/pmset -a disablesleep 0\n"))
    #expect(!parseSleepRule("    \(sleepRuleCommands), /bin/sh\n"))
    #expect(!parseSleepRule("sudo: a password is required"))
}

private let notched = ScreenGeometry(frame: CGRect(x: 0, y: 0, width: 1512, height: 982), rightOfNotch: 848)

private func visibility(x: Double, y: Double, onScreen: Bool = true, autoHides: Bool = false,
                        itemVisible: Bool = true) -> IconVisibility {
    iconVisibility(itemVisible: itemVisible, window: CGRect(x: x, y: y, width: 38, height: 33), onScreen: onScreen,
                   screens: [notched], menuBarAutoHides: autoHides)
}

@Test func iconInTheMenuBar() {
    #expect(visibility(x: 1227, y: 949) == .visible)
    #expect(visibility(x: 1227, y: 949, onScreen: false) == .hidden)
    #expect(visibility(x: 1227, y: 949, itemVisible: false) == .hidden)
}

@Test func iconBehindTheNotch() {
    #expect(visibility(x: 518, y: 982, onScreen: false, autoHides: true) == .behindNotch)
    #expect(visibility(x: 839, y: 949) == .behindNotch)
}

@Test func iconWithTheMenuBarAway() {
    #expect(visibility(x: 1227, y: 982, onScreen: false, autoHides: true) == .visible)
    #expect(visibility(x: 1227, y: 982, onScreen: false) == .hidden)
}

@Test func iconOffEveryScreen() {
    #expect(visibility(x: -100, y: 949) == .hidden)
    #expect(visibility(x: 0, y: -33) == .hidden)
    #expect(iconVisibility(itemVisible: true, window: nil, onScreen: false, screens: [notched],
                           menuBarAutoHides: false) == .hidden)
}
