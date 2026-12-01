import Foundation

/// Which engine turns speech into text.
enum SpeechEngineChoice: String, CaseIterable, Identifiable {
    case local, foundry
    var id: String { rawValue }
    var title: String { self == .local ? "On this Mac (Phonon-2)" : "Azure AI Foundry" }
}

/// Pure helpers for the Azure AI Foundry engine (MAI-Transcribe through Azure Speech fast transcription). No networking here,
/// so `scripts/test.sh` can check them. Facts below are from Microsoft Learn (MAI-Transcribe page and Speech regions page,
/// read 2026-11-30): there is no API that lists MAI models, so availability is the documented model and region list, and
/// `FoundryDiscovery` confirms it per resource with a probe.
enum FoundryConfig {
    static let apiVersion = "2025-10-15"
    /// Newest first. MAI-Transcribe-1 was retired on 2026-08-20, so it is not offered.
    static let models: [(name: String, note: String)] = [
        ("MAI-Transcribe-2", "current"),
        ("MAI-Transcribe-1.5", "deprecated 2026-12-19"),
    ]
    static let defaultModel = "MAI-Transcribe-2"
    /// Regions where Microsoft documents "Transcribe with MAI-Transcribe".
    static let regions: Set<String> = ["centralindia", "centralus", "eastus", "northeurope", "southeastasia",
                                       "swedencentral", "westeurope", "westus", "westus2"]
    /// Resource kinds that host Azure Speech.
    static let kinds: Set<String> = ["aiservices", "speechservices"]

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

    /// The `definition` part of the request: English, MAI enhanced mode, no timestamps (SaySo only needs the text).
    static func definition(model: String) -> Data {
        let body: [String: Any] = [
            "locales": ["en"],
            "enhancedMode": ["enabled": true, "model": model, "modelOptions": ["timestamps": "none", "transcribeStyle": "verbatim"]],
        ]
        return try! JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    /// 16 kHz mono float samples as a 16-bit PCM WAV file.
    static func wav(_ samples: [Float], sampleRate: Int = 16_000) -> Data {
        var pcm = Data(capacity: samples.count * 2)
        for s in samples {
            let v = Int16(max(-1, min(1, s)) * Float(Int16.max))
            withUnsafeBytes(of: v.littleEndian) { pcm.append(contentsOf: $0) }
        }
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

    /// The transcript in a fast-transcription response: `combinedPhrases[].text`, joined. Nil when the shape is unexpected.
    static func transcript(fromResponse data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let combined = json["combinedPhrases"] as? [[String: Any]] else { return nil }
        return combined.compactMap { $0["text"] as? String }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A short reason from an Azure error body ({"error":{"code","message"}} or {"code","message"}), for the settings page.
    static func errorReason(status: Int, body: Data) -> String {
        var message = ""
        if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            let err = (json["error"] as? [String: Any]) ?? json
            message = [err["code"] as? String, err["message"] as? String].compactMap { $0 }.joined(separator: ": ")
        }
        switch status {
        case 401: return "Not signed in or token rejected (401). Run `az login`." + (message.isEmpty ? "" : " \(message)")
        case 403: return "Access denied (403). Give your account the Cognitive Services Speech User role on this resource." + (message.isEmpty ? "" : " \(message)")
        case 404: return "Endpoint not found (404). Check the resource name and that it has a custom subdomain." + (message.isEmpty ? "" : " \(message)")
        case 429: return "Throttled (429)." + (message.isEmpty ? "" : " \(message)")
        default: return "HTTP \(status)" + (message.isEmpty ? "" : ": \(message)")
        }
    }
}
