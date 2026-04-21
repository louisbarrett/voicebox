import AppKit

/// Modal sheet that captures an arbitrary push-to-talk combination from
/// the user — any set of device-specific modifiers (left/right Option,
/// Fn, etc.), optionally plus one non-modifier key (Space, F13, …).
///
/// How a capture completes:
///   * **Combo with a key** — the moment the user presses any
///     non-modifier key, we store (mask-at-that-instant, keyCode) and
///     enable the Use button.
///   * **Modifier-only combo** — when the user releases every modifier
///     after holding one or more, we store (peak-mask, none) and enable
///     Use.
///
/// Pressing a new combo overwrites the stored one, so the user can try
/// a few options before clicking Use. Escape (with no modifiers held)
/// cancels the sheet.
///
/// The sheet relies on a *local* `NSEvent` monitor — because the sheet
/// becomes key window when presented, keyboard events are delivered to
/// our process and we can both observe and swallow them (so they don't
/// trigger default key-handling like beeps).
final class HotkeyRecorderWindowController: NSWindowController, NSWindowDelegate {
    /// Called with the captured combo when the user clicks "Use".
    var onCaptured: ((PTTKey) -> Void)?
    /// Called when the user clicks Cancel or presses Escape.
    var onCancelled: (() -> Void)?

    private let promptLabel = NSTextField(labelWithString:
        "Press your push-to-talk combo. Press Escape to cancel."
    )
    private let captureLabel = NSTextField(labelWithString: "—")
    private let hintLabel = NSTextField(labelWithString:
        "Tip: you can combine modifiers (e.g. ⌃⌥⌘) with a key (e.g. Space)."
    )
    private let useButton = NSButton()
    private let cancelButton = NSButton()

    private var monitor: Any?
    private var captured: PTTKey?

    /// Current raw modifier bit set (device-specific bits only).
    private var currentMask: UInt = 0
    /// The largest modifier mask observed since the last time we saw
    /// `mask == 0`. Used to commit modifier-only combos when the user
    /// lets go of every modifier — we don't want intermediate transient
    /// states (e.g. Cmd alone on the way to Cmd+Shift) to leak through.
    private var peakMask: UInt = 0

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 210),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Record Push-to-talk"
        window.isReleasedWhenClosed = false
        self.init(window: window)
        window.delegate = self
        buildUI()
    }

    // MARK: - UI construction

    private func buildUI() {
        guard let window, let content = window.contentView else { return }

        promptLabel.alignment = .center
        promptLabel.textColor = .secondaryLabelColor
        promptLabel.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)

        captureLabel.alignment = .center
        captureLabel.font = NSFont.systemFont(
            ofSize: NSFont.systemFontSize + 8,
            weight: .semibold
        )
        captureLabel.textColor = .labelColor

        hintLabel.alignment = .center
        hintLabel.textColor = .tertiaryLabelColor
        hintLabel.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)

        useButton.title = "Use"
        useButton.bezelStyle = .rounded
        useButton.target = self
        useButton.action = #selector(useTapped)
        useButton.isEnabled = false
        // We handle Return explicitly inside the event monitor so it
        // doesn't auto-confirm the sheet.
        useButton.keyEquivalent = ""

        cancelButton.title = "Cancel"
        cancelButton.bezelStyle = .rounded
        cancelButton.target = self
        cancelButton.action = #selector(cancelTapped)
        cancelButton.keyEquivalent = ""

        let buttons = NSStackView(views: [cancelButton, useButton])
        buttons.orientation = .horizontal
        buttons.spacing = 10
        buttons.alignment = .centerY

        let stack = NSStackView(views: [
            promptLabel, captureLabel, hintLabel, buttons
        ])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 24, left: 24, bottom: 20, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
    }

    // MARK: - Presentation

    /// Present as a window-modal sheet on top of `parent`, or as a
    /// free-standing window if `parent` is nil.
    func present(above parent: NSWindow?) {
        guard let window else { return }
        resetCaptureState()
        installMonitor()
        if let parent {
            parent.beginSheet(window) { [weak self] _ in
                self?.removeMonitor()
            }
        } else {
            window.center()
            showWindow(nil)
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func resetCaptureState() {
        captured = nil
        currentMask = 0
        peakMask = 0
        captureLabel.stringValue = "—"
        promptLabel.stringValue = "Press your push-to-talk combo. Press Escape to cancel."
        useButton.isEnabled = false
    }

    // MARK: - Event monitoring

    private func installMonitor() {
        removeMonitor()
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .keyUp, .flagsChanged]
        ) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Returns `nil` to swallow the event (so the sheet doesn't beep or
    /// try to handle the key itself); returns the original event to let
    /// it through.
    private func handle(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .keyDown:
            return handleKeyDown(event)
        case .flagsChanged:
            return handleFlagsChanged(event)
        case .keyUp:
            // We don't need to react to keyUp: mod+key capture fires on
            // the keyDown, and mod-only capture fires when flagsChanged
            // returns the mask to zero.
            return nil
        default:
            return event
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        let rawMask = event.modifierFlags.rawValue & PTTKeyLabel.knownModifierMask
        // Escape with no modifiers cancels. Esc-with-modifiers is a
        // legitimate combo (e.g. ⌘⎋) and falls through to capture.
        if event.keyCode == 0x35, rawMask == 0 {
            cancelTapped()
            return nil
        }
        if event.isARepeat { return nil }
        commit(PTTKey.combo(mask: rawMask, keyCode: event.keyCode))
        // Reset peak — any next burst of modifiers starts fresh.
        peakMask = 0
        return nil
    }

    private func handleFlagsChanged(_ event: NSEvent) -> NSEvent? {
        let mask = event.modifierFlags.rawValue & PTTKeyLabel.knownModifierMask
        currentMask = mask
        if mask != 0 {
            peakMask |= mask
            updateLiveDisplay()
        } else if peakMask != 0 {
            // The user held one or more modifiers and has now released
            // them all — finalize as a modifier-only combo.
            commit(PTTKey.combo(mask: peakMask, keyCode: .max))
            peakMask = 0
        } else {
            // mask == 0 and we never saw anything held — idle noise,
            // ignore (leave the display showing the last captured combo
            // if any, else the placeholder).
        }
        return nil
    }

    private func updateLiveDisplay() {
        // While the user is still holding modifiers, show them live
        // with a trailing ellipsis so it's obvious the capture isn't
        // committed yet.
        let text = PTTKeyLabel.describe(mask: currentMask, keyCode: .max)
        captureLabel.stringValue = (text == "None" ? "—" : text) + " …"
    }

    private func commit(_ key: PTTKey) {
        captured = key
        captureLabel.stringValue = key.label
        useButton.isEnabled = true
        promptLabel.stringValue = "Captured. Click Use or press another combo to replace."
    }

    // MARK: - Actions

    @objc private func useTapped() {
        guard let captured else { return }
        finish(with: captured)
    }

    @objc private func cancelTapped() {
        finish(with: nil)
    }

    private func finish(with result: PTTKey?) {
        removeMonitor()
        if let window, let parent = window.sheetParent {
            parent.endSheet(window)
        } else {
            window?.close()
        }
        if let result {
            onCaptured?(result)
        } else {
            onCancelled?()
        }
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        removeMonitor()
    }
}
