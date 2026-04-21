# voicebox

A native macOS menu-bar app that transcribes speech from the default microphone via Apple's on-device `SpeechAnalyzer` and inserts the result into whichever text field currently has focus.

## Goal

Press a global hotkey → speak → the transcribed text appears in the focused text field of any app (browser, editor, chat, terminal, etc.). No app-specific integration, no network, no cloud.

## Components

| Component | Responsibility | APIs |
|---|---|---|
| `HotkeyManager` | Watch for the configured push-to-talk key, invoke callbacks on press/release | `NSEvent` global monitors (`flagsChanged` / `keyDown` / `keyUp`), Carbon `RegisterEventHotKey` |
| `AudioCapture` | Tap the default input device, emit raw `AVAudioPCMBuffer` + RMS level | `AVAudioEngine` input tap |
| `TranscriptionBackend` | Protocol the PTT pipeline drives: `start` / `append(buffer:)` / `finish` / `cancel` with `onFinalText` callback | Swift protocol |
| `AppleSpeechBackend` | On-device Apple Intelligence transcription via `SpeechAnalyzer` + `SpeechTranscriber`. Handles asset download via `AssetInventory` and format conversion into the analyzer's preferred format. | `Speech` framework |
| `TextInserter` | Insert transcribed text at the current focus | `NSPasteboard` + synthesized ⌘V (`CGEvent`) |
| `MenuBarController` | Menu-bar UI: live status, last transcription, PTT picker, Options… | `NSStatusItem`, `NSMenu` |
| `PreferencesWindowController` | Options window: engine status + model download, live mic level meter, PTT picker, permission status, last transcription | `NSWindow`, `NSLevelIndicator`, `NSGridView` |
| `SystemInfo` | Default input-device name, permission probes, deep-links to System Settings panes | Core Audio, `AVCaptureDevice`, `AXIsProcessTrusted`, `IOHIDCheckAccess` |
| `Settings` | Persist push-to-talk key, last transcription, Apple Speech locale, auto-enter | `UserDefaults` |

## Data flow

```
 ┌────────────┐  key down   ┌──────────────┐   AVAudioPCMBuffer    ┌────────────────────┐
 │ HotkeyMgr  │────────────▶│ AudioCapture │──────────────────────▶│ AppleSpeechBackend │
 └────────────┘             └──────────────┘                       └────────────────────┘
                                                                            │
                                                                            │ final text
                                                                            ▼
                                                                   ┌──────────────┐
                                                                   │ TextInserter │─▶ focused field (⌘V)
                                                                   └──────────────┘
```

## Design decisions

- **Focus-based insertion.** Text lands in whatever field has keyboard focus — not the field under the mouse. Standard macOS behavior; works everywhere without Accessibility hit-testing.
- **Paste-based insertion.** The inserter writes the text to `NSPasteboard` and synthesizes ⌘V, then restores the previous pasteboard contents after a short delay. Faster and more compatible than synthesizing each keystroke.
- **Carbon hotkeys, not `NSEvent` global monitor.** `NSEvent.addGlobalMonitorForEvents` can miss events under load and can't intercept. `RegisterEventHotKey` reliably fires on press and release, even when other apps are frontmost. The modifier-only path still uses `NSEvent.flagsChanged` since `RegisterEventHotKey` can't bind to a bare modifier.
- **Menu-bar only, no Dock icon.** `LSUIElement = YES` in Info.plist.
- **On-device only.** Transcription runs entirely in-process via `SpeechAnalyzer`. No network calls, no cloud.
- **Engine-agnostic pipeline.** The `TranscriptionBackend` protocol is retained (even though there's only one concrete implementation today) so a future engine can slot in without rewriting the capture / hotkey / insertion layers.

## UX decisions

- **Hotkey mode: push-to-talk.** User holds the hotkey while speaking; releasing it ends the recording. Snappier for short inserts and avoids the "did I leave it on?" failure mode of toggle.
- **Insertion timing: on release.** When the hotkey is released, the client stops streaming audio into the analyzer and calls `finalizeAndFinishThroughEndOfInput()`, which flushes the trailing volatile segment into an `isFinal` result. The concatenated final transcript is pasted once. Interim (volatile) results are used only to reconstruct output if the analyzer somehow returns nothing final. A 5 s safety watchdog resets the state machine if the backend never delivers a final.

## Permissions

Declared in the app's Info.plist and requested at first use:

- **Microphone** (`NSMicrophoneUsageDescription`) — to capture audio.
- **Accessibility** — to register a global hotkey and synthesize ⌘V. Granted via System Settings → Privacy & Security → Accessibility.
- **Input Monitoring** — to observe key events for the hotkey. Granted via System Settings → Privacy & Security → Input Monitoring.

The app detects missing permissions on launch and the Options window exposes one-click deep links to the relevant System Settings panes.

## Project layout

```
voicebox/
├── Package.swift                       # SPM executable target
├── Makefile                            # builds .app bundle + ad-hoc signs
├── Info.plist                          # LSUIElement, mic usage description
├── Sources/voicebox/
│   ├── main.swift                      # entry point
│   ├── AppDelegate.swift               # state machine + wiring
│   ├── HotkeyManager.swift             # PTT key detection (modifier or regular key)
│   ├── HotkeyRecorderWindowController.swift
│   ├── AudioCapture.swift              # AVAudioEngine → PCM buffers + level
│   ├── TranscriptionBackend.swift      # protocol + BufferConverter
│   ├── AppleSpeechBackend.swift        # on-device Apple Speech backend
│   ├── TextInserter.swift              # pasteboard + ⌘V
│   ├── Settings.swift                  # UserDefaults
│   ├── SystemInfo.swift                # device name / permission probes
│   ├── MenuBarController.swift         # NSStatusItem menu
│   └── PreferencesWindowController.swift  # Options window
├── project.md                          # this file
└── README.md
```

## Build & run

Requires Swift 5.9+, **macOS 26+**, Xcode 17+ / macOS 26 SDK. From the project root:

```
make                     # builds voicebox.app and ad-hoc signs it
make run                 # builds then opens the app
make fresh               # clean + build + launch
make clean               # removes .build/ and voicebox.app
make sdk-check           # warn if the active SDK is too old
```

## Transcription engine

voicebox drives Apple's on-device `SpeechAnalyzer` + `SpeechTranscriber`. The language model is downloaded once via `AssetInventory` (Options… → Download Apple Speech Model) and cached by the OS from then on.

- **Lifecycle.** Each PTT press creates a fresh analyzer + input stream (SpeechAnalyzer sessions are one-shot). The transcriber is rebuilt per session because `finalizeAndFinishThroughEndOfInput()` locks its internal worker; the analyzer-preferred audio format and the `BufferConverter` are cached across sessions.
- **Volatile vs final results.** While the user speaks the analyzer emits volatile (unstable) results we keep as a fallback; on `finish()` we flush pending results and prefer the concatenated `isFinal` text.
- **Bounded finalize.** Both the results task and the analyzer task are awaited with a 2 s wall-clock timeout so a stuck Speech task can never wedge "Inserting…" forever.

## First launch

1. macOS will prompt for **Microphone** access — approve.
2. Grant **Accessibility** in System Settings → Privacy & Security → Accessibility (for ⌘V synthesis).
3. Grant **Input Monitoring** in System Settings → Privacy & Security → Input Monitoring (for the global modifier monitor).
4. Open Options… and click **Download Apple Speech Model**.

After granting, relaunch the app. Hold the push-to-talk key (defaults to **Right Option**) and speak to dictate; release to insert. Change the key from the menu-bar icon → **Push-to-talk Key**, or record a custom combo.

Because the binary is ad-hoc signed by default, rebuilding invalidates the authorization — you'll need to re-approve Accessibility and Input Monitoring after each `make`. For frequent iteration, set `SIGN_IDENTITY` to a stable self-signed identity when running `scripts/build-app.sh`.

## Non-goals

- No remote / cloud ASR — on-device only.
- No language-model selection UI beyond the stored `appleSpeechLocale` default (overridable in `UserDefaults`).
- No multi-device or cloud sync of settings.
- No transcript history/log.
