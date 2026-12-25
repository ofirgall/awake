import Foundation

/// The `caffeinate` child that prevents idle sleep while an activation runs.
@MainActor
final class Caffeinate {
    private var process: Process?

    /// Called when the child ends by itself: its timer ran out, or something killed it.
    var onExit: () -> Void = {}

    var isRunning: Bool { process != nil }

    /// Starts a new child, then stops the previous one, so there is no gap in between.
    func start(seconds: Int, allowDisplaySleep: Bool) throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        child.arguments = caffeinateArguments(
            seconds: seconds, allowDisplaySleep: allowDisplaySleep, pid: ProcessInfo.processInfo.processIdentifier)
        child.terminationHandler = { [weak self] ended in
            let id = ObjectIdentifier(ended)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.ended(id) }
            }
        }
        try child.run()
        stop()
        process = child
    }

    func stop() {
        process?.terminate()
        process = nil
    }

    private func ended(_ id: ObjectIdentifier) {
        // A child that we stopped or replaced is of no interest.
        guard let process, ObjectIdentifier(process) == id else { return }
        self.process = nil
        onExit()
    }
}
