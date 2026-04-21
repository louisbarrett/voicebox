import AVFoundation
import Foundation
import Speech

/// Always-available facade over the macOS 26 Apple Speech backend. Every
/// callsite in the rest of the app goes through this enum instead of
/// referencing `AppleSpeechBackendImpl` directly, which keeps the
/// `@available(macOS 26.0, *)` gating in one place.
enum AppleSpeech {
    /// True when the current OS can actually run the on-device transcriber.
    /// False on pre-macOS-26 or when `SpeechTranscriber.isAvailable` reports
    /// unsupported hardware.
    static func isAvailable() -> Bool {
        if #available(macOS 26.0, *) {
            return SpeechTranscriber.isAvailable
        }
        return false
    }

    /// Build a backend instance. Returns a stub that fails loudly when the
    /// current OS is pre-macOS-26, so callers don't have to branch.
    static func makeBackend(locale: Locale) -> TranscriptionBackend {
        if #available(macOS 26.0, *) {
            return AppleSpeechBackendImpl(locale: locale)
        }
        return AppleSpeechUnavailableStub(locale: locale)
    }

    static func isLocaleInstalled(_ locale: Locale) async -> Bool {
        if #available(macOS 26.0, *) {
            return await AppleSpeechBackendImpl(locale: locale).isLocaleInstalled()
        }
        return false
    }

    static func prepareAssets(locale: Locale) async throws {
        if #available(macOS 26.0, *) {
            try await AppleSpeechBackendImpl(locale: locale).prepareAssets()
            return
        }
        throw NSError(
            domain: "voicebox.apple-speech",
            code: -999,
            userInfo: [NSLocalizedDescriptionKey: unavailableReason]
        )
    }

    static var unavailableReason: String {
        "Apple Speech requires macOS 26.0 or later on a supported device."
    }
}

// MARK: - Always-available stub

/// Fallback `TranscriptionBackend` returned by `AppleSpeech.makeBackend`
/// when Apple Speech can't run on this OS. Every session immediately fails
/// with an informative error so the UI can surface the "why".
///
/// Marked `@unchecked Sendable` because its only mutable state is the three
/// user-supplied callbacks, which we always invoke from the main queue.
private final class AppleSpeechUnavailableStub: TranscriptionBackend, @unchecked Sendable {
    var onFinalText: ((String) -> Void)?
    var onStateChange: ((BackendState) -> Void)?
    var onError: ((Error) -> Void)?

    private(set) var state: BackendState = .inactive

    let displayName: String
    let isAvailable = false

    init(locale: Locale) {
        self.displayName = "Apple Speech (\(locale.identifier))"
    }

    func start() {
        let err = NSError(
            domain: "voicebox.apple-speech",
            code: -999,
            userInfo: [NSLocalizedDescriptionKey: AppleSpeech.unavailableReason]
        )
        state = .failed(err.localizedDescription)
        DispatchQueue.main.async { [weak self] in
            self?.onStateChange?(.failed(err.localizedDescription))
            self?.onError?(err)
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {}

    func finish() {
        state = .inactive
        DispatchQueue.main.async { [weak self] in
            self?.onStateChange?(.inactive)
        }
    }

    func cancel() {
        state = .inactive
    }
}

// MARK: - Real implementation (requires macOS 26)

/// Transcription backend powered by `SpeechAnalyzer` + `SpeechTranscriber`
/// (macOS 26, "Apple Intelligence" on-device speech). Model assets are
/// downloaded lazily on first use via `AssetInventory`.
///
/// Lifecycle: every PTT press creates a fresh analyzer + input stream
/// because `SpeechAnalyzer` sessions are one-shot. The transcriber itself,
/// the best audio format, and the converter are cached between sessions so
/// there's no asset-download cost after the first run.
///
/// Marked `@unchecked Sendable` because the class coordinates work across
/// an audio render thread (`append(_:)`), a `SpeechAnalyzer` Task, and the
/// main queue. The serialization discipline — state transitions and
/// callback fan-out hop to the main queue, and the Speech analyzer handles
/// its own internal queue — is manual rather than compiler-enforced, so we
/// opt out of automatic Sendable checking.
@available(macOS 26.0, *)
final class AppleSpeechBackendImpl: TranscriptionBackend, @unchecked Sendable {
    var onFinalText: ((String) -> Void)?
    var onStateChange: ((BackendState) -> Void)?
    var onError: ((Error) -> Void)?

    private(set) var state: BackendState = .inactive {
        didSet {
            guard state != oldValue else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.onStateChange?(self.state)
            }
        }
    }

    let displayName: String
    var isAvailable: Bool { SpeechTranscriber.isAvailable }

    private let requestedLocale: Locale
    private var resolvedLocale: Locale?
    private var transcriber: SpeechTranscriber?
    private var analyzer: SpeechAnalyzer?
    private var analyzerFormat: AVAudioFormat?
    private var converter: BufferConverter?

    private var inputBuilder: AsyncStream<AnalyzerInput>.Continuation?
    private var analyzerTask: Task<Void, Error>?
    private var resultsTask: Task<Void, Never>?

    private var finalizedText: String = ""
    private var latestVolatile: String = ""
    private var sessionActive = false

    init(locale: Locale = .current) {
        self.requestedLocale = locale
        self.displayName = "Apple Speech (\(locale.identifier))"
    }

    // MARK: - TranscriptionBackend

    func start() {
        guard !sessionActive else { return }
        sessionActive = true
        finalizedText = ""
        latestVolatile = ""
        state = .preparing
        Task { [weak self] in
            await self?.openSession()
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let builder = inputBuilder else { return }
        do {
            let converted = try converter?.convert(buffer) ?? buffer
            builder.yield(AnalyzerInput(buffer: converted))
        } catch {
            DispatchQueue.main.async { [weak self] in self?.onError?(error) }
        }
    }

    func finish() {
        guard sessionActive else { return }
        Task { [weak self] in await self?.finalizeSession() }
    }

    func cancel() {
        Task { [weak self] in await self?.abortSession() }
    }

    // MARK: - Asset preparation

    /// Ensures the current locale's speech model is installed. Safe to call
    /// repeatedly; a no-op when assets are already present.
    func prepareAssets() async throws {
        try await ensureTranscriber()
    }

    func isLocaleInstalled() async -> Bool {
        guard let locale = await resolveLocale() else { return false }
        let installed = await SpeechTranscriber.installedLocales
        return installed.contains(where: { $0.identifier == locale.identifier })
    }

    // MARK: - Session lifecycle

    private func openSession() async {
        do {
            guard SpeechTranscriber.isAvailable else {
                throw Self.error("Apple SpeechTranscriber isn't available on this device.")
            }
            try await ensureTranscriber()
            guard let transcriber else {
                throw Self.error("Failed to create SpeechTranscriber.")
            }

            let analyzer = SpeechAnalyzer(modules: [transcriber])
            self.analyzer = analyzer

            let (stream, builder) = AsyncStream<AnalyzerInput>.makeStream()
            inputBuilder = builder

            resultsTask = Task { [weak self] in
                guard let stream = self?.transcriber?.results else { return }
                do {
                    for try await result in stream {
                        self?.handleResult(result)
                    }
                } catch {
                    if !(error is CancellationError) {
                        DispatchQueue.main.async { self?.onError?(error) }
                    }
                }
            }

            analyzerTask = Task { [weak self] in
                do {
                    try await self?.analyzer?.start(inputSequence: stream)
                } catch {
                    if !(error is CancellationError) {
                        DispatchQueue.main.async { self?.onError?(error) }
                    }
                }
            }

            state = .ready
        } catch {
            state = .failed(error.localizedDescription)
            DispatchQueue.main.async { [weak self] in self?.onError?(error) }
            sessionActive = false
        }
    }

    private func ensureTranscriber() async throws {
        if resolvedLocale == nil {
            guard let locale = await resolveLocale() else {
                throw Self.error("Locale \(requestedLocale.identifier) isn't supported by Apple Speech.")
            }
            resolvedLocale = locale
        }
        guard let locale = resolvedLocale else {
            throw Self.error("Failed to resolve locale for Apple Speech.")
        }

        // Build a fresh `SpeechTranscriber` every session. Calling
        // `finalizeAndFinishThroughEndOfInput()` on the analyzer leaves
        // the transcriber in a "locked" state (its internal worker has
        // been finalized) and reusing it in a new analyzer session
        // triggers the Speech framework precondition
        // `Attempt to modify worker after it was locked`, which crashes
        // the process. Asset installs are cached by the OS, so creating
        // a new transcriber for an already-supported locale is cheap.
        let tr = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults],
            attributeOptions: []
        )

        if let request = try await AssetInventory.assetInstallationRequest(supporting: [tr]) {
            try await request.downloadAndInstall()
        }

        transcriber = tr

        // The analyzer's preferred audio format is also locale-stable,
        // so we only probe it the first time. The converter caches on
        // that format and can be reused across sessions.
        if analyzerFormat == nil {
            let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [tr])
            analyzerFormat = format
            if let format {
                converter = BufferConverter(targetFormat: format)
            }
        }
    }

    private func resolveLocale() async -> Locale? {
        await SpeechTranscriber.supportedLocale(equivalentTo: requestedLocale)
    }

    private func handleResult(_ result: SpeechTranscriber.Result) {
        let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        if result.isFinal {
            if !text.isEmpty {
                if !finalizedText.isEmpty { finalizedText += " " }
                finalizedText += text
            }
            latestVolatile = ""
        } else {
            latestVolatile = text
        }
    }

    private func finalizeSession() async {
        inputBuilder?.finish()
        inputBuilder = nil
        do {
            // `finalizeAndFinishThroughEndOfInput()` is the right "end of
            // PTT" call — it flushes every pending result (turning the
            // last volatile segment into an `isFinal` result) AND ends
            // the transcriber's `results` AsyncSequence.
            try await analyzer?.finalizeAndFinishThroughEndOfInput()
        } catch {
            if !(error is CancellationError) {
                DispatchQueue.main.async { [weak self] in self?.onError?(error) }
            }
        }
        // With the results stream terminated, `for try await result in …`
        // inside `resultsTask` returns naturally. Awaiting the task means
        // we've observed every result the transcriber emitted, including
        // the final one that supersedes any trailing volatile text.
        //
        // Bound both awaits with a short timeout so a stuck Speech task
        // can't wedge the whole app in "Inserting…" forever.
        await Self.awaitWithTimeout(seconds: 2.0) { [weak self] in
            _ = await self?.resultsTask?.value
        }
        await Self.awaitWithTimeout(seconds: 2.0) { [weak self] in
            _ = try? await self?.analyzerTask?.value
        }

        var output = finalizedText
        if output.isEmpty { output = latestVolatile }
        output = output.trimmingCharacters(in: .whitespacesAndNewlines)

        await resetSessionState()

        let final = output
        // Always notify (even with empty text) so the AppDelegate state
        // machine can leave `.waitingForFinal`. The delegate filters
        // empty strings before pasting.
        DispatchQueue.main.async { [weak self] in self?.onFinalText?(final) }
    }

    /// Run `body` with a wall-clock ceiling. On timeout we simply stop
    /// awaiting — any outstanding Speech tasks keep running in the
    /// background and will be released when their captured references
    /// drop. The point is strictly to keep the finalize path bounded.
    private static func awaitWithTimeout(
        seconds: Double,
        _ body: @escaping @Sendable () async -> Void
    ) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await body() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            }
            _ = await group.next()
            group.cancelAll()
        }
    }

    private func abortSession() async {
        if let analyzer {
            await analyzer.cancelAndFinishNow()
        }
        inputBuilder?.finish()
        resultsTask?.cancel()
        analyzerTask?.cancel()
        await resetSessionState()
    }

    private func resetSessionState() async {
        inputBuilder = nil
        analyzer = nil
        analyzerTask = nil
        resultsTask = nil
        // Drop the per-session transcriber — once its analyzer has
        // finalized (or been cancelled), its worker is locked and must
        // not be reused. `ensureTranscriber()` will rebuild it on the
        // next `start()`.
        transcriber = nil
        finalizedText = ""
        latestVolatile = ""
        sessionActive = false
        state = .inactive
    }

    // MARK: - Errors

    private static func error(_ message: String) -> NSError {
        NSError(domain: "voicebox.apple-speech",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }
}
