# Voicebox

A native macOS menu-bar app for push-to-talk dictation. Hold a hotkey, speak, release — the transcribed text is pasted into whichever text field currently has keyboard focus (browser, editor, chat, terminal, anywhere).

No Dock icon, no per-app integration. Just a menu-bar icon and a global hotkey. Everything stays on-device.

> **Shout-out:** the original idea for voicebox came from [@sho-luv](https://github.com/sho-luv). Thanks for the nudge that turned into this tool.

## Features

- **Push-to-talk dictation** into any focused text field via synthesized ⌘V.
- **On-device transcription** via Apple's `SpeechAnalyzer` + `SpeechTranscriber` (Apple Intelligence). No network, no server, no cloud.
- **Global hotkey** via Carbon `RegisterEventHotKey` (survives other apps being frontmost). Defaults to **Right Option**; pick any modifier or F13–F19 from the menu, or record a custom combo.
- **Live status** in the menu bar: idle / listening / transcribing / error, plus the last transcription.
- **Preferences window** with live mic level meter, PTT picker, speech-model download button, and permission status.
- **Zero third-party dependencies.** Pure Swift, `AVAudioEngine`, `Speech`, AppKit.

## Requirements

- **macOS 26+** (the Apple Speech backend requires `SpeechAnalyzer`).
- **Xcode 17+ / macOS 26 SDK** to build.
- Apple-Silicon Mac recommended (on-device speech model requires Apple Intelligence).

## Build & run

From the project root:

```bash
make              # build voicebox.app (ad-hoc signed)
make run          # build + launch
make fresh        # clean + build + launch (use after pulling)
make clean        # remove .build/ and voicebox.app
make sdk-check    # warn if the active SDK is too old
```

There's no Xcode project file — the `Makefile` drives `swift build` and assembles the `.app` bundle around the resulting executable.

## Download

Prebuilt, signed DMGs are published on the [GitHub Releases page](https://github.com/louisbarrett/voicebox/releases). Mount the `.dmg`, drag **voicebox** to **Applications**, and launch it from there. The DMG contains a universal binary (Apple Silicon + Intel).

Because voicebox is currently distributed with an ad-hoc signature, Gatekeeper will mark the downloaded app with the quarantine ("mark of the web") attribute and refuse to launch it — usually with a *"voicebox is damaged and can't be opened"* dialog. Strip the quarantine attribute once after copying the app to `/Applications`:

```bash
xattr -d com.apple.quarantine /Applications/voicebox.app
```

If that reports *"No such xattr"* or the app still refuses to launch, clear the attribute from every file inside the bundle:

```bash
find /Applications/voicebox.app -print0 | xargs -0 xattr -d com.apple.quarantine 2>/dev/null
```

After that, launch voicebox normally from `/Applications` or Spotlight. You only need to run this once per downloaded build.

## Cutting a release

```bash
# bump CFBundleShortVersionString in Info.plist to e.g. 0.2.0
make dmg                           # -> build/voicebox-0.2.0.dmg
make release                       # tag, push, build, upload via `gh`
```

`make release` tags the current HEAD as `v$VERSION`, pushes the tag, builds a universal DMG, and uploads it to a new GitHub Release (or updates an existing one). Requires the [`gh` CLI](https://cli.github.com/) to be authenticated. A tag push also triggers `.github/workflows/release.yml`, which builds and uploads the DMG from CI.

## First launch

1. macOS will prompt for **Microphone** access — approve.
2. Grant **Accessibility** in *System Settings → Privacy & Security → Accessibility* (needed to synthesize ⌘V).
3. Grant **Input Monitoring** in *System Settings → Privacy & Security → Input Monitoring* (needed for the global hotkey monitor).
4. Open voicebox **Options…** and click **Download Apple Speech Model** the first time. The model is cached by the OS after that.

Relaunch the app after granting permissions.

> **Note on ad-hoc signing.** `make` ad-hoc signs the bundle, which means each rebuild invalidates the previously granted Accessibility and Input Monitoring authorizations. For frequent iteration, sign with a stable self-signed identity (set `SIGN_IDENTITY` when running `scripts/build-app.sh`).

## Using it

1. Click the menu-bar icon to verify status and pick the **Push-to-talk Key**.
2. Focus any text field.
3. Hold the PTT key, speak, release.
4. The finalized transcript is pasted at the insertion point.

If the transcriber never finalizes a session, a loose 5 s safety timeout closes it cleanly so the next PTT press still works.

## Configuration

Open **Options…** from the menu-bar icon:

- **Transcription engine** — shows current Apple Speech locale and model status, with a one-click model download / reinstall.
- **Push-to-talk key** picker (modifiers, F13–F19, or a fully custom recorded combo).
- **Microphone level** meter (uses the default input device).
- **Press Return after inserting** — synthesize Return after paste. Great for chat and search fields.
- **Permission status** for Microphone, Accessibility, and Input Monitoring, with deep links to the relevant System Settings panes.

Settings are persisted via `UserDefaults`.

## Architecture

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

The `TranscriptionBackend` protocol (`start` / `append(buffer:)` / `finish` / `cancel` + `onFinalText` callback) is retained so the PTT pipeline stays engine-agnostic and a second engine can slot in later without reshaping the rest of the app.

See [`project.md`](project.md) for the full component breakdown and design rationale.

## Project layout

```
voicebox/
├── Package.swift                   SPM executable target
├── Makefile                        builds .app bundle + ad-hoc signs
├── Info.plist                      LSUIElement, usage descriptions
├── Sources/voicebox/
│   ├── main.swift                  entry point
│   ├── AppDelegate.swift           state machine + wiring
│   ├── HotkeyManager.swift         PTT key detection (Carbon hotkeys)
│   ├── HotkeyRecorderWindowController.swift
│   ├── AudioCapture.swift          AVAudioEngine input tap
│   ├── TranscriptionBackend.swift  protocol + BufferConverter
│   ├── AppleSpeechBackend.swift    on-device Apple Speech (SpeechAnalyzer)
│   ├── TextInserter.swift          pasteboard + ⌘V
│   ├── Settings.swift              UserDefaults
│   ├── SystemInfo.swift            device name + permission probes
│   ├── MenuBarController.swift     NSStatusItem menu
│   └── PreferencesWindowController.swift
├── scripts/build-app.sh
├── project.md                      architecture & design doc
└── README.md                       this file
```

## Non-goals

- No remote / cloud transcription — everything stays on-device via Apple Speech.
- No language model selection UI beyond the OS-installed locale (set via `appleSpeechLocale` in `UserDefaults` if you need something other than `Locale.current`).
- No multi-device or cloud sync of settings.
- No transcript history or log.

## Further reading

- [`project.md`](project.md) — component-by-component architecture and design decisions.

## Credits

- Original idea and inspiration: [@sho-luv](https://github.com/sho-luv). Voicebox exists because Leon suggested it — the whole push-to-talk-anywhere, stay-on-device framing is his.
