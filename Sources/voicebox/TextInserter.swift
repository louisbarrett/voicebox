import AppKit

final class TextInserter {
    private static let vKeyCode: CGKeyCode = 9     // kVK_ANSI_V
    private static let returnKeyCode: CGKeyCode = 36  // kVK_Return

    /// Paste `text` into whatever currently has keyboard focus.
    ///
    /// - Parameters:
    ///   - text: The string to paste. Empty strings are a no-op.
    ///   - pressReturnAfter: When `true`, synthesize a Return key press
    ///     once the paste has settled. Used to wire the "auto-enter after
    ///     dictation" toggle in Settings — callers pass
    ///     `Settings.autoEnter`.
    func insert(_ text: String, pressReturnAfter: Bool = false) {
        guard !text.isEmpty else { return }

        let pb = NSPasteboard.general
        let saved = snapshot(pb)

        pb.clearContents()
        pb.setString(text, forType: .string)

        // Let the pasteboard settle before synthesizing ⌘V.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            Self.postCommandV()

            if pressReturnAfter {
                // Give the target app a few ms to process ⌘V before we
                // fire Return, otherwise some text fields (e.g. Slack,
                // Discord) will submit the previous buffer instead of
                // the freshly-pasted one.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    Self.postReturn()
                }
            }

            // Restore previous pasteboard after the target app has had time to read it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                Self.restore(pb, saved)
            }
        }
    }

    private func snapshot(_ pb: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        guard let items = pb.pasteboardItems else { return [] }
        return items.map { item in
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    dict[type] = data
                }
            }
            return dict
        }
    }

    private static func restore(_ pb: NSPasteboard, _ snapshot: [[NSPasteboard.PasteboardType: Data]]) {
        guard !snapshot.isEmpty else { return }
        pb.clearContents()
        let items: [NSPasteboardItem] = snapshot.map { dict in
            let item = NSPasteboardItem()
            for (type, data) in dict {
                item.setData(data, forType: type)
            }
            return item
        }
        pb.writeObjects(items)
    }

    private static func postCommandV() {
        let src = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: vKeyCode, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: vKeyCode, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    private static func postReturn() {
        let src = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: returnKeyCode, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: returnKeyCode, keyDown: false)
        // No modifiers — a bare Return. In chat apps this submits; in
        // multi-line editors it inserts a newline. That's expected; the
        // user opted into this behaviour via the auto-enter toggle.
        down?.flags = []
        up?.flags = []
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}
