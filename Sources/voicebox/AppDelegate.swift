import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private enum RecordState {
        case idle
        case recording
        case waitingForFinal
    }

    private var recordState: RecordState = .idle
    private var menuBar: MenuBarController!
    private var hotkey: HotkeyManager!
    private var audio: AudioCapture!
    private var inserter: TextInserter!
    private var backend: TranscriptionBackend!
    private var preferences: PreferencesWindowController?

    /// Upper bound on how long we'll sit in `.waitingForFinal` after the
    /// user releases PTT. If the backend never delivers a final (Speech
    /// task hung, etc.) this fires and rescues the state machine so the
    /// next hotkey press actually opens the mic.
    private var finalTextWatchdog: DispatchWorkItem?
    private static let finalTextWatchdogSeconds: TimeInterval = 5.0

    func applicationDidFinishLaunching(_ notification: Notification) {
        menuBar = MenuBarController()
        inserter = TextInserter()
        audio = AudioCapture()

        rebuildBackend()

        audio.onPCMBuffer = { [weak self] buffer in
            self?.backend.append(buffer)
        }
        audio.onError = { [weak self] message in
            self?.handleAudioError(message)
        }

        hotkey = HotkeyManager()
        hotkey.onKeyDown = { [weak self] in self?.startRecording() }
        hotkey.onKeyUp = { [weak self] in self?.stopRecording() }
        hotkey.register()

        menuBar.onPTTKeyChange = { [weak self] in self?.hotkey.reload() }
        menuBar.onOpenPreferences = { [weak self] in self?.openPreferences() }
        menuBar.onAutoEnterChange = { [weak self] in
            self?.preferences?.refreshAutoEnter()
        }
        menuBar.onRecordCustomHotkey = { [weak self] in
            self?.openPreferences()
            // Defer one run-loop tick so the Options window has a chance
            // to become key window before we stack the recorder sheet on
            // top of it.
            DispatchQueue.main.async { [weak self] in
                self?.preferences?.beginPTTRecording()
            }
        }

        menuBar.setAppStatus(.idle)
        menuBar.setBackend(backend.displayName)
        menuBar.setBackendState(backend.state)
        menuBar.setLastTranscription(Settings.lastTranscription)

        requestAccessibilityPermissionIfNeeded()
    }

    // MARK: - Backend wiring

    private func rebuildBackend() {
        backend?.cancel()

        let locale = Locale(identifier: Settings.appleSpeechLocaleIdentifier)
        let newBackend = AppleSpeech.makeBackend(locale: locale)
        if !newBackend.isAvailable {
            NSLog("voicebox: Apple Speech unavailable — \(AppleSpeech.unavailableReason)")
        }
        newBackend.onFinalText = { [weak self] text in self?.handleFinalText(text) }
        newBackend.onStateChange = { [weak self] state in
            self?.menuBar.setBackendState(state)
            self?.preferences?.updateBackendState(state)
        }
        newBackend.onError = { [weak self] error in
            NSLog("voicebox: backend error: \(error)")
            self?.preferences?.showBackendError(error.localizedDescription)
        }
        backend = newBackend
        menuBar.setBackend(newBackend.displayName)
        menuBar.setBackendState(newBackend.state)
        preferences?.updateBackendDisplay()
        preferences?.updateBackendState(newBackend.state)
    }

    // MARK: - Preferences

    private func openPreferences() {
        if preferences == nil {
            let window = PreferencesWindowController()
            window.onPTTKeyChange = { [weak self] in self?.hotkey.reload() }
            window.onAutoEnterChange = { [weak self] in
                self?.menuBar.refreshAutoEnter()
            }
            preferences = window
        }
        preferences?.updateBackendState(backend.state)
        preferences?.show()
    }

    // MARK: - Permission bootstrap

    private func requestAccessibilityPermissionIfNeeded() {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        if !trusted {
            NSLog("voicebox: accessibility permission not granted; paste will not work until enabled")
        }
    }

    // MARK: - Recording lifecycle

    private func startRecording() {
        guard recordState == .idle else { return }
        recordState = .recording
        menuBar.setAppStatus(.recording)
        backend.start()
        audio.start()
    }

    private func stopRecording() {
        guard recordState == .recording else { return }
        recordState = .waitingForFinal
        audio.stop()
        menuBar.setAppStatus(.inserting)
        backend.finish()
        armFinalTextWatchdog()
    }

    private func handleFinalText(_ text: String) {
        cancelFinalTextWatchdog()
        recordState = .idle
        menuBar.setAppStatus(.idle)
        let cleaned = text.trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty else { return }
        Settings.lastTranscription = cleaned
        menuBar.setLastTranscription(cleaned)
        preferences?.refreshLastTranscription()
        inserter.insert(cleaned, pressReturnAfter: Settings.autoEnter)
    }

    // MARK: - Watchdog

    private func armFinalTextWatchdog() {
        cancelFinalTextWatchdog()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.recordState == .waitingForFinal else { return }
            NSLog("voicebox: final-text watchdog fired — backend never delivered a final, resetting state")
            self.backend.cancel()
            self.recordState = .idle
            self.menuBar.setAppStatus(.idle)
        }
        finalTextWatchdog = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.finalTextWatchdogSeconds,
            execute: work
        )
    }

    private func cancelFinalTextWatchdog() {
        finalTextWatchdog?.cancel()
        finalTextWatchdog = nil
    }

    // MARK: - Audio error handling

    /// Called when the mic bring-up fails (permission missing, no default
    /// input device, hardware format mismatch, etc.). Resets the state
    /// machine so the next PTT press gets a fresh attempt rather than
    /// sitting in "Recording…" with no audio flowing.
    private func handleAudioError(_ message: String) {
        NSLog("voicebox: audio capture error: \(message)")
        cancelFinalTextWatchdog()
        backend?.cancel()
        recordState = .idle
        menuBar.setAppStatus(.error(message))
        preferences?.showBackendError(message)
    }
}
