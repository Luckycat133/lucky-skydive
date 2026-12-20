import Foundation
import SkydiveSupport
import Speech

/// On-device Apple `SFSpeechRecognizer` offline speech recognition fallback for WAV audio.
public actor AppleOfflineSpeechRecognizer {
    public init() {}

    public static func authorizationStatus() -> SFSpeechRecognizerAuthorizationStatus {
        SFSpeechRecognizer.authorizationStatus()
    }

    public static func isAuthorized() -> Bool {
        authorizationStatus() == .authorized
    }

    public static func requestAuthorizationIfNeeded() async -> Bool {
        let current = authorizationStatus()
        if current == .authorized { return true }
        guard current == .notDetermined else { return false }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    /// Pure helper mapping preferred ASR language codes to Apple speech locales.
    public static func bestLocale(preferredLanguage: String) -> Locale {
        let normalized = preferredLanguage
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        switch normalized {
        case "", "auto":
            return Locale.current
        case "zh", "zh-cn", "cmn", "cmn-hans-cn":
            return Locale(identifier: "zh-CN")
        case "en", "en-us":
            return Locale(identifier: "en-US")
        case "ja", "ja-jp":
            return Locale(identifier: "ja-JP")
        case "ko", "ko-kr":
            return Locale(identifier: "ko-KR")
        default:
            return Locale(identifier: preferredLanguage)
        }
    }

    public func transcribe(wavData: Data, language: String = "auto") async throws -> String {
        guard !wavData.isEmpty else {
            throw SkydiveError.providerError("Empty audio buffer.")
        }

        let status = Self.authorizationStatus()
        guard status == .authorized else {
            throw SkydiveError.permissionDenied(
                "Apple offline speech recognition is not authorized (status: \(status.rawValue))."
            )
        }

        let locale = Self.bestLocale(preferredLanguage: language)
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            throw SkydiveError.providerError(
                "Apple offline speech recognizer is unavailable for locale \(locale.identifier)."
            )
        }

        try Task.checkCancellation()

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("skydive-offline-asr-\(UUID().uuidString).wav")
        try wavData.write(to: tempURL, options: .atomic)
        defer {
            try? FileManager.default.removeItem(at: tempURL)
        }

        let request = SFSpeechURLRecognitionRequest(url: tempURL)
        request.shouldReportPartialResults = false
        if #available(macOS 15.0, *) {
            request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        }

        let state = RecognitionContinuationState()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard state.setContinuation(continuation) else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let task = recognizer.recognitionTask(with: request) { result, error in
                    if let error {
                        state.resumeOnce(with: .failure(SkydiveError.providerError(error.localizedDescription)))
                        return
                    }
                    guard let result else { return }
                    if result.isFinal {
                        let transcript = result.bestTranscription.formattedString
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        state.resumeOnce(with: .success(transcript))
                    }
                }
                state.attachTask(task)
            }
        } onCancel: {
            state.cancel()
        }
    }
}

private final class RecognitionContinuationState: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false
    private var cancelled = false
    private var continuation: CheckedContinuation<String, Error>?
    private var task: SFSpeechRecognitionTask?

    func setContinuation(_ continuation: CheckedContinuation<String, Error>) -> Bool {
        lock.withLock {
            if cancelled || resumed {
                resumed = true
                return false
            }
            self.continuation = continuation
            return true
        }
    }

    func attachTask(_ task: SFSpeechRecognitionTask) {
        let shouldCancel = lock.withLock { () -> Bool in
            if resumed || cancelled {
                return true
            }
            self.task = task
            return false
        }
        if shouldCancel {
            task.cancel()
        }
    }

    func cancel() {
        let (existingTask, cont): (SFSpeechRecognitionTask?, CheckedContinuation<String, Error>?) = lock.withLock {
            cancelled = true
            let currentTask = task
            task = nil
            if !resumed, let currentCont = continuation {
                resumed = true
                continuation = nil
                return (currentTask, currentCont)
            }
            resumed = true
            return (currentTask, nil)
        }
        existingTask?.cancel()
        cont?.resume(throwing: CancellationError())
    }

    func resumeOnce(with result: Result<String, Error>) {
        let cont: CheckedContinuation<String, Error>? = lock.withLock {
            guard !resumed else { return nil }
            resumed = true
            let current = continuation
            continuation = nil
            task = nil
            return current
        }
        cont?.resume(with: result)
    }
}
