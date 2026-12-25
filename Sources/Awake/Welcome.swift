import AppKit
import ServiceManagement

/// What the welcome window shows.
struct WelcomeState {
    /// Nil while macOS is still placing the item.
    var icon: IconVisibility?
    var menuBarAutoHides: Bool
    /// Nil until the first check is done.
    var sleepRuleInstalled: Bool?
    var login: SMAppService.Status
    var lidClosed: Bool
    var batteryThreshold: Int
}

/// What the welcome window asks of the app.
@MainActor
protocol WelcomeActions: AnyObject {
    func welcomeState() -> WelcomeState
    func setLidClosed(_ enabled: Bool)
    func setBatteryThreshold(_ percent: Int)
    func toggleStartAtLogin()
    func openMenuBarSettings()
    func moveIconRight()
}

/// An accessory app has no main menu, so the window handles its closing keys itself.
private final class ClosableWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        close()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "w" {
            close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

private enum Glyph {
    case ready, warning, off

    var image: NSImage? {
        let (name, color, label): (String, NSColor, String) = switch self {
        case .ready: ("checkmark.circle.fill", .systemGreen, "Ready")
        case .warning: ("exclamationmark.triangle.fill", .systemOrange, "Needs attention")
        case .off: ("circle", .tertiaryLabelColor, "Off")
        }
        return NSImage(systemSymbolName: name, accessibilityDescription: label)?.withSymbolConfiguration(
            .init(pointSize: 17, weight: .medium).applying(.init(paletteColors: color == .tertiaryLabelColor
                ? [color] : [.white, color])))
    }
}

private let windowWidth: CGFloat = 580
private let margin: CGFloat = 28
/// Room for the text of a row, next to its glyph and control.
private let textWidth: CGFloat = 270
private let controlWidth: CGFloat = 170

@MainActor
private func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular,
                   color: NSColor = .labelColor) -> NSTextField {
    let field = NSTextField(wrappingLabelWithString: text)
    field.font = .systemFont(ofSize: size, weight: weight)
    field.textColor = color
    field.isSelectable = false
    return field
}

@MainActor
private func stack(_ orientation: NSUserInterfaceLayoutOrientation, spacing: CGFloat,
                   _ views: [NSView]) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = orientation
    stack.spacing = spacing
    stack.alignment = orientation == .vertical ? .leading : .centerY
    return stack
}

/// One line of the checklist: glyph, title and explanation, and the control that fixes or changes it.
@MainActor
private final class Row {
    let glyph = NSImageView()
    let detail = label("", size: 11.5, color: .secondaryLabelColor)
    let text: NSStackView
    let controls: NSStackView
    let view: NSStackView

    init(_ title: String, controls views: [NSView]) {
        detail.preferredMaxLayoutWidth = textWidth
        text = stack(.vertical, spacing: 3, [label(title, size: 13, weight: .semibold), detail])
        controls = stack(.vertical, spacing: 6, views)
        controls.alignment = .trailing
        view = stack(.horizontal, spacing: 12, [glyph, text, controls])
        view.edgeInsets = NSEdgeInsets(top: 11, left: 14, bottom: 11, right: 14)
        view.distribution = .fill
        NSLayoutConstraint.activate([
            glyph.widthAnchor.constraint(equalToConstant: 22),
            text.widthAnchor.constraint(equalToConstant: textWidth),
            controls.widthAnchor.constraint(equalToConstant: controlWidth),
            view.widthAnchor.constraint(equalToConstant: windowWidth - 2 * margin),
            // A horizontal stack does not keep its vertical insets on its own.
            view.heightAnchor.constraint(greaterThanOrEqualTo: text.heightAnchor, constant: 24),
            view.heightAnchor.constraint(greaterThanOrEqualTo: controls.heightAnchor, constant: 24),
        ])
    }

    func show(_ state: Glyph, _ explanation: String) {
        glyph.image = state.image
        detail.stringValue = explanation
    }
}

/// The first-run window: a live checklist of everything Awake needs.
@MainActor
final class WelcomeWindow: NSObject, NSWindowDelegate {
    private unowned let actions: WelcomeActions
    private(set) var window: NSWindow?
    private var timer: Timer?

    private lazy var moveButton = button("Move Icon Right", #selector(moveClicked))
    private lazy var settingsButton = button("Open Menu Bar Settings", #selector(settingsClicked))
    private lazy var copyButton = button("Copy", #selector(copyClicked))
    private lazy var loginSwitch = toggle("Start at login", #selector(loginClicked))
    private lazy var lidSwitch = toggle("Keep awake with lid closed", #selector(lidClicked))
    private lazy var thresholdPopup = NSPopUpButton()

    private lazy var iconRow = Row("Menu-bar icon", controls: [moveButton, settingsButton])
    private lazy var ruleRow = Row("Lid-closed permission", controls: [copyButton])
    private lazy var loginRow = Row("Start at login", controls: [loginSwitch])
    private lazy var lidRow = Row("Keep awake with lid closed", controls: [lidSwitch])
    private lazy var batteryRow = Row("Battery threshold", controls: [thresholdPopup])

    private let rule = sleepRule(user: NSUserName())
    private lazy var ruleBox: NSStackView = {
        let code = label(rule, size: 10.5, color: .labelColor)
        code.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
        code.isSelectable = true
        code.preferredMaxLayoutWidth = textWidth
        let hint = label("Install it with: dots apply --with-sudo", size: 11.5, color: .secondaryLabelColor)
        hint.isSelectable = true
        let box = stack(.vertical, spacing: 4, [code, hint])
        box.widthAnchor.constraint(equalToConstant: textWidth).isActive = true
        return box
    }()

    init(actions: WelcomeActions) {
        self.actions = actions
        super.init()
    }

    /// Brings the window to the front. The app stays an accessory, without a Dock icon.
    func show() {
        let window = self.window ?? makeWindow()
        let wasVisible = window.isVisible
        self.window = window
        refresh(force: true)
        if !wasVisible {
            window.center()
        }
        if #available(macOS 14, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        startTimer()
    }

    func refresh() {
        refresh(force: false)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        refresh()
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    // MARK: - Content

    private func refresh(force: Bool) {
        guard let window, force || window.isVisible else { return }
        let state = actions.welcomeState()

        switch state.icon {
        case .visible:
            iconRow.show(.ready, state.menuBarAutoHides
                ? "The cup is in your menu bar. The bar hides itself: move the pointer to the top of the screen."
                : "The cup is in your menu bar.")
        case nil:
            iconRow.show(.off, "Checking…")
        case .behindNotch:
            iconRow.show(.warning, "Hidden: the menu bar is full and the cup is behind the notch. Move it right, or "
                + "turn off other items in Menu Bar settings.")
        case .hidden:
            iconRow.show(.warning, "macOS is hiding the icon. Turn on Awake under Menu Bar › Allow in the Menu Bar.")
        }
        moveButton.isHidden = state.icon != .behindNotch
        settingsButton.isHidden = state.icon == nil || state.icon == .visible

        let installed = state.sleepRuleInstalled
        switch installed {
        case true?: ruleRow.show(.ready, "Awake may turn system sleep off and on again.")
        case false?: ruleRow.show(.warning, "Missing. This sudoers rule allows these two commands only:")
        case nil: ruleRow.show(.off, "Checking…")
        }
        ruleBox.isHidden = installed != false
        copyButton.isHidden = installed != false

        loginSwitch.state = state.login == .enabled ? .on : .off
        switch state.login {
        case .enabled: loginRow.show(.ready, "Awake starts when you log in.")
        case .requiresApproval: loginRow.show(.warning, "Waiting for your approval in Login Items. Click the switch.")
        default: loginRow.show(.off, "Have Awake ready after you log in.")
        }

        lidSwitch.state = state.lidClosed ? .on : .off
        lidSwitch.isEnabled = installed == true
        if installed == false {
            lidRow.show(state.lidClosed ? .warning : .off, "Unavailable until the lid-closed permission is installed.")
        } else {
            lidRow.show(state.lidClosed ? .ready : .off,
                        "Activations keep the Mac running with the lid shut. Mind the heat in a bag.")
        }

        thresholdPopup.selectItem(withTag: state.batteryThreshold)
        batteryRow.show(state.batteryThreshold > 0 ? .ready : .off,
                        "On battery at or below this charge, Awake stops.")

        fit()
    }

    /// Grows or shrinks the window to its content, keeping its top edge in place.
    private func fit() {
        guard let window, let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let height = content.fittingSize.height
        guard abs(content.frame.height - height) > 0.5 else { return }
        var frame = window.frame
        frame.origin.y += frame.height - height
        frame.size.height = height
        window.setFrame(frame, display: true)
    }

    private func makeWindow() -> NSWindow {
        let window = ClosableWindow(
            contentRect: NSRect(x: 0, y: 0, width: windowWidth, height: 600),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Welcome to Awake"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace]
        window.delegate = self
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true

        let cup = NSImageView()
        cup.image = NSImage(systemSymbolName: "cup.and.saucer.fill", accessibilityDescription: "Awake")?
            .withSymbolConfiguration(.init(pointSize: 52, weight: .regular))
        cup.contentTintColor = .controlAccentColor
        let header = stack(.vertical, spacing: 6, [
            cup,
            label("Awake", size: 26, weight: .bold),
            label("Keeps your Mac awake, even with the lid closed.", size: 13, color: .secondaryLabelColor),
        ])
        header.alignment = .centerX

        for percent in batteryThresholds {
            thresholdPopup.addItem(withTitle: percent == 0 ? "Off" : "\(percent)%")
            thresholdPopup.lastItem?.tag = percent
        }
        thresholdPopup.target = self
        thresholdPopup.action = #selector(thresholdClicked)
        thresholdPopup.setAccessibilityLabel("Battery threshold")

        ruleRow.text.addArrangedSubview(ruleBox)

        let rows = [iconRow, ruleRow, loginRow, lidRow, batteryRow]
        let list = stack(.vertical, spacing: 0, [])
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let line = NSBox()
                line.boxType = .separator
                list.addArrangedSubview(line)
                line.widthAnchor.constraint(equalToConstant: windowWidth - 2 * margin - 28).isActive = true
            }
            list.addArrangedSubview(row.view)
        }
        list.alignment = .centerX

        let card = NSBox()
        card.boxType = .custom
        card.titlePosition = .noTitle
        card.cornerRadius = 10
        card.borderWidth = 1
        card.borderColor = .separatorColor
        card.fillColor = .controlBackgroundColor
        card.contentViewMargins = .zero
        list.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(list)
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: card.topAnchor),
            list.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            list.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: card.trailingAnchor),
        ])

        let done = button("Done", #selector(doneClicked))
        done.controlSize = .large
        done.keyEquivalent = "\r"
        done.widthAnchor.constraint(equalToConstant: 160).isActive = true
        let footer = stack(.vertical, spacing: 10, [
            label("Click the cup to start or stop. Right-click it for durations and settings.", size: 11.5,
                  color: .secondaryLabelColor),
            done,
        ])
        footer.alignment = .centerX

        let page = stack(.vertical, spacing: 20, [header, card, footer])
        page.alignment = .centerX
        page.edgeInsets = NSEdgeInsets(top: 36, left: margin, bottom: 22, right: margin)
        page.widthAnchor.constraint(equalToConstant: windowWidth).isActive = true
        window.contentView = page
        return window
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        NSButton(title: title, target: self, action: action)
    }

    private func toggle(_ name: String, _ action: Selector) -> NSSwitch {
        let toggle = NSSwitch()
        toggle.target = self
        toggle.action = action
        toggle.setAccessibilityLabel(name)
        return toggle
    }

    // MARK: - Actions

    @objc private func moveClicked() {
        actions.moveIconRight()
    }

    @objc private func settingsClicked() {
        actions.openMenuBarSettings()
    }

    @objc private func copyClicked() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(rule, forType: .string)
        copyButton.title = "Copied"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            MainActor.assumeIsolated { self?.copyButton.title = "Copy" }
        }
    }

    @objc private func loginClicked() {
        actions.toggleStartAtLogin()
    }

    @objc private func lidClicked() {
        actions.setLidClosed(lidSwitch.state == .on)
    }

    @objc private func thresholdClicked() {
        actions.setBatteryThreshold(thresholdPopup.selectedTag())
    }

    @objc private func doneClicked() {
        window?.close()
    }
}
