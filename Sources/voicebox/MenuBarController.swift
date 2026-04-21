import AppKit

final class MenuBarController: NSObject, NSMenuDelegate {
    enum AppStatus {
        case idle
        case recording
        case inserting
        case error(String)

        var label: String {
            switch self {
            case .idle:         return "Idle"
            case .recording:    return "Recording…"
            case .inserting:    return "Inserting…"
            case .error(let m): return "Error: \(m)"
            }
        }

        var symbolName: String {
            switch self {
            case .recording: return "mic.fill"
            case .inserting: return "mic.badge.plus"
            case .error:     return "mic.slash"
            case .idle:      return "mic"
            }
        }
    }

    /// Invoked when the user picks a new push-to-talk key in the submenu.
    var onPTTKeyChange: (() -> Void)?
    /// Invoked when the user selects "Options…".
    var onOpenPreferences: (() -> Void)?
    /// Invoked when the user selects "Record Custom Hotkey…" in the PTT
    /// submenu. The host is expected to open the Preferences window and
    /// start the recorder.
    var onRecordCustomHotkey: (() -> Void)?
    /// Invoked when the user toggles the auto-enter menu item. The host
    /// can use this to refresh other views (the Options checkbox).
    var onAutoEnterChange: (() -> Void)?

    private let statusItem: NSStatusItem
    private let menu = NSMenu()

    private var statusRow: NSMenuItem!
    private var pttHintRow: NSMenuItem!
    private var backendRow: NSMenuItem!
    private var engineRow: NSMenuItem!
    private var inputDeviceRow: NSMenuItem!
    private var lastTranscriptionRow: NSMenuItem!
    private var copyLastItem: NSMenuItem!
    private var autoEnterItem: NSMenuItem!
    private var pttSubmenu: NSMenu!

    private var appStatus: AppStatus = .idle
    private var backendState: BackendState = .inactive
    private var backendDisplayName: String = "Apple Speech"

    override init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        configureButton()
        buildMenu()
    }

    // MARK: - Public updates

    func setAppStatus(_ status: AppStatus) {
        appStatus = status
        configureButton()
        statusRow.title = "Status: \(status.label)"
    }

    func setBackendState(_ state: BackendState) {
        backendState = state
        engineRow.title = engineStatusTitle(for: state)
        engineRow.image = engineStatusDotImage(for: state)
    }

    func setBackend(_ name: String) {
        backendDisplayName = name
        backendRow.title = "Mode: \(name)"
        engineRow.title = engineStatusTitle(for: backendState)
    }

    /// Sync the auto-enter menu item's check state with `Settings.autoEnter`.
    /// Called by the host after the Options checkbox flipped the value.
    func refreshAutoEnter() {
        refreshAutoEnterItem()
    }

    func setLastTranscription(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            lastTranscriptionRow.title = "Last: —"
            copyLastItem.isEnabled = false
        } else {
            lastTranscriptionRow.title = "Last: \(truncate(trimmed, to: 60))"
            copyLastItem.isEnabled = true
        }
    }

    // MARK: - Button

    private func configureButton() {
        guard let button = statusItem.button else { return }
        button.image = NSImage(systemSymbolName: appStatus.symbolName,
                               accessibilityDescription: "voicebox")
        button.image?.isTemplate = true
    }

    // MARK: - Menu construction

    private func buildMenu() {
        menu.delegate = self

        let titleItem = NSMenuItem(title: "voicebox", action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)

        statusRow = NSMenuItem(title: "Status: Idle", action: nil, keyEquivalent: "")
        statusRow.isEnabled = false
        menu.addItem(statusRow)

        pttHintRow = NSMenuItem(title: pttHintTitle(), action: nil, keyEquivalent: "")
        pttHintRow.isEnabled = false
        menu.addItem(pttHintRow)

        backendRow = NSMenuItem(title: "Mode: \(backendDisplayName)", action: nil, keyEquivalent: "")
        backendRow.isEnabled = false
        menu.addItem(backendRow)

        engineRow = NSMenuItem(title: engineStatusTitle(for: backendState),
                               action: nil, keyEquivalent: "")
        engineRow.isEnabled = false
        menu.addItem(engineRow)

        inputDeviceRow = NSMenuItem(title: "Input: —", action: nil, keyEquivalent: "")
        inputDeviceRow.isEnabled = false
        menu.addItem(inputDeviceRow)

        menu.addItem(.separator())

        lastTranscriptionRow = NSMenuItem(title: "Last: —", action: nil, keyEquivalent: "")
        lastTranscriptionRow.isEnabled = false
        menu.addItem(lastTranscriptionRow)

        copyLastItem = NSMenuItem(title: "Copy Last Transcription",
                                  action: #selector(copyLastTapped),
                                  keyEquivalent: "c")
        copyLastItem.keyEquivalentModifierMask = [.command, .shift]
        copyLastItem.target = self
        copyLastItem.isEnabled = false
        menu.addItem(copyLastItem)

        menu.addItem(.separator())

        pttSubmenu = NSMenu()
        rebuildPTTSubmenu()
        let pttRoot = NSMenuItem(title: "Push-to-talk Key", action: nil, keyEquivalent: "")
        pttRoot.submenu = pttSubmenu
        menu.addItem(pttRoot)

        autoEnterItem = NSMenuItem(title: "Press Return after inserting",
                                   action: #selector(toggleAutoEnter),
                                   keyEquivalent: "")
        autoEnterItem.target = self
        autoEnterItem.toolTip = "Synthesize a Return key press after each dictation " +
            "is pasted. Great for chat boxes and search fields; leave off for " +
            "long-form text."
        refreshAutoEnterItem()
        menu.addItem(autoEnterItem)

        let optionsItem = NSMenuItem(title: "Options…",
                                     action: #selector(openPreferencesTapped),
                                     keyEquivalent: ",")
        optionsItem.target = self
        menu.addItem(optionsItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit voicebox",
                                action: #selector(NSApplication.terminate(_:)),
                                keyEquivalent: "q"))
        statusItem.menu = menu
    }

    private func rebuildPTTSubmenu() {
        pttSubmenu.removeAllItems()
        let current = Settings.pttKey
        for (index, key) in Settings.pttPresets.enumerated() {
            let item = NSMenuItem(title: key.label,
                                  action: #selector(selectPTTKey(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = (key == current) ? .on : .off
            pttSubmenu.addItem(item)
        }
        // When the current binding is a recorded custom combo it won't
        // match any preset — surface it as a disabled, checked row so
        // the user can see what's active without opening Options.
        let isCustom = !Settings.pttPresets.contains(current)
        if isCustom {
            pttSubmenu.addItem(.separator())
            let customRow = NSMenuItem(title: "Custom: \(current.label)",
                                       action: nil, keyEquivalent: "")
            customRow.state = .on
            customRow.isEnabled = false
            pttSubmenu.addItem(customRow)
        }
        pttSubmenu.addItem(.separator())
        let recordItem = NSMenuItem(title: "Record Custom Hotkey…",
                                    action: #selector(recordCustomTapped),
                                    keyEquivalent: "")
        recordItem.target = self
        pttSubmenu.addItem(recordItem)
    }

    // MARK: - Actions

    @objc private func selectPTTKey(_ sender: NSMenuItem) {
        let index = sender.tag
        guard index >= 0, index < Settings.pttPresets.count else { return }
        let chosen = Settings.pttPresets[index]
        guard chosen != Settings.pttKey else { return }
        Settings.pttKey = chosen
        rebuildPTTSubmenu()
        pttHintRow.title = pttHintTitle()
        onPTTKeyChange?()
    }

    @objc private func openPreferencesTapped() {
        onOpenPreferences?()
    }

    @objc private func recordCustomTapped() {
        onRecordCustomHotkey?()
    }

    @objc private func toggleAutoEnter() {
        Settings.autoEnter.toggle()
        refreshAutoEnterItem()
        onAutoEnterChange?()
    }

    private func refreshAutoEnterItem() {
        guard let autoEnterItem else { return }
        autoEnterItem.state = Settings.autoEnter ? .on : .off
    }

    @objc private func copyLastTapped() {
        let text = Settings.lastTranscription
        guard !text.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    // MARK: - NSMenuDelegate

    func menuWillOpen(_ menu: NSMenu) {
        pttHintRow.title = pttHintTitle()
        inputDeviceRow.title = "Input: \(SystemInfo.defaultInputDeviceName())"
        rebuildPTTSubmenu()
        refreshAutoEnterItem()
        setLastTranscription(Settings.lastTranscription)
    }

    // MARK: - Helpers

    private func pttHintTitle() -> String {
        "Hold \(Settings.pttKey.label) to dictate"
    }

    private func truncate(_ s: String, to limit: Int) -> String {
        if s.count <= limit { return s }
        let end = s.index(s.startIndex, offsetBy: limit)
        return String(s[..<end]) + "…"
    }

    private func engineStatusTitle(for state: BackendState) -> String {
        "Engine: \(state.label)"
    }

    private func engineStatusDotImage(for state: BackendState) -> NSImage? {
        let color: NSColor
        switch state {
        case .ready:      color = .systemGreen
        case .preparing:  color = .systemYellow
        case .inactive:   color = .systemGray
        case .failed:     color = .systemRed
        }
        let size = NSSize(width: 10, height: 10)
        let image = NSImage(size: size, flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}
