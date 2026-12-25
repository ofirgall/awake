import Testing
@testable import Awake

/// A stand-in for `pmset`, so the tests never touch the real setting.
@MainActor
private final class FakeSystem {
    var disabled = false
    var allowed = true
    var calls: [Bool] = []

    var sleepSwitch: SleepSwitch {
        SleepSwitch(
            set: { value in
                self.calls.append(value)
                guard self.allowed else { return "a password is required" }
                self.disabled = value
                return nil
            },
            isSleepDisabled: { self.disabled })
    }
}

@MainActor
struct SleepSwitchTests {
    private let system = FakeSystem()

    @Test func restoresOnlyWhatItDisabled() {
        var sleep = system.sleepSwitch
        #expect(sleep.restore() == nil)
        #expect(system.calls == [])
        #expect(sleep.disable() == nil)
        #expect(sleep.restore() == nil)
        #expect(system.calls == [true, false])
        #expect(!sleep.holdsSleep)
    }

    @Test func missingRule() {
        system.allowed = false
        var sleep = system.sleepSwitch
        #expect(sleep.reset() == nil)
        #expect(sleep.disable() == "a password is required")
        #expect(!sleep.holdsSleep)
    }

    @Test func resetRecoversAfterACrash() {
        system.disabled = true
        var sleep = system.sleepSwitch
        #expect(sleep.reset() == nil)
        #expect(!system.disabled)
    }

    @Test func failedRestoreIsReportedAndRetried() {
        var sleep = system.sleepSwitch
        #expect(sleep.disable() == nil)
        system.allowed = false
        #expect(sleep.restore() != nil)
        system.allowed = true
        #expect(sleep.restore() == nil)
        #expect(!system.disabled)
    }
}
