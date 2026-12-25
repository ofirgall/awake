import Testing
@testable import Awake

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
