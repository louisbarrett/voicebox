import AppKit

/// The "Preferences / Options" window. Shows live backend status, a live
/// microphone level meter, the push-to-talk key picker, and the macOS
/// permissions the app needs.
///
/// The window keeps its own `AudioCapture` instance for the mic preview so
/// that it doesn't interfere with the main PTT pipeline.
final class PreferencesWindowController: NSWindowController, NSWindowDelegate {

    /// Fires when `Settings.pttKey` changes so the hotkey manager can reload.
    var onPTTKeyChange: (() -> Void)?
    /// Fires when `Settings.autoEnter` changes so the menu-bar item can
    /// refresh its checkmark.
    var onAutoEnterChange: (() -> Void)?

    // MARK: - Backend section
    private let backendNameLabel = NSTextField(labelWithString: "")
    private let backendStatusLabel = NSTextField(labelWithString: "")
    private let backendDot = NSTextField(labelWithString: "●")
    private let downloadAssetsButton = NSButton()
    private let assetProgress = NSProgressIndicator()

    // MARK: - Microphone section
    private let inputDeviceLabel = NSTextField(labelWithString: "")
    private let levelMeter = NSLevelIndicator()
    private let levelDBLabel = NSTextField(labelWithString: "-∞ dB")
    private let monitorButton = NSButton()
    private var previewCapture: AudioCapture?
    private var isMonitoring = false

    // MARK: - PTT section
    private let pttPopup = NSPopUpButton()
    private let pttRecordButton = NSButton()
    private let pttCurrentLabel = NSTextField(labelWithString: "")
    private var pttRecorder: HotkeyRecorderWindowController?
    /// Menu tag sentinel used for the "Custom: …" item we append to the
    /// popup when the stored PTT key doesn't match any preset.
    private let pttCustomItemTag = -1

    // MARK: - Behavior section
    private let autoEnterCheckbox = NSButton()

    // MARK: - Permissions section
    private let micPermLabel = NSTextField(labelWithString: "—")
    private let axPermLabel = NSTextField(labelWithString: "—")
    private let inputPermLabel = NSTextField(labelWithString: "—")

    // MARK: - Last transcription
    private let lastTranscriptionField = NSTextView()

    private var permissionTimer: Timer?

    // MARK: - Construction

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "voicebox — Options"
        window.isReleasedWhenClosed = false
        self.init(window: window)
        window.delegate = self
        buildUI()
        loadInitialValues()
    }

    // MARK: - Presentation

    func show() {
        guard let window else { return }
        if !window.isVisible {
            window.center()
        }
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        refreshEverything()
        startMonitoring()
        startPermissionPolling()
        refreshAppleAssetStatus()
    }

    // MARK: - UI construction

    private func buildUI() {
        guard let window, let content = window.contentView else { return }

        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 18
        root.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            root.topAnchor.constraint(equalTo: content.topAnchor),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])

        root.addArrangedSubview(sectionHeader("Transcription Engine"))
        root.addArrangedSubview(buildBackendSection())

        root.addArrangedSubview(sectionHeader("Microphone"))
        root.addArrangedSubview(buildMicSection())

        root.addArrangedSubview(sectionHeader("Push-to-talk Key"))
        root.addArrangedSubview(buildPTTSection())

        root.addArrangedSubview(sectionHeader("Behavior"))
        root.addArrangedSubview(buildBehaviorSection())

        root.addArrangedSubview(sectionHeader("Permissions"))
        root.addArrangedSubview(buildPermissionsSection())

        root.addArrangedSubview(sectionHeader("Last Transcription"))
        root.addArrangedSubview(buildLastTranscriptionSection())

        root.widthAnchor.constraint(greaterThanOrEqualToConstant: 520).isActive = true
    }

    private func sectionHeader(_ title: String) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.boldSystemFont(ofSize: NSFont.systemFontSize + 1)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func buildBackendSection() -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8

        backendNameLabel.font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)

        backendDot.font = NSFont.systemFont(ofSize: 16)
        backendDot.textColor = .systemGray

        let headerRow = NSStackView(views: [backendDot, backendNameLabel])
        headerRow.orientation = .horizontal
        headerRow.spacing = 6

        downloadAssetsButton.title = "Download Apple Speech Model"
        downloadAssetsButton.bezelStyle = .rounded
        downloadAssetsButton.target = self
        downloadAssetsButton.action = #selector(downloadAssetsTapped)

        assetProgress.style = .spinning
        assetProgress.isDisplayedWhenStopped = false
        assetProgress.controlSize = .small

        let buttonRow = NSStackView(views: [downloadAssetsButton, assetProgress])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 8

        backendStatusLabel.textColor = .secondaryLabelColor
        backendStatusLabel.lineBreakMode = .byTruncatingTail
        backendStatusLabel.usesSingleLineMode = false
        backendStatusLabel.cell?.wraps = true
        backendStatusLabel.maximumNumberOfLines = 3

        stack.addArrangedSubview(headerRow)
        stack.addArrangedSubview(buttonRow)
        stack.addArrangedSubview(backendStatusLabel)
        return stack
    }

    private func buildMicSection() -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8

        inputDeviceLabel.textColor = .secondaryLabelColor
        stack.addArrangedSubview(inputDeviceLabel)

        levelMeter.levelIndicatorStyle = .continuousCapacity
        levelMeter.minValue = 0
        levelMeter.maxValue = 1
        levelMeter.warningValue = 0.55
        levelMeter.criticalValue = 0.85
        levelMeter.doubleValue = 0
        levelMeter.translatesAutoresizingMaskIntoConstraints = false
        levelMeter.widthAnchor.constraint(greaterThanOrEqualToConstant: 360).isActive = true
        levelMeter.heightAnchor.constraint(equalToConstant: 16).isActive = true

        levelDBLabel.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        levelDBLabel.textColor = .secondaryLabelColor
        levelDBLabel.translatesAutoresizingMaskIntoConstraints = false
        levelDBLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true

        let meterRow = NSStackView(views: [levelMeter, levelDBLabel])
        meterRow.orientation = .horizontal
        meterRow.spacing = 8
        stack.addArrangedSubview(meterRow)

        monitorButton.bezelStyle = .rounded
        monitorButton.title = "Pause monitoring"
        monitorButton.target = self
        monitorButton.action = #selector(monitorTapped)
        stack.addArrangedSubview(monitorButton)

        return stack
    }

    private func buildPTTSection() -> NSView {
        pttPopup.target = self
        pttPopup.action = #selector(pttChanged)
        rebuildPTTPopup()

        pttRecordButton.title = "Record Custom…"
        pttRecordButton.bezelStyle = .rounded
        pttRecordButton.target = self
        pttRecordButton.action = #selector(recordCustomTapped)

        let row = NSStackView(views: [pttPopup, pttRecordButton])
        row.orientation = .horizontal
        row.spacing = 8

        pttCurrentLabel.textColor = .secondaryLabelColor
        pttCurrentLabel.lineBreakMode = .byTruncatingTail
        refreshCurrentPTTLabel()

        let stack = NSStackView(views: [row, pttCurrentLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        return stack
    }

    /// Rebuild the preset popup, appending a "Custom: …" entry when the
    /// stored binding doesn't match any preset.
    private func rebuildPTTPopup() {
        pttPopup.removeAllItems()
        for (i, key) in Settings.pttPresets.enumerated() {
            pttPopup.addItem(withTitle: key.label)
            pttPopup.item(at: i)?.tag = i
        }
        let current = Settings.pttKey
        if !Settings.pttPresets.contains(current) {
            pttPopup.menu?.addItem(.separator())
            let title = "Custom: \(current.label)"
            pttPopup.addItem(withTitle: title)
            pttPopup.item(withTitle: title)?.tag = pttCustomItemTag
            pttPopup.selectItem(withTag: pttCustomItemTag)
        } else if let idx = Settings.pttPresets.firstIndex(of: current) {
            pttPopup.selectItem(at: idx)
        }
    }

    private func refreshCurrentPTTLabel() {
        pttCurrentLabel.stringValue = "Current: \(Settings.pttKey.label)"
    }

    /// Open the recorder as a sheet on this window. Exposed so the
    /// menu-bar controller can drive straight to "record custom".
    func beginPTTRecording() {
        guard let window else { return }
        if pttRecorder == nil {
            pttRecorder = HotkeyRecorderWindowController()
        }
        guard let recorder = pttRecorder else { return }
        recorder.onCaptured = { [weak self] key in
            guard let self else { return }
            if key != Settings.pttKey {
                Settings.pttKey = key
                self.onPTTKeyChange?()
            }
            self.rebuildPTTPopup()
            self.refreshCurrentPTTLabel()
        }
        recorder.onCancelled = { [weak self] in
            // Nothing changed — but make sure the popup's selection still
            // reflects whatever was previously chosen, in case the user
            // opened this via the popup.
            self?.rebuildPTTPopup()
        }
        recorder.present(above: window)
    }

    private func buildBehaviorSection() -> NSView {
        autoEnterCheckbox.setButtonType(.switch)
        autoEnterCheckbox.title = "Press Return after inserting (auto-enter)"
        autoEnterCheckbox.toolTip = "After dictation is pasted, synthesize a Return key press. " +
            "Useful for chat apps and search fields where PTT should send the message. " +
            "Leave off for long-form text editing."
        autoEnterCheckbox.state = Settings.autoEnter ? .on : .off
        autoEnterCheckbox.target = self
        autoEnterCheckbox.action = #selector(autoEnterToggled)

        let stack = NSStackView(views: [autoEnterCheckbox])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        return stack
    }

    private func buildPermissionsSection() -> NSView {
        let grid = NSGridView()
        grid.rowSpacing = 6
        grid.columnSpacing = 12
        grid.translatesAutoresizingMaskIntoConstraints = false

        func row(_ title: String, _ valueLabel: NSTextField, _ action: Selector) -> [NSView] {
            let name = NSTextField(labelWithString: title)
            name.textColor = .labelColor
            let button = NSButton(title: "Open System Settings…", target: self, action: action)
            button.bezelStyle = .rounded
            return [name, valueLabel, button]
        }

        grid.addRow(with: row("Microphone",        micPermLabel,   #selector(openMicSettings)))
        grid.addRow(with: row("Accessibility",     axPermLabel,    #selector(openAXSettings)))
        grid.addRow(with: row("Input Monitoring",  inputPermLabel, #selector(openInputSettings)))

        return grid
    }

    private func buildLastTranscriptionSection() -> NSView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: 72).isActive = true
        scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 480).isActive = true

        lastTranscriptionField.isEditable = false
        lastTranscriptionField.isSelectable = true
        lastTranscriptionField.drawsBackground = false
        lastTranscriptionField.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        lastTranscriptionField.textContainerInset = NSSize(width: 4, height: 4)
        scroll.documentView = lastTranscriptionField

        let copyButton = NSButton(title: "Copy", target: self, action: #selector(copyLastTapped))
        copyButton.bezelStyle = .rounded

        let stack = NSStackView(views: [scroll, copyButton])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        return stack
    }

    // MARK: - Loading / refresh

    private func loadInitialValues() {
        rebuildPTTPopup()
        refreshCurrentPTTLabel()
        refreshAutoEnter()
        updateBackendDisplay()
    }

    /// Sync the checkbox with the stored setting. Exposed so the
    /// `AppDelegate` can refresh us after the menu-bar toggle flipped the
    /// setting while the window was already open.
    func refreshAutoEnter() {
        autoEnterCheckbox.state = Settings.autoEnter ? .on : .off
    }

    func refreshEverything() {
        inputDeviceLabel.stringValue = "Input: \(SystemInfo.defaultInputDeviceName())"
        refreshPermissions()
        refreshLastTranscription()
        updateBackendDisplay()
    }

    func refreshPermissions() {
        apply(SystemInfo.microphonePermission(),     to: micPermLabel)
        apply(SystemInfo.accessibilityPermission(),  to: axPermLabel)
        apply(SystemInfo.inputMonitoringPermission(), to: inputPermLabel)
    }

    func refreshLastTranscription() {
        lastTranscriptionField.string = Settings.lastTranscription
    }

    func updateBackendDisplay() {
        let locale = Locale(identifier: Settings.appleSpeechLocaleIdentifier)
        backendNameLabel.stringValue = "Apple Speech — \(locale.identifier)"

        if AppleSpeech.isAvailable() {
            downloadAssetsButton.isHidden = false
            assetProgress.isHidden = false
            backendStatusLabel.stringValue = "On-device transcription via Apple SpeechAnalyzer."
            refreshAppleAssetStatus()
        } else {
            downloadAssetsButton.isHidden = true
            assetProgress.isHidden = true
            backendStatusLabel.stringValue = AppleSpeech.unavailableReason
            backendStatusLabel.textColor = .systemOrange
        }
    }

    private func apply(_ perm: SystemInfo.Permission, to label: NSTextField) {
        label.stringValue = perm.label
        switch perm {
        case .granted:         label.textColor = .systemGreen
        case .denied:          label.textColor = .systemRed
        case .notDetermined:   label.textColor = .systemOrange
        }
    }

    private func refreshAppleAssetStatus() {
        guard AppleSpeech.isAvailable() else { return }
        let locale = Locale(identifier: Settings.appleSpeechLocaleIdentifier)
        Task { [weak self] in
            let installed = await AppleSpeech.isLocaleInstalled(locale)
            await MainActor.run {
                guard let self else { return }
                if installed {
                    self.backendStatusLabel.stringValue =
                        "Model installed for \(locale.identifier). Ready."
                    self.backendStatusLabel.textColor = .secondaryLabelColor
                    self.downloadAssetsButton.title = "Reinstall Speech Model"
                } else {
                    self.backendStatusLabel.stringValue =
                        "Model not installed for \(locale.identifier) — click Download."
                    self.backendStatusLabel.textColor = .systemOrange
                    self.downloadAssetsButton.title = "Download Apple Speech Model"
                }
            }
        }
    }

    // MARK: - Backend state updates (called by AppDelegate)

    func updateBackendState(_ state: BackendState) {
        switch state {
        case .inactive:
            backendDot.textColor = .systemGray
        case .preparing:
            backendDot.textColor = .systemYellow
        case .ready:
            backendDot.textColor = .systemGreen
        case .failed(let msg):
            backendDot.textColor = .systemRed
            backendStatusLabel.stringValue = "Error: \(msg)"
            backendStatusLabel.textColor = .systemRed
        }
    }

    func showBackendError(_ message: String) {
        backendStatusLabel.stringValue = "Error: \(message)"
        backendStatusLabel.textColor = .systemRed
    }

    // MARK: - Monitoring

    private func startMonitoring() {
        guard !isMonitoring else { return }
        let cap = AudioCapture()
        cap.onLevel = { [weak self] rms in
            self?.updateLevel(rms)
        }
        cap.onError = { [weak self] msg in
            self?.backendStatusLabel.stringValue = "Mic error: \(msg)"
            self?.stopMonitoring()
        }
        previewCapture = cap
        cap.start()
        isMonitoring = true
        monitorButton.title = "Pause monitoring"
    }

    private func stopMonitoring() {
        previewCapture?.stop()
        previewCapture = nil
        isMonitoring = false
        monitorButton.title = "Resume monitoring"
        updateLevel(0)
    }

    private func updateLevel(_ rms: Float) {
        levelMeter.doubleValue = Double(rms)
        if rms <= 0.0001 {
            levelDBLabel.stringValue = "-∞ dB"
        } else {
            let db = 20 * log10(Double(rms))
            levelDBLabel.stringValue = String(format: "%6.1f dB", db)
        }
    }

    // MARK: - Permission polling

    private func startPermissionPolling() {
        permissionTimer?.invalidate()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.refreshPermissions()
        }
    }

    private func stopPermissionPolling() {
        permissionTimer?.invalidate()
        permissionTimer = nil
    }

    // MARK: - Actions

    @objc private func downloadAssetsTapped() {
        guard AppleSpeech.isAvailable() else {
            showBackendError(AppleSpeech.unavailableReason)
            return
        }
        let locale = Locale(identifier: Settings.appleSpeechLocaleIdentifier)
        downloadAssetsButton.isEnabled = false
        assetProgress.startAnimation(nil)
        backendStatusLabel.textColor = .secondaryLabelColor
        backendStatusLabel.stringValue = "Downloading speech model for \(locale.identifier)…"
        Task { [weak self] in
            do {
                try await AppleSpeech.prepareAssets(locale: locale)
                await MainActor.run {
                    guard let self else { return }
                    self.assetProgress.stopAnimation(nil)
                    self.downloadAssetsButton.isEnabled = true
                    self.backendStatusLabel.stringValue =
                        "Apple Speech model installed for \(locale.identifier)."
                    self.downloadAssetsButton.title = "Reinstall Speech Model"
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.assetProgress.stopAnimation(nil)
                    self.downloadAssetsButton.isEnabled = true
                    self.showBackendError(error.localizedDescription)
                }
            }
        }
    }

    @objc private func monitorTapped() {
        if isMonitoring { stopMonitoring() } else { startMonitoring() }
    }

    @objc private func pttChanged() {
        guard let item = pttPopup.selectedItem else { return }
        // If the user picked the synthetic "Custom: …" entry, there's
        // nothing to do — that entry already reflects `Settings.pttKey`.
        // The only way to change the custom combo is via Record Custom…
        if item.tag == pttCustomItemTag { return }
        let index = item.tag
        guard index >= 0, index < Settings.pttPresets.count else { return }
        let chosen = Settings.pttPresets[index]
        guard chosen != Settings.pttKey else { return }
        Settings.pttKey = chosen
        rebuildPTTPopup()
        refreshCurrentPTTLabel()
        onPTTKeyChange?()
    }

    @objc private func recordCustomTapped() {
        beginPTTRecording()
    }

    @objc private func autoEnterToggled() {
        let newValue = (autoEnterCheckbox.state == .on)
        guard newValue != Settings.autoEnter else { return }
        Settings.autoEnter = newValue
        onAutoEnterChange?()
    }

    @objc private func openMicSettings()   { SystemInfo.openSettings(.microphone) }
    @objc private func openAXSettings()    { SystemInfo.openSettings(.accessibility) }
    @objc private func openInputSettings() { SystemInfo.openSettings(.inputMonitoring) }

    @objc private func copyLastTapped() {
        let text = Settings.lastTranscription
        guard !text.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        stopMonitoring()
        stopPermissionPolling()
    }
}
