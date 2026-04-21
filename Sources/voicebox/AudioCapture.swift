import AVFoundation
import VoiceboxObjC

/// Thin wrapper around `AVAudioEngine` that emits the raw input buffer to
/// the active `TranscriptionBackend`, plus an RMS level for the UI meter.
/// Format conversion into the analyzer's preferred format happens inside
/// the backend.
///
/// A lot of defensive work in `start()` exists because pressing
/// push-to-talk on a Mac with no attached microphone — or with mic
/// permission not yet granted to this binary — used to crash the whole
/// app. The hierarchy of checks is:
///
///   1. `AVCaptureDevice.authorizationStatus` — TCC gate.
///   2. `SystemInfo.hasUsableInputDevice()` — CoreAudio-level stream
///      channel count. `AVAudioEngine.inputNode` lies about its format
///      when the HAL has no input, so we ask CoreAudio directly.
///   3. `AVAudioFormat` sanity on both bus sides.
///   4. `VBXExceptionCatcher.catching` wraps `installTap` as a final
///      safety net, since Swift's `try` does not catch Obj-C
///      `NSException` — and `installTap` raises one when the advertised
///      format disagrees with the hardware stream.
final class AudioCapture {
    /// Raw buffer in the input node's native format. Fires from the audio thread.
    var onPCMBuffer: ((AVAudioPCMBuffer) -> Void)?
    /// Linear RMS (0…1) of the most recent buffer. Main queue.
    var onLevel: ((Float) -> Void)?
    /// Engine start failure. Main queue.
    var onError: ((String) -> Void)?

    private let engine = AVAudioEngine()
    /// True when we've called `installTap` and not yet called `removeTap`.
    private var tapInstalled = false

    var isRunning: Bool { engine.isRunning }

    func start() {
        guard !engine.isRunning else { return }

        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            beginEngine()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if granted {
                        self.beginEngine()
                    } else {
                        self.reportError("microphone access denied")
                    }
                }
            }
        case .denied, .restricted:
            reportError("microphone access denied — enable it in System Settings → Privacy & Security → Microphone")
        @unknown default:
            reportError("microphone access is in an unknown state")
        }
    }

    /// Install the tap and start the engine. Must be called on the main
    /// queue after microphone access is confirmed.
    private func beginEngine() {
        guard !engine.isRunning else { return }

        // 1. Is there an actual mic? AVAudioEngine.inputNode happily
        //    advertises a plausible-looking format (e.g. 2 ch / 44.1 kHz)
        //    even when the HAL has no input streams. Only CoreAudio knows
        //    the truth.
        guard SystemInfo.hasUsableInputDevice() else {
            reportError("no microphone connected — attach a microphone or select an input device in System Settings → Sound")
            return
        }

        let input = engine.inputNode
        let hwFormat = input.inputFormat(forBus: 0)
        let outFormat = input.outputFormat(forBus: 0)
        let tapFormat: AVAudioFormat = hwFormat.channelCount > 0 ? hwFormat : outFormat

        guard tapFormat.sampleRate > 0, tapFormat.channelCount > 0 else {
            NSLog("voicebox: degenerate input format — hw=\(hwFormat) out=\(outFormat)")
            reportError("no usable input device (sample rate or channel count is zero)")
            return
        }

        // If a previous bring-up left a tap installed (we bailed out
        // before `removeTap`), drop it first — `installTap` throws if a
        // tap already exists on the bus.
        if tapInstalled {
            input.removeTap(onBus: 0)
            tapInstalled = false
        }

        // Wrap installTap in an Obj-C try/catch. Even after all the
        // preflight, `installTap` can still raise
        //   "Failed to create tap due to format mismatch, …"
        // when the AUHAL's internal stream format disagrees with the
        // AVAudioFormat we pass in (seen on transient mic-disconnect
        // races and on ad-hoc-signed binaries whose TCC was just reset).
        // Without this catcher the raise reaches the runtime and kills
        // the process with SIGABRT.
        let installError = VBXExceptionCatcher.catching {
            input.installTap(onBus: 0, bufferSize: 1024, format: tapFormat) { [weak self] buffer, _ in
                self?.process(buffer)
            }
        }
        if let installError {
            NSLog("voicebox: installTap raised — \(installError.localizedDescription)")
            reportError("couldn't attach to the microphone (\(installError.localizedDescription))")
            return
        }
        tapInstalled = true

        // Starting the engine can also throw (Swift error, not
        // NSException) when no input device is routable.
        var didStart = false
        let startError = VBXExceptionCatcher.catching { [engine] in
            engine.prepare()
            do {
                try engine.start()
                didStart = true
            } catch {
                NSLog("voicebox: audio engine start failed: \(error)")
            }
        }
        if !didStart {
            input.removeTap(onBus: 0)
            tapInstalled = false
            let msg = startError?.localizedDescription ?? "audio engine failed to start"
            reportError(msg)
            return
        }
    }

    func stop() {
        if engine.isRunning {
            engine.stop()
        }
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        DispatchQueue.main.async { [weak self] in self?.onLevel?(0) }
    }

    private func reportError(_ message: String) {
        NSLog("voicebox: \(message)")
        DispatchQueue.main.async { [weak self] in self?.onError?(message) }
    }

    private func process(_ buffer: AVAudioPCMBuffer) {
        emitLevel(from: buffer)
        onPCMBuffer?(buffer)
    }

    private func emitLevel(from buffer: AVAudioPCMBuffer) {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return }
        let channels = Int(buffer.format.channelCount)
        var sumSquares: Float = 0

        if let floats = buffer.floatChannelData {
            for c in 0..<channels {
                let p = floats[c]
                for i in 0..<frameCount { sumSquares += p[i] * p[i] }
            }
        } else if let ints = buffer.int16ChannelData {
            let scale: Float = 1.0 / Float(Int16.max)
            for c in 0..<channels {
                let p = ints[c]
                for i in 0..<frameCount {
                    let v = Float(p[i]) * scale
                    sumSquares += v * v
                }
            }
        } else {
            return
        }

        let denom = Float(frameCount * max(channels, 1))
        let rms = sqrt(sumSquares / denom)
        let clamped = min(max(rms, 0), 1)
        DispatchQueue.main.async { [weak self] in self?.onLevel?(clamped) }
    }
}
