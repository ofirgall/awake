import AppKit
import Combine
import SwiftUI

/// Borderless panels refuse to become key by default, and then neither the controls nor Escape would work.
private final class KeyPanel: NSPanel {
    var onCancel: () -> Void = {}

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onCancel()
    }
}

/// Without this, the first click into a panel that is not key only focuses it.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Shows `PanelView` under the menu-bar icon, without activating the app, so a full-screen space stays in front.
@MainActor
final class ControlPanel {
    private let model: AwakeModel
    private unowned let actions: AwakeActions
    /// The window of the status item, which holds the icon.
    private let iconWindow: () -> NSWindow?

    private var panel: KeyPanel?
    private var topLeft = CGPoint.zero
    private var monitors: [Any] = []
    private var observers: Set<AnyCancellable> = []
    private var timer: Timer?

    init(model: AwakeModel, actions: AwakeActions, iconWindow: @escaping () -> NSWindow?) {
        self.model = model
        self.actions = actions
        self.iconWindow = iconWindow
    }

    var isShown: Bool { panel?.isVisible ?? false }

    func toggle() {
        if isShown { close() } else { show() }
    }

    func show() {
        actions.refreshState()
        model.tick()
        let panel = self.panel ?? makePanel()
        self.panel = panel

        let screens = NSScreen.screens.map {
            PanelScreen(frame: $0.frame, visibleFrame: $0.visibleFrame, rightOfNotch: $0.auxiliaryTopRightArea?.minX)
        }
        let main = NSScreen.main.flatMap { NSScreen.screens.firstIndex(of: $0) } ?? 0
        let size = panel.contentView?.fittingSize ?? .zero
        topLeft = panelTopLeft(width: size.width, icon: iconWindow()?.frame, screens: screens, main: main)
        fit()
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
        startWatching()
    }

    func close() {
        guard let panel, panel.isVisible else { return }
        stopWatching()
        panel.orderOut(nil)
    }

    /// Sizes the panel to its content, keeping its top edge in place.
    private func fit() {
        guard let panel, let content = panel.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        let frame = CGRect(x: topLeft.x, y: topLeft.y - size.height, width: size.width, height: size.height)
        guard panel.frame != frame else { return }
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    private func makePanel() -> KeyPanel {
        let panel = KeyPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: 500),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.onCancel = { [weak self] in self?.close() }
        panel.title = "Awake"
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow
        panel.contentView = FirstClickHostingView(rootView: PanelView(model: model, actions: actions))
        return panel
    }

    // MARK: - While open

    private func startWatching() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        // Clicks in other apps. A click on the icon can show up here too, and the icon has its own action, which
        // would reopen a panel that we closed.
        let global = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.iconWindow()?.frame.contains(NSEvent.mouseLocation) != true { self?.close() }
            }
        }
        // Clicks in our other windows, and Escape.
        let local = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown)) { [weak self] event in
            let isKey = event.type == .keyDown
            let inWindow = event.window.map(ObjectIdentifier.init)
            let escape = isKey && event.keyCode == 53
            let swallow = MainActor.assumeIsolated {
                guard let self, let panel = self.panel else { return false }
                let ours = inWindow == ObjectIdentifier(panel)
                if escape && ours {
                    self.close()
                    return true
                }
                let onIcon = inWindow != nil && inWindow == self.iconWindow().map(ObjectIdentifier.init)
                if !isKey && !ours && !onIcon { self.close() }
                return false
            }
            return swallow ? nil : event
        }
        monitors = [global, local].compactMap { $0 }

        // Switching apps with the keyboard leaves no click to see.
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.close() } }
            .store(in: &observers)
        // A caption can wrap differently after a change. The model announces it before it happens, hence later.
        model.objectWillChange.receive(on: DispatchQueue.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.fit() } }
            .store(in: &observers)

        var ticks = 0
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.model.tick()
                ticks += 1
                if ticks % 2 == 0 { self.actions.refreshState() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopWatching() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        observers = []
        timer?.invalidate()
        timer = nil
    }
}
