import Foundation

/// Persisted push-to-talk key / combination selection.
///
/// A PTT binding is the union of:
///   * an optional **modifier mask** — OR of device-specific bits in
///     `NSEvent.modifierFlags.rawValue` (which lets us distinguish left
///     vs right). Zero means "no modifiers required".
///   * an optional **virtual key code** — `UInt16.max` means "no regular
///     key required, this is a modifier-only combo".
///
/// The three legal shapes are therefore:
///   * `(mask != 0, keyCode == .max)` — pure modifier combo, e.g. Right
///     Option, or Right Command + Right Option.
///   * `(mask == 0, keyCode != .max)` — bare non-modifier key, e.g. F13.
///   * `(mask != 0, keyCode != .max)` — chord, e.g. Control + Option + Space
///     or Left Command + Shift + R.
struct PTTKey: Equatable, Codable {
    let label: String
    /// OR of device-specific modifier bits that must all be held. Zero
    /// means no modifier is required.
    let modifierMask: UInt
    /// Virtual key code of the non-modifier key that must be held, or
    /// `UInt16.max` when this is a modifier-only combo.
    let keyCode: UInt16

    /// True when this binding has no non-modifier key (e.g. Right Option,
    /// Fn + Right Command). Drives which event monitors `HotkeyManager`
    /// installs.
    var isModifierOnly: Bool { keyCode == .max }
    /// True when this binding includes a non-modifier key (F13, Space,
    /// Cmd+Shift+Space, …).
    var hasRegularKey: Bool { keyCode != .max }

    static func modifier(_ label: String, _ mask: UInt) -> PTTKey {
        PTTKey(label: label, modifierMask: mask, keyCode: .max)
    }

    static func regular(_ label: String, _ keyCode: UInt16) -> PTTKey {
        PTTKey(label: label, modifierMask: 0, keyCode: keyCode)
    }

    /// Build a combo from raw mask / keyCode bits, auto-computing the
    /// human label from `PTTKeyLabel`. Used by the hotkey recorder.
    static func combo(mask: UInt, keyCode: UInt16) -> PTTKey {
        PTTKey(
            label: PTTKeyLabel.describe(mask: mask, keyCode: keyCode),
            modifierMask: mask,
            keyCode: keyCode
        )
    }
}

/// Maps raw modifier bits and virtual key codes to the human-readable
/// strings we show in the UI ("Right Option", "Space", "F13", …). Also
/// exposes the set of modifier bits we *know about*, so the recorder can
/// strip out noise bits (caps lock, numeric pad, etc.) that sneak into
/// `NSEvent.modifierFlags.rawValue`.
enum PTTKeyLabel {
    /// Ordered list of (bit, label) pairs. Iteration order is also the
    /// order used to assemble combo labels so "Control + Option + Shift
    /// + Command + <key>" always reads in the canonical Apple order.
    static let modifierBits: [(mask: UInt, label: String)] = [
        (0x00800000, "Fn"),
        (0x00000001, "Left Control"),
        (0x00002000, "Right Control"),
        (0x00000020, "Left Option"),
        (0x00000040, "Right Option"),
        (0x00000002, "Left Shift"),
        (0x00000004, "Right Shift"),
        (0x00000008, "Left Command"),
        (0x00000010, "Right Command"),
    ]

    /// OR of every bit in `modifierBits`. Used by the recorder to mask
    /// out bits we don't recognize (caps lock, help key, numeric pad
    /// indicator, etc.) before storing the combo.
    static let knownModifierMask: UInt = {
        var m: UInt = 0
        for pair in modifierBits { m |= pair.mask }
        return m
    }()

    /// Virtual key code → human name. Covers the Carbon `kVK_*` codes
    /// that appear on typical keyboards. Unknown codes fall back to
    /// "Key 0x??".
    private static let keyCodeNames: [UInt16: String] = [
        0x00: "A", 0x01: "S", 0x02: "D", 0x03: "F", 0x04: "H",
        0x05: "G", 0x06: "Z", 0x07: "X", 0x08: "C", 0x09: "V",
        0x0B: "B", 0x0C: "Q", 0x0D: "W", 0x0E: "E", 0x0F: "R",
        0x10: "Y", 0x11: "T",
        0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4", 0x16: "6",
        0x17: "5", 0x18: "=", 0x19: "9", 0x1A: "7", 0x1B: "-",
        0x1C: "8", 0x1D: "0", 0x1E: "]", 0x1F: "O", 0x20: "U",
        0x21: "[", 0x22: "I", 0x23: "P", 0x25: "L", 0x26: "J",
        0x27: "'", 0x28: "K", 0x29: ";", 0x2A: "\\", 0x2B: ",",
        0x2C: "/", 0x2D: "N", 0x2E: "M", 0x2F: ".",
        0x24: "Return", 0x30: "Tab", 0x31: "Space",
        0x33: "Delete", 0x35: "Escape", 0x32: "`",
        0x39: "Caps Lock",
        0x7A: "F1",  0x78: "F2",  0x63: "F3",  0x76: "F4",
        0x60: "F5",  0x61: "F6",  0x62: "F7",  0x64: "F8",
        0x65: "F9",  0x6D: "F10", 0x67: "F11", 0x6F: "F12",
        0x69: "F13", 0x6B: "F14", 0x71: "F15", 0x6A: "F16",
        0x40: "F17", 0x4F: "F18", 0x50: "F19", 0x5A: "F20",
        0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑",
        0x72: "Help", 0x73: "Home", 0x77: "End",
        0x74: "Page Up", 0x79: "Page Down", 0x75: "Forward Delete",
    ]

    static func keyName(_ keyCode: UInt16) -> String {
        if keyCode == .max { return "" }
        return keyCodeNames[keyCode]
            ?? String(format: "Key 0x%02X", keyCode)
    }

    /// Canonical human description of a combo. Example outputs:
    ///   * `"Right Option"`
    ///   * `"F13"`
    ///   * `"Left Command + Shift + Space"`
    ///   * `"Fn + Right Command + Space"`
    static func describe(mask: UInt, keyCode: UInt16) -> String {
        var parts: [String] = []
        for pair in modifierBits where (mask & pair.mask) == pair.mask {
            parts.append(pair.label)
        }
        if keyCode != .max {
            parts.append(keyName(keyCode))
        }
        return parts.isEmpty ? "None" : parts.joined(separator: " + ")
    }
}

enum Settings {
    private static let defaults = UserDefaults.standard

    private enum Key {
        static let pttKey = "pttKey"
        static let lastTranscription = "lastTranscription"
        static let appleSpeechLocale = "appleSpeechLocale"
        static let autoEnter = "autoEnter"
    }

    static var pttKey: PTTKey {
        get {
            if let data = defaults.data(forKey: Key.pttKey),
               let decoded = try? JSONDecoder().decode(PTTKey.self, from: data) {
                return decoded
            }
            return defaultPTTKey
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: Key.pttKey)
        }
    }

    static var lastTranscription: String {
        get { defaults.string(forKey: Key.lastTranscription) ?? "" }
        set { defaults.set(newValue, forKey: Key.lastTranscription) }
    }

    static var appleSpeechLocaleIdentifier: String {
        get { defaults.string(forKey: Key.appleSpeechLocale) ?? Locale.current.identifier }
        set { defaults.set(newValue, forKey: Key.appleSpeechLocale) }
    }

    /// When `true`, the text inserter synthesizes a Return key press after
    /// the transcribed text has been pasted. Great for chat/search fields
    /// where PTT → speak → release should send the message. Persisted
    /// under `Key.autoEnter`; defaults to `false` so the first launch is
    /// never destructive in long-form text fields.
    static var autoEnter: Bool {
        get { defaults.bool(forKey: Key.autoEnter) }
        set { defaults.set(newValue, forKey: Key.autoEnter) }
    }

    static let defaultPTTKey: PTTKey = .modifier("Right Option", 0x40)

    /// Device-specific modifier bits exposed through
    /// `NSEvent.modifierFlags.rawValue` (the low-order IOKit `NX_DEVICE*` bits).
    /// These let us tell left vs right apart, unlike the abstract
    /// `NSEvent.ModifierFlags` values.
    ///
    /// Arbitrary combinations (Cmd+Shift+Space, Fn+F13, etc.) are also
    /// supported — the user records those via the "Record Custom
    /// Hotkey…" flow. The presets below just cover the common single
    /// keys people reach for first.
    static let pttPresets: [PTTKey] = [
        .modifier("Right Option",  0x00000040),
        .modifier("Left Option",   0x00000020),
        .modifier("Right Command", 0x00000010),
        .modifier("Left Command",  0x00000008),
        .modifier("Right Control", 0x00002000),
        .modifier("Left Control",  0x00000001),
        .modifier("Right Shift",   0x00000004),
        .modifier("Left Shift",    0x00000002),
        .modifier("Fn",            0x00800000),
        .regular("F13", 0x69),
        .regular("F14", 0x6B),
        .regular("F15", 0x71),
        .regular("F16", 0x6A),
        .regular("F17", 0x40),
        .regular("F18", 0x4F),
        .regular("F19", 0x50),
    ]
}
