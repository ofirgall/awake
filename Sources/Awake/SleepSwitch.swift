import Foundation

/// Disables and restores system sleep, the only way to keep a Mac awake with the lid closed.
/// It needs a sudoers rule for exactly these two commands (see README.md).
@MainActor
struct SleepSwitch {
    /// Sets `disablesleep` and returns the error message on failure.
    var set: (_ disabled: Bool) -> String? = { disabled in
        let result = run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", disabled ? "1" : "0"])
        return result.status == 0 ? nil : result.output
    }

    /// The current state of the system, whoever set it.
    var isSleepDisabled: () -> Bool = {
        parseSleepDisabled(run("/usr/bin/pmset", ["-g"]).output)
    }

    /// Whether sleep is disabled by us, or left disabled and still ours to restore.
    private(set) var holdsSleep = false

    /// Returns the error message on failure.
    mutating func disable() -> String? {
        if let error = set(true) { return error }
        holdsSleep = true
        return nil
    }

    /// Restores sleep if we disabled it. Returns the error message if sleep stays disabled.
    mutating func restore() -> String? {
        holdsSleep ? reset() : nil
    }

    /// Restores sleep whatever we think the state is, to recover from a crash. A failure only matters if sleep is
    /// really disabled: without the sudoers rule the command fails on a healthy system too.
    mutating func reset() -> String? {
        let error = set(false)
        holdsSleep = error != nil && isSleepDisabled()
        return holdsSleep ? error : nil
    }
}

/// Whether the sudoers rule for the two commands above is installed. Never asks for a password.
func hasSleepRule() -> Bool {
    let result = run("/usr/bin/sudo", ["-n", "-l"])
    return result.status == 0 && parseSleepRule(result.output)
}

/// Runs a short command and waits for it, without spinning the run loop (which `waitUntilExit` does, letting clicks
/// and timers re-enter the caller).
private func run(_ path: String, _ arguments: [String]) -> (status: Int32, output: String) {
    let process = Process()
    let pipe = Pipe()
    let exited = DispatchSemaphore(value: 0)
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = pipe
    process.standardError = pipe
    process.terminationHandler = { _ in exited.signal() }
    do {
        try process.run()
    } catch {
        return (-1, error.localizedDescription)
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    exited.wait()
    let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return (process.terminationStatus, output)
}
