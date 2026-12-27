import Foundation
import SkydiveSupport

/// Client for local Qwen3-ASR HTTP transcription server (`POST /v1/audio/transcriptions`),
/// enabling 100% local & free voice control paired with any text/vision LLM.
public actor LocalQwenASRClient {
    private let session: URLSession
    private let requestTimeoutSeconds: TimeInterval
    private var inFlightStartup: Task<Bool, Never>?

    public init(timeoutSeconds: TimeInterval = 45) {
        self.requestTimeoutSeconds = timeoutSeconds
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = timeoutSeconds
        cfg.timeoutIntervalForResource = timeoutSeconds
        self.session = URLSession(configuration: cfg)
    }

    public static func buildMultipartBody(
        wavData: Data,
        model: String,
        language: String,
        prompt: String,
        boundary: String
    ) -> Data {
        var body = Data()
        func appendField(name: String, value: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }

        appendField(name: "model", value: model)
        appendField(name: "language", value: language.isEmpty ? "auto" : language)
        appendField(name: "response_format", value: "json")
        if !prompt.isEmpty {
            appendField(name: "prompt", value: prompt)
        }

        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"utterance.wav\"\r\n".utf8))
        body.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
        body.append(wavData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }

    public func checkHealth(baseURL: String) async -> LocalQwenASRHealth {
        let trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let baseRoot = trimmed.hasSuffix("/v1") ? String(trimmed.dropLast(3)) : trimmed
        let probePaths = [
            "\(baseRoot)/api/dictation/status",
            "\(baseRoot)/health",
            "\(baseRoot)/v1/models",
            "\(trimmed)/models"
        ]
        var validURL = false
        for candidate in probePaths {
            guard let url = URL(string: candidate) else { continue }
            validURL = true
            var req = URLRequest(url: url)
            req.timeoutInterval = 1.8
            if let (_, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200..<300).contains(http.statusCode) {
                return LocalQwenASRHealth(isReachable: true, detail: "Speech service online (\(trimmed))")
            }
        }
        guard validURL else {
            return LocalQwenASRHealth(isReachable: false, detail: "Invalid Speech-to-Text URL")
        }
        return LocalQwenASRHealth(isReachable: false, detail: "Speech service offline at \(trimmed)")
    }

    /// Checks whether the speech server is online, and if a local loopback server is offline +
    /// `autoStartLocalServer` is enabled, attempts to launch a local STT server on demand.
    public func ensureServerReady(settings: LocalVoiceASRSettings) async -> LocalQwenASRHealth {
        let initial = await checkHealth(baseURL: settings.baseURL)
        if initial.isReachable || !settings.autoStartLocalServer {
            return initial
        }
        let started = await tryStartLocalServer(baseURL: settings.baseURL)
        if started {
            return await checkHealth(baseURL: settings.baseURL)
        }
        return LocalQwenASRHealth(
            isReachable: false,
            detail: "Speech server offline at \(settings.baseURL)."
        )
    }

    public static func transcriptionEndpointURL(from baseURL: String) -> URL? {
        let trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !trimmed.isEmpty else { return nil }
        let endpoint: String
        if trimmed.hasSuffix("/audio/transcriptions") {
            endpoint = trimmed
        } else if trimmed.hasSuffix("/v1") {
            endpoint = "\(trimmed)/audio/transcriptions"
        } else {
            endpoint = "\(trimmed)/v1/audio/transcriptions"
        }
        return URL(string: endpoint)
    }

    public func transcribe(
        pcm16Data: Data,
        sampleRate: Int = 16_000,
        settings: LocalVoiceASRSettings,
        contextPrompt: String = "",
        apiKey: String = ""
    ) async throws -> String {
        let wavData = WAVAudioEncoder.encodePCM16Mono(pcm16Data, sampleRate: sampleRate)
        do {
            return try await uploadWAV(wavData: wavData, settings: settings, contextPrompt: contextPrompt, apiKey: apiKey)
        } catch {
            if settings.autoStartLocalServer, await tryStartLocalServer(baseURL: settings.baseURL) {
                return try await uploadWAV(wavData: wavData, settings: settings, contextPrompt: contextPrompt, apiKey: apiKey)
            }
            throw error
        }
    }

    private func uploadWAV(
        wavData: Data,
        settings: LocalVoiceASRSettings,
        contextPrompt: String,
        apiKey: String
    ) async throws -> String {
        let trimmed = settings.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = Self.transcriptionEndpointURL(from: trimmed) else {
            throw SkydiveError.invalidCommand("Invalid Speech-to-Text URL: \(settings.baseURL)")
        }

        let boundary = "SkydiveSTT-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = requestTimeoutSeconds
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            req.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = Self.buildMultipartBody(
            wavData: wavData,
            model: settings.model,
            language: settings.language,
            prompt: contextPrompt,
            boundary: boundary
        )

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw SkydiveError.providerError("Speech-to-Text endpoint is not reachable at \(trimmed).")
        }

        guard let http = response as? HTTPURLResponse else {
            throw SkydiveError.providerError("Non-HTTP response from Speech-to-Text endpoint")
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw SkydiveError.providerError("Speech-to-Text HTTP \(http.statusCode): \(body.prefix(240))")
        }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let text = json["text"] as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func tryStartLocalServer(baseURL: String) async -> Bool {
        if let existing = inFlightStartup {
            return await existing.value
        }
        let task = Task<Bool, Never> { [weak self] in
            guard let self else { return false }
            let home = FileManager.default.homeDirectoryForCurrentUser
            let candidates = [
                home.appendingPathComponent(".local/bin/qwen-asr").path,
                home.appendingPathComponent(".local/share/qwen-asr/bin/qwen-asr").path,
                "/opt/homebrew/bin/qwen-asr",
                "/usr/local/bin/qwen-asr"
            ]
            guard let bin = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
                return false
            }

            let port = URL(string: baseURL)?.port ?? 8990
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: bin)
            proc.arguments = ["serve", "--port", "\(port)", "--idle-unload-minutes", "10"]

            // GUI apps launched from Finder/Dock receive a minimal PATH; prepend user & Homebrew bins
            // so `qwen-asr` can locate `ffmpeg` and helper tools reliably.
            var env = ProcessInfo.processInfo.environment
            let extraPaths = [
                home.appendingPathComponent(".local/bin").path,
                "/opt/homebrew/bin",
                "/usr/local/bin",
                "/usr/bin",
                "/bin"
            ]
            let existingPath = env["PATH"] ?? ""
            env["PATH"] = (extraPaths + (existingPath.isEmpty ? [] : [existingPath])).joined(separator: ":")
            proc.environment = env
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            guard (try? proc.run()) != nil else { return false }

            // Poll for HTTP readiness (cold Python/MLX startup can take several seconds)
            for _ in 0..<24 {
                try? await Task.sleep(for: .milliseconds(500))
                let health = await self.checkHealth(baseURL: baseURL)
                if health.isReachable { return true }
                if !proc.isRunning { return false }
            }
            return false
        }
        inFlightStartup = task
        let result = await task.value
        inFlightStartup = nil
        return result
    }
}

