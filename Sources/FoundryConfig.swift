import CSaysoCore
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

    fileprivate var rawCode: UInt8 {
        switch self {
        case .maiRealtime: return UInt8(SAYSO_FOUNDRY_MAI_REALTIME.rawValue)
        case .speechFast: return UInt8(SAYSO_FOUNDRY_SPEECH_FAST.rawValue)
        case .openaiAudio: return UInt8(SAYSO_FOUNDRY_OPENAI_AUDIO.rawValue)
        }
    }

    fileprivate init(rawCode: UInt8) {
        switch rawCode {
        case UInt8(SAYSO_FOUNDRY_MAI_REALTIME.rawValue): self = .maiRealtime
        case UInt8(SAYSO_FOUNDRY_SPEECH_FAST.rawValue): self = .speechFast
        default: self = .openaiAudio
        }
    }
}

/// Pure helpers for the Azure AI Foundry engine, backed by the pure-Rust core (`core/src/foundry_config.rs`).
enum FoundryConfig {
    static let apiVersion = "2025-10-15"
    static let openAIApiVersion = "2025-03-01-preview"
    static let models: [(name: String, note: String)] = [
        ("MAI-Transcribe-2-Streaming", "real-time streaming"),
        ("MAI-Transcribe-2", "fast transcription"),
        ("MAI-Transcribe-1.5", "deprecated 2026-12-19"),
    ]
    static let defaultModel = "MAI-Transcribe-2-Streaming"
    static let regions: Set<String> = ["centralindia", "centralus", "eastus", "northeurope", "southeastasia",
                                       "swedencentral", "westeurope", "westus", "westus2"]
    static let streamingRegions: Set<String> = ["centralus", "eastus2", "southeastasia", "swedencentral"]
    static var allRegions: Set<String> { regions.union(streamingRegions) }
    static let kinds: Set<String> = ["aiservices", "speechservices", "openai"]

    struct Deployment: Equatable {
        let name: String
        let modelName: String
        let modelVersion: String
        let format: String
        let proto: FoundryProtocol
    }

    static func isStreamingModel(_ model: String) -> Bool {
        var out = false
        let rc = RustCore.withUTF8(model) { p, n in sayso_foundry_is_streaming_model(p, n, &out) }
        guard RustCore.ok(rc, "sayso_foundry_is_streaming_model") else { return false }
        return out
    }

    static func inferredProtocol(forModel model: String) -> FoundryProtocol {
        protocolForDeployment(modelName: model)
    }

    static func protocolForDeployment(modelName: String) -> FoundryProtocol {
        var code: UInt8 = 0
        let rc = RustCore.withUTF8(modelName) { p, n in sayso_foundry_protocol_for_deployment(p, n, &code) }
        guard RustCore.ok(rc, "sayso_foundry_protocol_for_deployment") else { return .openaiAudio }
        return FoundryProtocol(rawCode: code)
    }

    static func regions(forModel model: String) -> Set<String> {
        isStreamingModel(model) ? streamingRegions : regions
    }

    static func deploymentName(from input: String) -> String? {
        var has = false
        var out = SaysoBuf(ptr: nil, len: 0, cap: 0)
        let rc = RustCore.withUTF8(input) { p, n in sayso_foundry_deployment_name(p, n, &has, &out) }
        guard RustCore.ok(rc, "sayso_foundry_deployment_name"), has else { sayso_buf_free(out); return nil }
        return RustCore.takeString(out)
    }

    static func hasNonEmptySubdomain(_ host: String, suffix: String) -> Bool {
        var out = false
        let rc = RustCore.withUTF8(host) { hp, hn in
            RustCore.withUTF8(suffix) { sp, sn in
                sayso_foundry_has_non_empty_subdomain(hp, hn, sp, sn, &out)
            }
        }
        guard RustCore.ok(rc, "sayso_foundry_has_non_empty_subdomain") else { return false }
        return out
    }

    static func isAllowedAzureURL(_ url: URL?) -> Bool {
        guard let url = url, let scheme = url.scheme, let host = url.host else { return false }
        var out = false
        let rc = RustCore.withUTF8(scheme) { sp, sn in
            RustCore.withUTF8(host) { hp, hn in
                RustCore.withUTF8(url.path) { pp, pn in
                    sayso_foundry_is_allowed_azure_url(sp, sn, hp, hn, pp, pn, &out)
                }
            }
        }
        guard RustCore.ok(rc, "sayso_foundry_is_allowed_azure_url") else { return false }
        return out
    }

    static func isSTTDeployment(modelName: String, capabilities: [String: String] = [:]) -> Bool {
        var flat: [String] = []
        flat.reserveCapacity(capabilities.count * 2)
        for (k, v) in capabilities { flat.append(k); flat.append(v) }
        var out = false
        let rc = RustCore.withUTF8(modelName) { mp, mn in
            RustCore.withUTF8Views(flat) { kvp, kvn in
                sayso_foundry_is_stt_deployment(mp, mn, kvp, kvn, &out)
            }
        }
        guard RustCore.ok(rc, "sayso_foundry_is_stt_deployment") else { return false }
        return out
    }

    static func parseDeployments(_ data: Data) -> (deployments: [Deployment], nextLink: String?) {
        var list = SaysoStrList(items: nil, len: 0, cap: 0)
        var hasNext = false
        var nextBuf = SaysoBuf(ptr: nil, len: 0, cap: 0)
        let rc = data.withUnsafeBytes { raw in
            sayso_foundry_parse_deployments(raw.bindMemory(to: UInt8.self).baseAddress, raw.count,
                                            &list, &hasNext, &nextBuf)
        }
        guard RustCore.ok(rc, "sayso_foundry_parse_deployments") else {
            sayso_str_list_free(list)
            sayso_buf_free(nextBuf)
            return ([], nil)
        }
        let flat = RustCore.takeStringList(list)
        let nextLink: String?
        if hasNext { nextLink = RustCore.takeString(nextBuf) } else { sayso_buf_free(nextBuf); nextLink = nil }
        var out: [Deployment] = []
        out.reserveCapacity(flat.count / 5)
        var i = 0
        while i + 4 < flat.count {
            let protoCode = UInt8(flat[i + 4]) ?? UInt8(SAYSO_FOUNDRY_OPENAI_AUDIO.rawValue)
            out.append(Deployment(name: flat[i], modelName: flat[i + 1], modelVersion: flat[i + 2],
                                  format: flat[i + 3], proto: FoundryProtocol(rawCode: protoCode)))
            i += 5
        }
        return (out, nextLink)
    }

    static func resourceName(from input: String) -> String? {
        var has = false
        var out = SaysoBuf(ptr: nil, len: 0, cap: 0)
        let rc = RustCore.withUTF8(input) { p, n in sayso_foundry_resource_name(p, n, &has, &out) }
        guard RustCore.ok(rc, "sayso_foundry_resource_name"), has else { sayso_buf_free(out); return nil }
        return RustCore.takeString(out)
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

    static func definition(model: String) -> Data {
        var out = SaysoBuf(ptr: nil, len: 0, cap: 0)
        let rc = RustCore.withUTF8(model) { p, n in sayso_foundry_definition(p, n, &out) }
        guard RustCore.ok(rc, "sayso_foundry_definition") else { sayso_buf_free(out); return Data() }
        return RustCore.takeData(out)
    }

    static func realtimeSessionUpdate(model: String, language: String? = "en") -> Data {
        var out = SaysoBuf(ptr: nil, len: 0, cap: 0)
        let rc = RustCore.withUTF8(model) { mp, mn in
            if let language = language {
                return RustCore.withUTF8(language) { lp, ln in
                    sayso_foundry_realtime_session_update(mp, mn, true, lp, ln, &out)
                }
            }
            return sayso_foundry_realtime_session_update(mp, mn, false, nil, 0, &out)
        }
        guard RustCore.ok(rc, "sayso_foundry_realtime_session_update") else { sayso_buf_free(out); return Data() }
        return RustCore.takeData(out)
    }

    static func realtimeAudioAppend(_ samples: [Float]) -> Data {
        var out = SaysoBuf(ptr: nil, len: 0, cap: 0)
        let rc = samples.withUnsafeBufferPointer { buf in
            sayso_foundry_realtime_audio_append(buf.baseAddress, buf.count, &out)
        }
        guard RustCore.ok(rc, "sayso_foundry_realtime_audio_append") else { sayso_buf_free(out); return Data() }
        return RustCore.takeData(out)
    }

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

    static func parseRealtimeEvent(_ data: Data) -> RealtimeEvent? {
        var kind: UInt8 = 0
        var payload = SaysoBuf(ptr: nil, len: 0, cap: 0)
        let rc = data.withUnsafeBytes { raw in
            sayso_foundry_parse_realtime_event(raw.bindMemory(to: UInt8.self).baseAddress, raw.count,
                                               &kind, &payload)
        }
        guard RustCore.ok(rc, "sayso_foundry_parse_realtime_event") else { sayso_buf_free(payload); return nil }
        switch kind {
        case 1: sayso_buf_free(payload); return .sessionCreated
        case 2: sayso_buf_free(payload); return .sessionUpdated
        case 3: sayso_buf_free(payload); return .bufferCommitted
        case 4: return .delta(RustCore.takeString(payload))
        case 5: return .intermediate(RustCore.takeString(payload))
        case 6: return .completed(RustCore.takeString(payload))
        case 7: return .failed(RustCore.takeString(payload))
        case 8: return .ignored(RustCore.takeString(payload))
        default: sayso_buf_free(payload); return nil
        }
    }

    static func pcm16(_ samples: [Float]) -> Data {
        var out = SaysoBuf(ptr: nil, len: 0, cap: 0)
        let rc = samples.withUnsafeBufferPointer { buf in
            sayso_foundry_pcm16(buf.baseAddress, buf.count, &out)
        }
        guard RustCore.ok(rc, "sayso_foundry_pcm16") else { sayso_buf_free(out); return Data() }
        return RustCore.takeData(out)
    }

    static func wav(_ samples: [Float], sampleRate: Int = 16_000) -> Data {
        var out = SaysoBuf(ptr: nil, len: 0, cap: 0)
        let rc = samples.withUnsafeBufferPointer { buf in
            sayso_foundry_wav(buf.baseAddress, buf.count, UInt32(max(0, sampleRate)), &out)
        }
        guard RustCore.ok(rc, "sayso_foundry_wav") else { sayso_buf_free(out); return Data() }
        return RustCore.takeData(out)
    }

    static func multipart(wav: Data, definition: Data, boundary: String) -> Data {
        var out = SaysoBuf(ptr: nil, len: 0, cap: 0)
        let rc = wav.withUnsafeBytes { wb in
            definition.withUnsafeBytes { db in
                RustCore.withUTF8(boundary) { bp, bn in
                    sayso_foundry_multipart(wb.bindMemory(to: UInt8.self).baseAddress, wb.count,
                                            db.bindMemory(to: UInt8.self).baseAddress, db.count,
                                            bp, bn, &out)
                }
            }
        }
        guard RustCore.ok(rc, "sayso_foundry_multipart") else { sayso_buf_free(out); return Data() }
        return RustCore.takeData(out)
    }

    static func openAIMultipart(wav: Data, language: String? = "en", boundary: String) -> Data {
        var out = SaysoBuf(ptr: nil, len: 0, cap: 0)
        let rc = wav.withUnsafeBytes { wb in
            RustCore.withUTF8(boundary) { bp, bn in
                if let language = language {
                    return RustCore.withUTF8(language) { lp, ln in
                        sayso_foundry_openai_multipart(wb.bindMemory(to: UInt8.self).baseAddress, wb.count,
                                                       true, lp, ln, bp, bn, &out)
                    }
                }
                return sayso_foundry_openai_multipart(wb.bindMemory(to: UInt8.self).baseAddress, wb.count,
                                                      false, nil, 0, bp, bn, &out)
            }
        }
        guard RustCore.ok(rc, "sayso_foundry_openai_multipart") else { sayso_buf_free(out); return Data() }
        return RustCore.takeData(out)
    }

    static func transcript(fromResponse data: Data) -> String? {
        var has = false
        var out = SaysoBuf(ptr: nil, len: 0, cap: 0)
        let rc = data.withUnsafeBytes { raw in
            sayso_foundry_transcript_from_response(raw.bindMemory(to: UInt8.self).baseAddress, raw.count, &has, &out)
        }
        guard RustCore.ok(rc, "sayso_foundry_transcript_from_response"), has else { sayso_buf_free(out); return nil }
        return RustCore.takeString(out)
    }

    static func openAITranscript(fromResponse data: Data) -> String? {
        var has = false
        var out = SaysoBuf(ptr: nil, len: 0, cap: 0)
        let rc = data.withUnsafeBytes { raw in
            sayso_foundry_openai_transcript_from_response(raw.bindMemory(to: UInt8.self).baseAddress, raw.count, &has, &out)
        }
        guard RustCore.ok(rc, "sayso_foundry_openai_transcript_from_response"), has else { sayso_buf_free(out); return nil }
        return RustCore.takeString(out)
    }

    static func errorReason(status: Int, body: Data, proto: FoundryProtocol = .speechFast) -> String {
        var out = SaysoBuf(ptr: nil, len: 0, cap: 0)
        let rc = body.withUnsafeBytes { raw in
            sayso_foundry_error_reason(Int32(status), raw.bindMemory(to: UInt8.self).baseAddress, raw.count,
                                       proto.rawCode, &out)
        }
        guard RustCore.ok(rc, "sayso_foundry_error_reason") else { sayso_buf_free(out); return "HTTP \(status)" }
        return RustCore.takeString(out)
    }
}
