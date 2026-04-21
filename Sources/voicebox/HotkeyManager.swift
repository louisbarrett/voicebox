import AppKit

/// Global push-to-talk observer.
///
/// A PTT binding is any combination of:
///   * zero or more device-specific modifier bits (OR'd into `modifierMask`)
///   * an optional virtual key code (`keyCode`, or `UInt16.max` when none)
///
/// The manager fires `onKeyDown` the moment the binding becomes fully
/// satisfied — i.e. every required modifier bit is held *and*, if the
/// binding includes a non-modifier key, that key is currently physically
/// down — and fires `onKeyUp` when the binding transitions out of that
/// state. Releasing *any* required key / modifier immediately ends the
/// session, which is what push-to-talk users expect.
///
/// Global event monitors are observer-only (they don't consume events),
/// so choose bindings that don't collide with common system shortcuts —
/// the user's space bar will still produce a space even when Space is
/// part of the PTT combo.
final class HotkeyManager {
    var onKeyDown: (() -> Void)?
    var onKeyUp: (() -> Void)?

    private var flagsMonitor: Any?
    private var keyDownMonitor: Any?
    private var keyUpMonitor: Any?

    /// The binding we're currently watching for. Cached at `register()`
    /// time so we don't re-read `Settings` on every event.
    private var pttKey: PTTKey = Settings.pttKey

    /// Latest known state of the PTT combo. `isDown` is the edge-triggered
    /// public output (what callbacks see); `keyHeld` and `modsSatisfied`
    /// are the two inputs whose AND drives `isDown`.
    private var isDown = false
    private var keyHeld = false
    private var modsSatisfied = false

    func register() {
        unregister()
        pttKey = Settings.pttKey
        // If the binding has no modifier requirement, the modifier
        // condition is trivially satisfied at all times.
        modsSatisfied = (pttKey.modifierMask == 0)
        keyHeld = false
        isDown = false

        // `flagsChanged` is needed for every binding type: modifier-only
        // bindings fire straight from these events, and chord bindings
        // also have to release when one of their modifiers is let go
        // even while the non-modifier key is still physically down.
        flagsMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: .flagsChanged
        ) { [weak self] event in
            self?.handleFlags(event)
        }

        if pttKey.hasRegularKey {
            keyDownMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: .keyDown
            ) { [weak self] event in
                self?.handleKeyDown(event)
            }
            keyUpMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: .keyUp
            ) { [weak self] event in
                self?.handleKeyUp(event)
            }
        }
    }

    func unregister() {
        for monitor in [flagsMonitor, keyDownMonitor, keyUpMonitor] {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
        flagsMonitor = nil
        keyDownMonitor = nil
        keyUpMonitor = nil
        // If we were mid-PTT when the caller nuked the monitors, pretend
        // the user released the key so the transcription pipeline doesn't
        // get stuck in `.recording`.
        let wasDown = isDown
        isDown = false
        keyHeld = false
        if wasDown {
            DispatchQueue.main.async { [weak self] in self?.onKeyUp?() }
        }
    }

    /// Re-read `Settings.pttKey` and swap monitors accordingly.
    func reload() { register() }

    deinit { unregister() }

    // MARK: - Event handling

    private func handleFlags(_ event: NSEvent) {
        updateModifierState(event.modifierFlags)
        reevaluate()
    }

    private func handleKeyDown(_ event: NSEvent) {
        // `modifierFlags` on the keyDown reports the modifier state at
        // the moment the key went down, which is exactly what we want
        // for deciding whether the combo is satisfied at that instant.
        updateModifierState(event.modifierFlags)
        if event.keyCode == pttKey.keyCode, !event.isARepeat {
            keyHeld = true
        }
        reevaluate()
    }

    private func handleKeyUp(_ event: NSEvent) {
        updateModifierState(event.modifierFlags)
        if event.keyCode == pttKey.keyCode {
            keyHeld = false
        }
        reevaluate()
    }

    private func updateModifierState(_ flags: NSEvent.ModifierFlags) {
        let mask = pttKey.modifierMask
        if mask == 0 {
            modsSatisfied = true
        } else {
            // Every required bit must be on. Extra bits (e.g. the user
            // happens to be holding Shift in addition to the configured
            // Right Option) don't disqualify.
            modsSatisfied = (flags.rawValue & mask) == mask
        }
    }

    private func reevaluate() {
        let pressed: Bool
        if pttKey.hasRegularKey {
            pressed = keyHeld && modsSatisfied
        } else {
            // A pure "mask == 0, keyCode == .max" binding is a no-op; it
            // would otherwise trigger constantly because modsSatisfied
            // is always true. That shape isn't producible from the UI.
            pressed = pttKey.modifierMask != 0 && modsSatisfied
        }

        if pressed, !isDown {
            isDown = true
            DispatchQueue.main.async { [weak self] in self?.onKeyDown?() }
        } else if !pressed, isDown {
            isDown = false
            DispatchQueue.main.async { [weak self] in self?.onKeyUp?() }
        }
    }
}
