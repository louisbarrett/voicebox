import AVFoundation
import Foundation

/// Session / engine state exposed by a transcription backend. Consumed by
/// the menu-bar and Preferences UIs to light up their status indicators.
enum BackendState: Equatable {
    case inactive
    case preparing
    case ready
    case failed(String)

    var label: String {
        switch self {
        case .inactive:       return "Idle"
        case .preparing:      return "Preparing…"
        case .ready:          return "Ready"
        case .failed(let m):  return "Error: \(m)"
        }
    }
}

/// An interchangeable transcription engine.
///
/// `AppDelegate` doesn't care which engine actually turns speech into text
/// — it just drives the same verbs: `start` when the PTT key is pressed,
/// `append` for every incoming audio buffer, `finish` when the key is
/// released (the backend is responsible for draining trailing finals and
/// firing `onFinalText`), and `cancel` for hard-aborts.
protocol TranscriptionBackend: AnyObject {
    /// Fires once per PTT session with the concatenated final transcript.
    var onFinalText: ((String) -> Void)? { get set }
    /// Fires on the main queue whenever the backend's session state changes.
    var onStateChange: ((BackendState) -> Void)? { get set }
    /// Non-fatal errors. Main queue.
    var onError: ((Error) -> Void)? { get set }

    /// Current session state.
    var state: BackendState { get }
    /// Human-readable backend name, shown in the UI.
    var displayName: String { get }
    /// Whether this backend can actually run on the current system
    /// (e.g. Apple Speech requires macOS 26+).
    var isAvailable: Bool { get }

    /// Open a new transcription session. Called on the main queue.
    func start()
    /// Feed one audio buffer. May be called from the audio thread.
    func append(_ buffer: AVAudioPCMBuffer)
    /// The user released the PTT key. The backend should finalize whatever is
    /// in-flight and then invoke `onFinalText` once.
    func finish()
    /// Abort the current session without producing a final.
    func cancel()
}

/// Caches an `AVAudioConverter` for turning arbitrary input buffers into a
/// target format. Reused across sessions so the converter doesn't have to
/// rebuild for every PTT press.
final class BufferConverter {
    enum ConversionError: Error {
        case failedToCreateConverter
        case failedToAllocateBuffer
        case converterFailed(NSError?)
    }

    let targetFormat: AVAudioFormat

    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?

    init(targetFormat: AVAudioFormat) {
        self.targetFormat = targetFormat
    }

    /// Convert a buffer to the configured target format. If the source format
    /// matches the target exactly, the buffer is returned unchanged.
    func convert(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        if buffer.format == targetFormat {
            return buffer
        }

        if sourceFormat != buffer.format {
            guard let c = AVAudioConverter(from: buffer.format, to: targetFormat) else {
                throw ConversionError.failedToCreateConverter
            }
            converter = c
            sourceFormat = buffer.format
        }
        guard let converter else { throw ConversionError.failedToCreateConverter }

        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 1024)
        guard let out = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            throw ConversionError.failedToAllocateBuffer
        }

        var error: NSError?
        var fed = false
        let status = converter.convert(to: out, error: &error) { _, outStatus in
            if fed {
                outStatus.pointee = .noDataNow
                return nil
            }
            fed = true
            outStatus.pointee = .haveData
            return buffer
        }
        if status == .error {
            throw ConversionError.converterFailed(error)
        }
        return out
    }
}
