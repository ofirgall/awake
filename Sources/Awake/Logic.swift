// Pure decisions, kept free of AppKit and system calls so they can be unit-tested.

/// Duration presets of the menu, in seconds. 0 means indefinitely.
let durationPresets = [5 * 60, 15 * 60, 30 * 60, 3600, 2 * 3600, 5 * 3600, 0]

/// Battery threshold choices in percent. 0 means off.
let batteryThresholds = [0, 10, 20, 30, 50]

func durationTitle(_ seconds: Int) -> String {
    if seconds == 0 { return "Indefinitely" }
    if seconds % 3600 == 0 { return "\(seconds / 3600) h" }
    return "\(seconds / 60) min"
}

func remainingTitle(_ seconds: Double) -> String {
    let minutes = max(1, Int((seconds / 60).rounded(.up)))
    let time = minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    return "\(time) remaining"
}

/// `-w` ties the assertion to our process, so macOS drops it even if we are killed.
func caffeinateArguments(seconds: Int, allowDisplaySleep: Bool, pid: Int32) -> [String] {
    var arguments = [allowDisplaySleep ? "-i" : "-di", "-w", String(pid)]
    if seconds > 0 {
        arguments += ["-t", String(seconds)]
    }
    return arguments
}

/// Whether the battery forbids an activation. `charge` is nil on a Mac without a battery.
func batteryBlocks(onBattery: Bool, charge: Int?, threshold: Int) -> Bool {
    guard threshold > 0, onBattery, let charge else { return false }
    return charge <= threshold
}

/// Reads `SleepDisabled` from the output of `pmset -g`.
func parseSleepDisabled(_ pmsetOutput: String) -> Bool {
    pmsetOutput.split(separator: "\n").contains { line in
        line.split(whereSeparator: \.isWhitespace) == ["SleepDisabled", "1"]
    }
}
