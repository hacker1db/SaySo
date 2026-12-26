import Foundation

/// Which engine turns speech into text.
enum SpeechEngineChoice: String, CaseIterable, Identifiable {
    case local, foundry
    var id: String { rawValue }
    var title: String { self == .local ? "On this Mac (Phonon-2)" : "Azure AI Foundry" }
}

/// Which Azure AI Foundry wire protocol a speech-to-text model uses.
enum FoundryProtocol: String, CaseIterable, Identifiable, Equatable {
    case maiRealtime
    case speechFast
    case openaiAudio

    var id: String { rawValue }
    var title: String {
        switch self {
        case .maiRealtime: return "MAI Realtime (WebSocket)"
        case .speechFast: return "Azure Speech fast transcription"
        case .openaiAudio: return "OpenAI Audio (/audio/transcriptions)"
        }
    }
    var shortNote: String {
        switch self {
        case .maiRealtime: return "real-time streaming"
        case .speechFast: return "fast transcription"
        case .openaiAudio: return "OpenAI audio"
        }
    }
}

/// Pure helpers for the Azure AI Foundry engine (MAI-Transcribe-2-Streaming over the Realtime WebSocket API,
/// MAI-Transcribe-2 / 1.5 over Azure Speech fast transcription, and any deployed OpenAI-compatible STT model
/// such as Whisper or GPT-4o Transcribe over `/audio/transcriptions`). No networking here, so `scripts/test.sh`
/// can check them.
enum FoundryConfig {
    static let apiVersion = "2025-10-15"
    static let openAIApiVersion = "2025-03-01-preview"
    /// Built-in MAI-Transcribe models, newest first. MAI-Transcribe-1 was retired on 2026-08-20, so it is not offered.
    static let models: [(name: String, note: String)] = [
        ("MAI-Transcribe-2-Streaming", "real-time streaming"),
        ("MAI-Transcribe-2", "fast transcription"),
        ("MAI-Transcribe-1.5", "deprecated 2026-12-19"),
    ]
    static let defaultModel = "MAI-Transcribe-2-Streaming"
    /// Regions where Microsoft documents "Transcribe with MAI-Transcribe" (fast transcription).
    static let regions: Set<String> = ["centralindia", "centralus", "eastus", "northeurope", "southeastasia",
                                       "swedencentral", "westeurope", "westus", "westus2"]
    /// Regions where Microsoft documents MAI-Transcribe-2-Streaming over the Realtime API.
    static let streamingRegions: Set<String> = ["centralus", "eastus2", "southeastasia", "swedencentral"]
    static var allRegions: Set<String> { regions.union(streamingRegions) }
    /// Resource kinds that host Azure Speech / Foundry / OpenAI speech-to-text models.
    static let kinds: Set<String> = ["aiservices", "speechservices", "openai"]

    struct Deployment: Equatable {
        let name: String
        let modelName: String
        let modelVersion: String
        let format: String
        let proto: FoundryProtocol
    }

    static func isStreamingModel(_ model: String) -> Bool {
        model.lowercased().contains("streaming")
    }

    static func inferredProtocol(forModel model: String) -> FoundryProtocol {
        protocolForDeployment(modelName: model)
    }

    static func protocolForDeployment(modelName: String) -> FoundryProtocol {
        let m = modelName.lowercased()
        if m.contains("mai-transcribe") || m.hasPrefix("mai-") {
            return isStreamingModel(m) ? .maiRealtime : .speechFast
        }
        return .openaiAudio
    }

    static func regions(forModel model: String) -> Set<String> {
        isStreamingModel(model) ? streamingRegions : regions
    }

    /// Validates an Azure deployment name (`[A-Za-z0-9._-]`, 1–64 chars, no path traversal).
    static func deploymentName(from input: String) -> String? {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= 64, s != ".", s != "..", !s.contains(".."),
              s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-") }) else {
            return nil
        }
        return s
    }

    /// Whether a host has a single non-empty DNS label before `suffix`.
    static func hasNonEmptySubdomain(_ host: String, suffix: String) -> Bool {
        guard host.hasSuffix(suffix) else { return false }
        let label = host.dropLast(suffix.count)
        return !label.isEmpty && !label.contains(".")
    }

    /// Pure URL allowlist used by `AzureGate.allows(_:)`.
    static func isAllowedAzureURL(_ url: URL?) -> Bool {
        guard let url = url, let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return false }
        switch scheme {
        case "https":
            return host == "management.azure.com"
                || hasNonEmptySubdomain(host, suffix: ".cognitiveservices.azure.com")
                || hasNonEmptySubdomain(host, suffix: ".openai.azure.com")
        case "wss":
            return hasNonEmptySubdomain(host, suffix: ".services.ai.azure.com") && url.path == "/mai/v1/realtime"
        default:
            return false
        }
    }

    /// Whether an ARM deployment looks like a speech-to-text model based on its model name or declared capabilities.
    static func isSTTDeployment(modelName: String, capabilities: [String: String] = [:]) -> Bool {
        let sttCapKeys: Set<String> = ["audiotranscription", "audio_transcription", "speechtotext", "speech_to_text", "transcription"]
        for (k, v) in capabilities {
            if sttCapKeys.contains(k.lowercased()) && v.lowercased() == "true" { return true }
        }
        let m = modelName.lowercased()
        return m.contains("whisper") || m.contains("transcribe") || m.contains("speech-to-text") || m.contains("speech2text")
    }

    /// Parses one page of ARM `GET .../deployments` JSON into speech-to-text deployments plus an optional `nextLink`.
    static func parseDeployments(_ data: Data) -> (deployments: [Deployment], nextLink: String?) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ([], nil) }
        let nextLink = json["nextLink"] as? String
        guard let items = json["value"] as? [[String: Any]] else { return ([], nextLink) }
        var result: [Deployment] = []
        for item in items {
            guard let rawName = item["name"] as? String, let name = deploymentName(from: rawName) else { continue }
            let props = item["properties"] as? [String: Any] ?? [:]
            if let state = props["provisioningState"] as? String, state.lowercased() != "succeeded" { continue }
            let model = props["model"] as? [String: Any] ?? [:]
            let modelName = model["name"] as? String ?? ""
            let modelVersion = model["version"] as? String ?? ""
            let format = model["format"] as? String ?? ""
            var caps: [String: String] = [:]
            if let rawCaps = props["capabilities"] as? [String: Any] {
                for (k, v) in rawCaps {
                    if let s = v as? String { caps[k] = s }
                    else if let b = v as? Bool { caps[k] = b ? "true" : "false" }
                }
            }
            guard isSTTDeployment(modelName: modelName, capabilities: caps) else { continue }
            result.append(Deployment(name: name, modelName: modelName, modelVersion: modelVersion,
                                     format: format, proto: protocolForDeployment(modelName: modelName)))
        }
        return (result, nextLink)
    }

    /// Accepts a resource name or any of its endpoint URLs and returns the resource (custom subdomain) name, lowercased.
    /// "https://acme-ai.cognitiveservices.azure.com/", "acme-ai.services.ai.azure.com", "https://acme-ai.openai.azure.com/x"
    /// and "acme-ai" all give "acme-ai". Returns nil when the input cannot be a resource name.
    static func resourceName(from input: String) -> String? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let range = s.range(of: "://") { s = String(s[range.upperBound...]) }
        if let slash = s.firstIndex(of: "/") { s = String(s[..<slash]) }
        if let colon = s.firstIndex(of: ":") { s = String(s[..<colon]) }
        let suffixes = [".cognitiveservices.azure.com", ".services.ai.azure.com", ".openai.azure.com", ".api.cognitive.microsoft.com"]
        for suffix in suffixes where s.hasSuffix(suffix) { s = String(s.dropLast(suffix.count)); break }
        // Azure custom subdomains: 2-64 characters, letters, digits and hyphens, not starting or ending with a hyphen.
        guard s.count >= 2, s.count <= 64, s.first != "-", s.last != "-",
              s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return nil }
        return s
    }

    static func transcribeURL(resource: String) -> URL {
        URL(string: "https://\(resource).cognitiveservices.azure.com/speechtotext/transcriptions:transcribe?api-version=\(apiVersion)")!
    }

    static func realtimeURL(resource: String) -> URL {
        URL(string: "wss://\(resource).services.ai.azure.com/mai/v1/realtime")!
    }

    static func openAITranscribeURL(resource: String, deployment: String) -> URL? {
        guard let safe = deploymentName(from: deployment) else { return nil }
        return URL(string: "https://\(resource).openai.azure.com/openai/deployments/\(safe)/audio/transcriptions?api-version=\(openAIApiVersion)")
    }

    /// The `definition` part of a fast-transcription request: English, MAI enhanced mode, no timestamps.
    static func definition(model: String) -> Data {
        let body: [String: Any] = [
            "locales": ["en"],
            "enhancedMode": ["enabled": true, "model": model, "modelOptions": ["timestamps": "none", "transcribeStyle": "verbatim"]],
        ]
        return try! JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    /// Initial `session.update` event for MAI-Transcribe-2-Streaming over `/mai/v1/realtime`.
    /// Server-side turn detection is unsupported for raw transcription sessions (`turn_detection: null`),
    /// so the client sends `input_audio_buffer.commit` at segment/recording boundaries.
    static func realtimeSessionUpdate(model: String, language: String? = "en") -> Data {
        var transcription: [String: Any] = ["model": model.lowercased()]
        if let language = language, !language.isEmpty { transcription["language"] = language }
        let body: [String: Any] = [
            "type": "session.update",
            "session": [
                "type": "transcription",
                "audio": [
                    "input": [
                        "format": ["type": "audio/pcm", "rate": 16_000],
                        "transcription": transcription,
                        "turn_detection": NSNull(),
                    ] as [String: Any],
                ],
            ] as [String: Any],
        ]
        return try! JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    /// `input_audio_buffer.append` event with base64-encoded 16 kHz mono 16-bit PCM audio.
    static func realtimeAudioAppend(_ samples: [Float]) -> Data {
        let body: [String: Any] = [
            "type": "input_audio_buffer.append",
            "audio": pcm16(samples).base64EncodedString(),
        ]
        return try! JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    /// `input_audio_buffer.commit` event that finalizes buffered audio into a completed transcript.
    static let realtimeAudioCommit: Data = Data("{\"type\":\"input_audio_buffer.commit\"}".utf8)

    enum RealtimeEvent: Equatable {
        case sessionCreated
        case sessionUpdated
        case bufferCommitted
        case delta(String)
        case intermediate(String)
        case completed(String)
        case failed(String)
        case ignored(String)
    }

    /// Parses one server JSON event from `/mai/v1/realtime`. Returns nil if the payload is not valid JSON with a `type`.
    static func parseRealtimeEvent(_ data: Data) -> RealtimeEvent? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else { return nil }
        switch type {
        case "session.created": return .sessionCreated
        case "session.updated": return .sessionUpdated
        case "input_audio_buffer.committed": return .bufferCommitted
        case "conversation.item.input_audio_transcription.delta":
            return .delta(json["delta"] as? String ?? "")
        case "conversation.item.input_audio_transcription.intermediate":
            return .intermediate(json["intermediate"] as? String ?? "")
        case "conversation.item.input_audio_transcription.completed":
            return .completed((json["transcript"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        case "conversation.item.input_audio_transcription.failed", "error":
            let err = (json["error"] as? [String: Any]) ?? json
            let reason = [err["code"] as? String, err["message"] as? String].compactMap { $0 }.joined(separator: ": ")
            return .failed(reason.isEmpty ? "Azure Realtime transcription failed." : reason)
        default:
            return .ignored(type)
        }
    }

    /// 16 kHz mono float samples as raw 16-bit little-endian PCM bytes.
    static func pcm16(_ samples: [Float]) -> Data {
        var pcm = Data(capacity: samples.count * 2)
        for s in samples {
            let v = Int16(max(-1, min(1, s)) * Float(Int16.max))
            withUnsafeBytes(of: v.littleEndian) { pcm.append(contentsOf: $0) }
        }
        return pcm
    }

    /// 16 kHz mono float samples as a 16-bit PCM WAV file.
    static func wav(_ samples: [Float], sampleRate: Int = 16_000) -> Data {
        let pcm = pcm16(samples)
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + pcm.count)); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(pcm.count)); d.append(pcm)
        return d
    }

    /// multipart/form-data body with the `audio` file and the `definition` JSON.
    static func multipart(wav: Data, definition: Data, boundary: String) -> Data {
        var d = Data()
        func line(_ s: String) { d.append(Data((s + "\r\n").utf8)) }
        line("--\(boundary)")
        line("Content-Disposition: form-data; name=\"audio\"; filename=\"audio.wav\"")
        line("Content-Type: audio/wav"); line("")
        d.append(wav); line("")
        line("--\(boundary)")
        line("Content-Disposition: form-data; name=\"definition\"")
        line("Content-Type: application/json"); line("")
        d.append(definition); line("")
        line("--\(boundary)--")
        return d
    }

    /// multipart/form-data body for Azure OpenAI `/audio/transcriptions` (`file`, `response_format`, optional `language`).
    static func openAIMultipart(wav: Data, language: String? = "en", boundary: String) -> Data {
        var d = Data()
        func line(_ s: String) { d.append(Data((s + "\r\n").utf8)) }
        line("--\(boundary)")
        line("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"")
        line("Content-Type: audio/wav"); line("")
        d.append(wav); line("")
        line("--\(boundary)")
        line("Content-Disposition: form-data; name=\"response_format\""); line("")
        line("json")
        if let language = language, !language.isEmpty {
            line("--\(boundary)")
            line("Content-Disposition: form-data; name=\"language\""); line("")
            line(language)
        }
        line("--\(boundary)--")
        return d
    }

    /// The transcript in a fast-transcription response: `combinedPhrases[].text`, joined. Nil when the shape is unexpected.
    static func transcript(fromResponse data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let combined = json["combinedPhrases"] as? [[String: Any]] else { return nil }
        return combined.compactMap { $0["text"] as? String }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The transcript in an Azure OpenAI `/audio/transcriptions` JSON response: `{"text": "..."}`. Nil when unexpected.
    static func openAITranscript(fromResponse data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = json["text"] as? String else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A short reason from an Azure error body ({"error":{"code","message"}} or {"code","message"}), for the settings page.
    static func errorReason(status: Int, body: Data, proto: FoundryProtocol = .speechFast) -> String {
        var message = ""
        if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            let err = (json["error"] as? [String: Any]) ?? json
            message = [err["code"] as? String, err["message"] as? String].compactMap { $0 }.joined(separator: ": ")
        }
        switch status {
        case 401: return "Not signed in or token rejected (401). Run `az login`." + (message.isEmpty ? "" : " \(message)")
        case 403:
            let role: String
            switch proto {
            case .maiRealtime: role = "Azure AI User (or Cognitive Services User)"
            case .speechFast: role = "Cognitive Services Speech User"
            case .openaiAudio: role = "Cognitive Services OpenAI User"
            }
            return "Access denied (403). Give your account the \(role) role on this resource." + (message.isEmpty ? "" : " \(message)")
        case 404:
            let hint: String
            switch proto {
            case .maiRealtime: hint = "Check that MAI-Transcribe-2-Streaming is deployed on this Foundry resource."
            case .speechFast: hint = "Check the resource name and that it has a custom subdomain."
            case .openaiAudio: hint = "Check the deployment name and that it is deployed on this resource."
            }
            return "Endpoint not found (404). \(hint)" + (message.isEmpty ? "" : " \(message)")
        case 429: return "Throttled (429)." + (message.isEmpty ? "" : " \(message)")
        default: return "HTTP \(status)" + (message.isEmpty ? "" : ": \(message)")
        }
    }
}
