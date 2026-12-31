// Assert-based self-check for the tap gesture (top-level code, so it must be main.swift). Run scripts/test.sh.
import AVFoundation
import Foundation

var failures = 0
func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !condition() { print("FAIL line \(line): \(message)"); failures += 1 }
}

check(RustCore.abiVersion == 1, "Rust core FFI linked and ABI version matches")

var g = TapGesture()
// Double-tap starts immediately on the second key-down; releasing that second tap keeps listening.
check(g.triggerDown(at: 0.00, keyCode: 54) == .none, "first press only starts a tap")
check(g.triggerUp(at: 0.10, active: false) == .none, "first tap only arms")
check(g.triggerDown(at: 0.30, keyCode: 54) == .start, "second quick press starts immediately on key-down")
check(g.triggerUp(at: 0.38, active: true) == .none, "releasing the tap that started double-tap does not stop")
// While listening, one tap stops.
check(g.triggerDown(at: 5.00, keyCode: 54, active: true) == .none, "press while listening waits for release")
check(g.triggerUp(at: 5.10, active: true) == .stop, "single tap stops while listening")

// Hold-to-talk (0.40 s, clearly past the longest tap).
var h = TapGesture()
h.triggerDown(at: 0, keyCode: 54); check(h.holdCheck(at: 0.40, active: false) == .start, "holding alone starts at 0.40 s")
check(h.triggerUp(at: 2.0, active: true) == .stop, "releasing a hold finishes")
h = TapGesture()
h.triggerDown(at: 0, keyCode: 54); _ = h.holdCheck(at: 0.40, active: false)
check(h.otherInput() == .cancel, "⌘+key during hold cancels")
check(h.triggerUp(at: 0.8, active: false) == .none, "release after cancelled hold does nothing")
h = TapGesture()
h.triggerDown(at: 0, keyCode: 54); h.otherInput(); check(h.holdCheck(at: 0.40, active: false) == .none, "⌘C held is not hold-to-talk")
h = TapGesture()
h.triggerDown(at: 0, keyCode: 54); check(h.holdCheck(at: 0.40, active: true) == .none, "hold while listening does nothing")
h = TapGesture()
h.triggerDown(at: 0, keyCode: 54); check(h.holdCheck(at: 0.2, active: false) == .none, "short press is not a hold")
// No press length is both a tap and a hold: whatever still counts as a tap must not start hold-to-talk.
for ms in stride(from: 10, through: 600, by: 5) {
    let t = Double(ms) / 1000
    var tap = TapGesture(), hold = TapGesture()
    tap.triggerDown(at: 0, keyCode: 54); let isTap = tap.triggerUp(at: t, active: true) == .stop
    hold.triggerDown(at: 0, keyCode: 54); let isHold = hold.holdCheck(at: t, active: false) == .start
    check(!(isTap && isHold), "a \(ms) ms press is both a tap and a hold")
}

// Slow second tap does not start.
g = TapGesture()
g.triggerDown(at: 0, keyCode: 54); _ = g.triggerUp(at: 0.1, active: false)
check(g.triggerDown(at: 1.0, keyCode: 54) == .none, "gap too long on down")
check(g.triggerUp(at: 1.1, active: false) == .none, "gap too long on up")

// A held first press is not a tap and does not arm a double-tap.
g = TapGesture()
g.triggerDown(at: 0, keyCode: 54); check(g.triggerUp(at: 0.5, active: false) == .none, "held press is not a tap")
check(g.triggerDown(at: 0.6, keyCode: 54) == .none, "tap after long press does not start")

// ⌘C right after a stray tap: speculative start on second down is immediately cancelled by otherInput.
g = TapGesture()
g.triggerDown(at: 0, keyCode: 54); _ = g.triggerUp(at: 0.1, active: false)
check(g.triggerDown(at: 0.2, keyCode: 54) == .start, "second press starts speculatively")
check(g.otherInput() == .cancel, "pressing C before releasing cancels the speculative start")
check(g.triggerUp(at: 0.3, active: false) == .none, "releasing ⌘ after ⌘C does nothing")
check(g.triggerDown(at: 0.4, keyCode: 54) == .none, "pending tap was voided by ⌘C")
check(g.triggerUp(at: 0.45, active: false) == .none, "single tap after ⌘C only arms")

// ⌘V while listening does not stop dictation.
g = TapGesture()
g.triggerDown(at: 0, keyCode: 54, active: true); g.otherInput(); check(g.triggerUp(at: 0.1, active: true) == .none, "shortcut while listening keeps going")

// Both ⌘ keys overlapping (hold left ⌘, ⌘C, tap right ⌘): never a clean tap, spoil survives.
g = TapGesture()
g.triggerDown(at: 0, keyCode: 55, active: true); g.otherInput(); g.triggerDown(at: 0.1, keyCode: 54, active: true)
check(g.triggerUp(at: 0.15, active: true) == .none, "overlapping command keys do not stop")
g = TapGesture()
g.triggerDown(at: 0, keyCode: 55, active: true); g.triggerDown(at: 0.05, keyCode: 54, active: true)
check(g.triggerUp(at: 0.1, active: true) == .none, "two keys down at once is not a tap")

// Lost key-up recovery: same physical key pressed again (e.g. after lock screen / Secure Input) recovers cleanly.
g = TapGesture()
g.triggerDown(at: 0, keyCode: 54) // key-up lost by macOS
check(g.triggerDown(at: 5.0, keyCode: 54) == .none, "same physical key recovers from lost key-up")
check(g.triggerUp(at: 5.08, active: false) == .none, "first recovered tap arms cleanly")
check(g.triggerDown(at: 5.20, keyCode: 54) == .start, "second tap after lost key-up starts immediately")

// Timing defaults: hold starts as soon as a press stops being a tap; a slightly longer gap allowed between taps.
check(TapGesture().holdDelay == 0.40 && TapGesture().maxTap == 0.35 && TapGesture().maxGap == 0.45, "gesture timing defaults")
g = TapGesture()
check(!g.isPressed, "idle gesture is not pressed")
g.triggerDown(at: 0, keyCode: 54); check(g.isPressed, "pressed after key-down")
_ = g.triggerUp(at: 0.1, active: false); check(!g.isPressed, "released after key-up")
// A gap just inside maxGap still starts; just outside does not.
g = TapGesture()
g.triggerDown(at: 0, keyCode: 54); _ = g.triggerUp(at: 0.1, active: false)
check(g.triggerDown(at: 0.54, keyCode: 54) == .start, "second press 0.44 s after first release starts")
g = TapGesture()
g.triggerDown(at: 0, keyCode: 54); _ = g.triggerUp(at: 0.1, active: false)
check(g.triggerDown(at: 0.56, keyCode: 54) == .none, "second press 0.46 s after first release does not start")
// A double-tap while busy (e.g. still transcribing) never starts.
g = TapGesture()
g.triggerDown(at: 0, keyCode: 54, active: true); _ = g.triggerUp(at: 0.1, active: false)
check(g.triggerDown(at: 0.2, keyCode: 54, active: true) == .none, "no speculative start while busy")

// Reset clears stale state.
g = TapGesture()
g.triggerDown(at: 0, keyCode: 54); g.reset()
check(g.holdCheck(at: 1.0, active: false) == .none, "reset cancels stale hold")

// ⌘-click: the click (reported as other input) spoils the press.
g = TapGesture()
g.triggerDown(at: 0, keyCode: 54, active: true); g.otherInput(); check(g.triggerUp(at: 0.2, active: true) == .none, "⌘-click does not stop")

check(ShortcutTrigger.deviceMask(forKeyCode: 54) == 0x10 && ShortcutTrigger.deviceMask(forKeyCode: 55) == 0x08, "device masks")
check(ShortcutTrigger.isKeyDown(keyCode: 54, rawFlags: 0x100110, genericFlagPresent: true) == true, "right ⌘ down with device bit")
check(ShortcutTrigger.isKeyDown(keyCode: 54, rawFlags: 0x100108, genericFlagPresent: true) == false, "right ⌘ up while left ⌘ held")
check(ShortcutTrigger.isKeyDown(keyCode: 54, rawFlags: 0x100000, genericFlagPresent: true) == true, "synthetic right ⌘ down without device bits")
check(ShortcutTrigger.isKeyDown(keyCode: 56, rawFlags: 0x100, genericFlagPresent: false) == false, "shift release detected as up")
check(ShortcutTrigger.isKeyDown(keyCode: 56, rawFlags: 0x20102, genericFlagPresent: true) == true, "shift press detected as down")

// Release without a recorded press is ignored.
g = TapGesture()
check(g.triggerUp(at: 1, active: true) == .none, "stray release ignored")

check(ShortcutTrigger.eitherCommand.keyCodes == [54, 55], "either command covers both keys")
check(ShortcutTrigger.controlOptionSpace.isModifierGesture == false, "classic shortcut is not a gesture")
check(ShortcutTrigger.rightCommand.startHint == "Double-tap right ⌘", "hint text")

// Parity fixture trace (400 dense transitions covering double-tap starts, hold starts, stops, cancels)
// and modifier mask checks (generated by scripts/gen-shortcut-fixture.sh).
do {
    let data = try Data(contentsOf: URL(fileURLWithPath: "Tests/Fixtures/shortcut_parity.json"))
    let root = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    let counts = root["counts"] as! [String: Int]
    check((counts["doubleTapStarts"] ?? 0) >= 3 && (counts["holdStarts"] ?? 0) >= 3 && (counts["stops"] ?? 0) >= 3 && (counts["cancels"] ?? 0) >= 3,
          "shortcut fixture covers double-tap starts, hold starts, stops, and cancels: \(counts)")
    let steps = root["steps"] as! [[String: Any]]
    var pg = TapGesture()
    for (idx, step) in steps.enumerated() {
        let op = step["op"] as! String
        let t = step["t"] as! Double
        let kcRaw = step["kc"] as! Int
        let active = step["active"] as! Bool
        let expOut = step["out"] as! Int
        let expPressed = step["pressed"] as! Bool
        let expHold = step["hold"] as! Bool
        let out: TapGesture.Output
        switch op {
        case "down": out = pg.triggerDown(at: t, keyCode: kcRaw >= 0 ? UInt16(kcRaw) : nil, active: active)
        case "up": out = pg.triggerUp(at: t, active: active)
        case "other": out = pg.otherInput()
        case "hold": out = pg.holdCheck(at: t, active: active)
        default: pg.reset(); out = .none
        }
        let code = out == .start ? 1 : (out == .stop ? 2 : (out == .cancel ? 3 : 0))
        check(code == expOut && pg.isPressed == expPressed && pg.holdActive == expHold,
              "parity shortcut step \(idx) (\(op)): got (\(code), \(pg.isPressed), \(pg.holdActive))")
    }
    let maskChecks = root["maskChecks"] as! [[String: Any]]
    check(maskChecks.count >= 300, "shortcut fixture includes modifier mask checks: \(maskChecks.count)")
    for row in maskChecks {
        let code = UInt16(row["code"] as! Int)
        let raw = UInt(row["raw"] as! Int)
        let generic = row["generic"] as! Bool
        let expected = row["down"] as! Bool
        check(ShortcutTrigger.isKeyDown(keyCode: code, rawFlags: raw, genericFlagPresent: generic) == expected,
              "parity shortcut mask(\(code), \(raw), \(generic))")
    }
} catch {
    check(false, "failed to load Shortcut parity fixtures: \(error)")
}
// Cleanup: fillers, repeats and false starts go; meaning words stay.
check(TextCleanup.tidy("um so I think uh we should go") == "So I think we should go", "fillers removed: \(TextCleanup.tidy("um so I think uh we should go"))")
check(TextCleanup.tidy("So, um, we should ship it.") == "So, we should ship it.", "filler with commas: \(TextCleanup.tidy("So, um, we should ship it."))")
check(TextCleanup.tidy("I want I want to go to the the store.") == "I want to go to the store.", "repeats: \(TextCleanup.tidy("I want I want to go to the the store."))")
check(TextCleanup.tidy("Dial 5 5 5.") == "Dial 5 5 5.", "repeated digits are kept")
check(TextCleanup.tidy("I like the plan. you know it works.") == "I like the plan. You know it works.", "like/you know kept, sentences capitalized")
check(TextCleanup.tidy("Hmm.") == "", "filler-only text becomes empty")
check(TextCleanup.applyCustomWords("I use say so daily", rules: "say so => SaySo\n# comment") == "I use SaySo daily", "custom words")
check(TextCleanup.applyCustomWords("essay solutions", rules: "say so => SaySo") == "essay solutions", "custom words match whole words only")
// Foundry: resource names from URLs, request pieces, response parsing.
check(FoundryConfig.resourceName(from: "https://Acme-AI.cognitiveservices.azure.com/") == "acme-ai", "resource from cognitiveservices URL")
check(FoundryConfig.resourceName(from: "acme-ai.services.ai.azure.com") == "acme-ai", "resource from Foundry host")
check(FoundryConfig.resourceName(from: "https://acme-ai.openai.azure.com/openai/deployments/x") == "acme-ai", "resource from OpenAI URL")
check(FoundryConfig.resourceName(from: " acme-ai ") == "acme-ai", "bare resource name")
check(FoundryConfig.resourceName(from: "acme' or 1==1") == nil, "rejects characters outside a subdomain (no query injection)")
check(FoundryConfig.resourceName(from: "-bad") == nil, "rejects a leading hyphen")
check(FoundryConfig.transcribeURL(resource: "acme-ai").absoluteString == "https://acme-ai.cognitiveservices.azure.com/speechtotext/transcriptions:transcribe?api-version=2025-10-15", "transcribe URL")
check(FoundryConfig.realtimeURL(resource: "acme-ai").absoluteString == "wss://acme-ai.services.ai.azure.com/mai/v1/realtime", "realtime URL")
check(FoundryConfig.isStreamingModel("MAI-Transcribe-2-Streaming") && !FoundryConfig.isStreamingModel("MAI-Transcribe-2"), "streaming model detection")
check(FoundryConfig.regions(forModel: "MAI-Transcribe-2-Streaming").contains("eastus2") && !FoundryConfig.regions(forModel: "MAI-Transcribe-2").contains("eastus2"), "streaming regions include eastus2")
check(FoundryConfig.pcm16([0, 0.5, -0.5, 1]).count == 8, "16-bit PCM byte count")
let wav = FoundryConfig.wav([0, 0.5, -0.5, 1])
check(wav.count == 44 + 8 && String(data: wav.prefix(4), encoding: .ascii) == "RIFF", "16-bit mono WAV")
let def = String(data: FoundryConfig.definition(model: "MAI-Transcribe-2"), encoding: .utf8) ?? ""
check(def.contains("\"model\":\"MAI-Transcribe-2\"") && def.contains("\"enabled\":true") && def.contains("\"locales\":[\"en\"]"), "definition JSON: \(def)")
let sessionUpdate = String(data: FoundryConfig.realtimeSessionUpdate(model: "MAI-Transcribe-2-Streaming"), encoding: .utf8) ?? ""
check(sessionUpdate.contains("\"type\":\"session.update\"") && sessionUpdate.contains("\"model\":\"mai-transcribe-2-streaming\"") && sessionUpdate.contains("\"rate\":16000") && sessionUpdate.contains("\"turn_detection\":null"), "realtime session.update JSON: \(sessionUpdate)")
let appendEvt = String(data: FoundryConfig.realtimeAudioAppend([0, 1]), encoding: .utf8) ?? ""
check(appendEvt.contains("\"type\":\"input_audio_buffer.append\"") && appendEvt.contains("\"audio\":"), "realtime audio append JSON")
check(FoundryConfig.parseRealtimeEvent(Data("{\"type\":\"session.created\"}".utf8)) == .sessionCreated, "parse session.created")
check(FoundryConfig.parseRealtimeEvent(Data("{\"type\":\"session.updated\"}".utf8)) == .sessionUpdated, "parse session.updated")
check(FoundryConfig.parseRealtimeEvent(Data("{\"type\":\"input_audio_buffer.committed\"}".utf8)) == .bufferCommitted, "parse buffer committed")
check(FoundryConfig.parseRealtimeEvent(Data("{\"type\":\"conversation.item.input_audio_transcription.delta\",\"delta\":\"Hello\"}".utf8)) == .delta("Hello"), "parse delta")
check(FoundryConfig.parseRealtimeEvent(Data("{\"type\":\"conversation.item.input_audio_transcription.intermediate\",\"intermediate\":\" world\"}".utf8)) == .intermediate(" world"), "parse intermediate")
check(FoundryConfig.parseRealtimeEvent(Data("{\"type\":\"conversation.item.input_audio_transcription.completed\",\"transcript\":\"Hello world!\"}".utf8)) == .completed("Hello world!"), "parse completed")
check(FoundryConfig.parseRealtimeEvent(Data("{\"type\":\"error\",\"error\":{\"code\":\"invalid_request_error\",\"message\":\"bad\"}}".utf8)) == .failed("invalid_request_error: bad"), "parse error")
check(FoundryConfig.transcript(fromResponse: Data("{\"durationMilliseconds\":900,\"combinedPhrases\":[{\"text\":\"Hello there.\"}],\"phrases\":[]}".utf8)) == "Hello there.", "combinedPhrases text")
check(FoundryConfig.errorReason(status: 403, body: Data()).contains("Speech User"), "403 explains the role")
check(FoundryConfig.errorReason(status: 403, body: Data(), proto: .maiRealtime).contains("Azure AI User"), "403 streaming explains Azure AI User role")
check(FoundryConfig.errorReason(status: 403, body: Data(), proto: .openaiAudio).contains("OpenAI User"), "403 OpenAI explains OpenAI User role")
check(FoundryConfig.errorReason(status: 404, body: Data(), proto: .openaiAudio).contains("deployment name"), "404 OpenAI mentions deployment name")

// Track C: any Azure AI Foundry STT model (protocols, deployment validation, ARM parsing, OpenAI audio, URL allowlist).
check(FoundryConfig.kinds.contains("openai") && FoundryConfig.kinds.contains("aiservices") && FoundryConfig.kinds.contains("speechservices"), "kinds include openai, aiservices, speechservices")
check(FoundryConfig.inferredProtocol(forModel: "MAI-Transcribe-2-Streaming") == .maiRealtime, "infer maiRealtime")
check(FoundryConfig.inferredProtocol(forModel: "MAI-Transcribe-2") == .speechFast, "infer speechFast")
check(FoundryConfig.inferredProtocol(forModel: "MAI-Transcribe-1.5") == .speechFast, "infer speechFast for 1.5")
check(FoundryConfig.inferredProtocol(forModel: "whisper") == .openaiAudio, "infer openaiAudio for whisper")
check(FoundryConfig.inferredProtocol(forModel: "gpt-4o-transcribe") == .openaiAudio, "infer openaiAudio for gpt-4o-transcribe")
check(!FoundryProtocol.maiRealtime.title.isEmpty && !FoundryProtocol.speechFast.title.isEmpty && !FoundryProtocol.openaiAudio.title.isEmpty, "protocol titles non-empty")

check(FoundryConfig.deploymentName(from: "whisper") == "whisper", "simple deployment name")
check(FoundryConfig.deploymentName(from: " gpt-4o_transcribe.v1 ") == "gpt-4o_transcribe.v1", "deployment name trims and allows ._-")
check(FoundryConfig.deploymentName(from: "") == nil, "rejects empty deployment name")
check(FoundryConfig.deploymentName(from: String(repeating: "a", count: 65)) == nil, "rejects >64 char deployment name")
check(FoundryConfig.deploymentName(from: String(repeating: "a", count: 64)) != nil, "accepts 64 char deployment name")
check(FoundryConfig.deploymentName(from: ".") == nil && FoundryConfig.deploymentName(from: "..") == nil, "rejects dot segments")
check(FoundryConfig.deploymentName(from: "foo..bar") == nil, "rejects embedded ..")
check(FoundryConfig.deploymentName(from: "foo/bar") == nil, "rejects slash")
check(FoundryConfig.deploymentName(from: "foo?bar=1") == nil, "rejects query string")
check(FoundryConfig.deploymentName(from: "foo bar") == nil, "rejects space")

check(FoundryConfig.isSTTDeployment(modelName: "whisper", capabilities: [:]), "whisper is STT")
check(FoundryConfig.isSTTDeployment(modelName: "gpt-4o-transcribe", capabilities: [:]), "gpt-4o-transcribe is STT")
check(FoundryConfig.isSTTDeployment(modelName: "gpt-4o-mini-transcribe", capabilities: [:]), "gpt-4o-mini-transcribe is STT")
check(FoundryConfig.isSTTDeployment(modelName: "MAI-Transcribe-2", capabilities: [:]), "MAI-Transcribe-2 is STT")
check(FoundryConfig.isSTTDeployment(modelName: "custom-model", capabilities: ["audioTranscription": "true"]), "capability audioTranscription is STT")
check(!FoundryConfig.isSTTDeployment(modelName: "gpt-4o", capabilities: ["chatCompletion": "true"]), "gpt-4o is not STT")
check(!FoundryConfig.isSTTDeployment(modelName: "tts-1", capabilities: [:]), "tts-1 is not STT")
check(!FoundryConfig.isSTTDeployment(modelName: "text-embedding-3-large", capabilities: [:]), "embeddings is not STT")

check(FoundryConfig.protocolForDeployment(modelName: "whisper") == .openaiAudio, "protocolForDeployment whisper")
check(FoundryConfig.protocolForDeployment(modelName: "gpt-4o-transcribe") == .openaiAudio, "protocolForDeployment gpt-4o-transcribe")
check(FoundryConfig.protocolForDeployment(modelName: "MAI-Transcribe-2") == .speechFast, "protocolForDeployment MAI-Transcribe-2")
check(FoundryConfig.protocolForDeployment(modelName: "MAI-Transcribe-2-Streaming") == .maiRealtime, "protocolForDeployment MAI-Transcribe-2-Streaming")

let armJSON = """
{
  "value": [
    {"name": "my-whisper", "properties": {"provisioningState": "Succeeded", "model": {"format": "OpenAI", "name": "whisper", "version": "001"}, "capabilities": {"audioTranscription": "true"}}},
    {"name": "chat-4o", "properties": {"provisioningState": "Succeeded", "model": {"format": "OpenAI", "name": "gpt-4o", "version": "2024-08-06"}, "capabilities": {"chatCompletion": "true"}}},
    {"name": "failed-stt", "properties": {"provisioningState": "Failed", "model": {"format": "OpenAI", "name": "gpt-4o-transcribe", "version": "1"}}},
    {"name": "bad/../dep", "properties": {"provisioningState": "Succeeded", "model": {"format": "OpenAI", "name": "whisper", "version": "001"}}},
    {"name": "transcribe-mini", "properties": {"provisioningState": "Succeeded", "model": {"format": "OpenAI", "name": "gpt-4o-mini-transcribe", "version": "2025-03-20"}}}
  ],
  "nextLink": "https://management.azure.com/next-page"
}
"""
let parsedARM = FoundryConfig.parseDeployments(Data(armJSON.utf8))
check(parsedARM.nextLink == "https://management.azure.com/next-page", "parseDeployments extracts nextLink")
check(parsedARM.deployments.count == 2, "parseDeployments keeps only succeeded valid STT deployments: \(parsedARM.deployments.count)")
check(parsedARM.deployments[0].name == "my-whisper" && parsedARM.deployments[0].proto == .openaiAudio && parsedARM.deployments[0].modelVersion == "001", "first parsed deployment")
check(parsedARM.deployments[1].name == "transcribe-mini" && parsedARM.deployments[1].modelName == "gpt-4o-mini-transcribe", "second parsed deployment")

check(FoundryConfig.openAITranscribeURL(resource: "acme-ai", deployment: "my-whisper")?.absoluteString
      == "https://acme-ai.openai.azure.com/openai/deployments/my-whisper/audio/transcriptions?api-version=2025-03-01-preview", "openAITranscribeURL")
check(FoundryConfig.openAITranscribeURL(resource: "acme-ai", deployment: "../evil") == nil, "openAITranscribeURL rejects traversal")

let oaiMultipart = String(data: FoundryConfig.openAIMultipart(wav: Data("WAV".utf8), language: "en", boundary: "b123"), encoding: .utf8) ?? ""
check(oaiMultipart.contains("name=\"file\"; filename=\"audio.wav\"") && oaiMultipart.contains("name=\"response_format\"\r\n\r\njson") && oaiMultipart.contains("name=\"language\"\r\n\r\nen"), "openAIMultipart format")
check(FoundryConfig.openAITranscript(fromResponse: Data("{\"text\":\"  Hello OpenAI!  \"}".utf8)) == "Hello OpenAI!", "openAITranscript trims text")
check(FoundryConfig.openAITranscript(fromResponse: Data("{\"other\":1}".utf8)) == nil, "openAITranscript rejects missing text")

// URL allowlist (used by AzureGate.allows).
check(FoundryConfig.isAllowedAzureURL(URL(string: "https://management.azure.com/providers/Microsoft.ResourceGraph/resources")), "allow ARM")
check(FoundryConfig.isAllowedAzureURL(URL(string: "https://acme-ai.cognitiveservices.azure.com/speechtotext/transcriptions:transcribe")), "allow cognitiveservices")
check(FoundryConfig.isAllowedAzureURL(URL(string: "https://acme-ai.openai.azure.com/openai/deployments/whisper/audio/transcriptions")), "allow openai")
check(FoundryConfig.isAllowedAzureURL(URL(string: "wss://acme-ai.services.ai.azure.com/mai/v1/realtime")), "allow mai realtime wss")
check(!FoundryConfig.isAllowedAzureURL(URL(string: "https://.openai.azure.com/x")), "reject empty subdomain")
check(!FoundryConfig.isAllowedAzureURL(URL(string: "https://a.b.openai.azure.com/x")), "reject multi-label subdomain")
check(!FoundryConfig.isAllowedAzureURL(URL(string: "http://acme-ai.openai.azure.com/x")), "reject non-https")
check(!FoundryConfig.isAllowedAzureURL(URL(string: "https://evil.example.com/x")), "reject non-azure host")
check(!FoundryConfig.isAllowedAzureURL(URL(string: "wss://acme-ai.services.ai.azure.com/other")), "reject wrong wss path")

check(DictationStatistics.savedSeconds(words: 0, seconds: 0) == 0, "empty stats")
check(DictationStatistics.savedSeconds(words: 120, seconds: 60) == 120, "savings versus 40 wpm")
check(DictationStatistics.savedSeconds(words: 40, seconds: 120) == 0, "no negative savings")

// MARK: Tidy edge cases
func tidyIs(_ input: String, _ expected: String, line: Int = #line) {
    let got = TextCleanup.tidy(input)
    check(got == expected, "tidy(\"\(input)\") = \"\(got)\", expected \"\(expected)\"", line: line)
}
tidyIs("The ER is busy tonight.", "The ER is busy tonight.")
tidyIs("Um, ER doctors are busy.", "ER doctors are busy.")
tidyIs("It is 5 mm wide.", "It is 5 mm wide.")
tidyIs("The 3 hm reading is fine.", "The 3 hm reading is fine.")
tidyIs("mm, that sounds good.", "That sounds good.")
tidyIs("Hm, let me think.", "Let me think.")
tidyIs("Uh-huh, that works.", "Uh-huh, that works.")
tidyIs("Mhm, sure.", "Mhm, sure.")
tidyIs("mm-hmm, okay.", "Mm-hmm, okay.")
tidyIs("Is it, um?", "Is it?")
tidyIs("We did it, uh!", "We did it!")
tidyIs("I think — uh — we should go.", "I think — we should go.")
tidyIs("We went, uh. Then we left.", "We went. Then we left.")
tidyIs("It works. Works for me.", "It works. Works for me.")
tidyIs("I know that that is true.", "I know that that is true.")
tidyIs("We had had enough.", "We had had enough.")
tidyIs("What it is is a bug.", "What it is is a bug.")
tidyIs("It was very very good.", "It was very very good.")
tidyIs("No no no, not that one.", "No no no, not that one.")
tidyIs("Bye bye for now.", "Bye bye for now.")
tidyIs("Ha ha, very funny.", "Ha ha, very funny.")
tidyIs("We visited Walla Walla last year.", "We visited Walla Walla last year.")
tidyIs("She sang New York, New York all night.", "She sang New York, New York all night.")
tidyIs("I I think so.", "I think so.")
tidyIs("The the plan is fine.", "The plan is fine.")
tidyIs("Visit example.com for more.", "Visit example.com for more.")
tidyIs("Use a tool, e.g. a hammer.", "Use a tool, e.g. a hammer.")
tidyIs("Ask Dr. Smith first.", "Ask Dr. Smith first.")
tidyIs("it works. so we ship it! really? yes.", "It works. So we ship it! Really? Yes.")
tidyIs("He said \"done.\" then left.", "He said \"done.\" Then left.")
check(TextCleanup.join(["I went to the store", "And then we left."]) == "I went to the store and then we left.", "join lowers a chunk-start capital mid-sentence: \(TextCleanup.join(["I went to the store", "And then we left."]))")
check(TextCleanup.join(["It works.", "And then we left."]) == "It works. And then we left.", "join keeps capitals after a sentence end")
check(TextCleanup.join(["We met in", "Paris in spring."]) == "We met in Paris in spring.", "join keeps names")
check(TextCleanup.join(["Then", "I think so."]) == "Then I think so.", "join keeps I")
check(TextCleanup.join(["", "  One.  ", "", "Two."]) == "One. Two.", "join skips empty chunks")
check(TextCleanup.customWordsIdempotent("say so => SaySo"), "simple rule is idempotent")
check(!TextCleanup.customWordsIdempotent("deck => deck slides"), "self-expanding rule is not idempotent")

// Parity corpus captured against the original Swift implementation (includes emoji, combining marks, RTL, CJK, fillers, repeats, corrections).
do {
    let data = try Data(contentsOf: URL(fileURLWithPath: "Tests/Fixtures/text_cleanup_parity.json"))
    let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    for item in json["tidy"] as! [[String: String]] {
        let got = TextCleanup.tidy(item["in"]!)
        check(got == item["out"]!, "parity tidy(\(item["in"]!.debugDescription)): got \(got.debugDescription), expected \(item["out"]!.debugDescription)")
    }
    for item in json["corrections"] as! [[String: String]] {
        let got = TextCleanup.corrections(item["in"]!)
        check(got == item["out"]!, "parity corrections(\(item["in"]!.debugDescription)): got \(got.debugDescription), expected \(item["out"]!.debugDescription)")
    }
    for item in json["capitalize"] as! [[String: String]] {
        let got = TextCleanup.capitalizeSentences(item["in"]!)
        check(got == item["out"]!, "parity capitalize(\(item["in"]!.debugDescription)): got \(got.debugDescription), expected \(item["out"]!.debugDescription)")
    }
    for item in json["custom"] as! [[String: String]] {
        let got = TextCleanup.applyCustomWords(item["text"]!, rules: item["rules"]!)
        check(got == item["out"]!, "parity custom(\(item["text"]!.debugDescription)): got \(got.debugDescription), expected \(item["out"]!.debugDescription)")
    }
    for item in json["idempotent"] as! [[String: Any]] {
        let got = TextCleanup.customWordsIdempotent(item["rules"] as! String)
        check(got == (item["out"] as! Bool), "parity idempotent(\(item["rules"]!))")
    }
    for item in json["join"] as! [[String: Any]] {
        let got = TextCleanup.join(item["parts"] as! [String])
        check(got == (item["out"] as! String), "parity join(\(item["parts"]!)): got \(got.debugDescription)")
    }
    let longIn = Array(repeating: "um, so I want I want to check the the 5 mm cable, uh, on Tuesday, no, Wednesday.", count: 150).joined(separator: " ")
    let longTidied = TextCleanup.tidy(longIn)
    check(!longTidied.contains(" um") && !longTidied.contains(" uh") && longTidied.contains("5 mm") && !longTidied.contains("the the"), "very long input tidied cleanly")

    // Regression checks from differential review: number backtracking before am/pm/decimal prefixes,
    // full Unicode case folding, combining marks in repeats, U+200B trimming, consecutive cues, and deep join stack safety.
    check(TextCleanup.corrections("Order 3, no, 4 amps please.") == "Order 4 amps please.", "number correction before 'amps'")
    check(TextCleanup.corrections("We had 5, no, 6 Americans.") == "We had 6 Americans.", "number correction before 'Americans'")
    check(TextCleanup.corrections("I need 2, I mean 3 amplifiers.") == "I need 3 amplifiers.", "number correction before 'amplifiers'")
    check(TextCleanup.corrections("At 3, no, 4 pmax.") == "At 4 pmax.", "number correction before 'pmax'")
    check(TextCleanup.corrections("version 3, no, 4.5b") == "Version 4.5b", "number correction backtracks decimal")
    check(TextCleanup.corrections("meet at 3:15, no, 4:30x") == "Meet at 4:30x", "number correction backtracks time")
    check(TextCleanup.corrections("3, no, 4 a.m.x") == "4 a.m.x", "number correction backtracks a.m.")
    check(TextCleanup.corrections("scratch that,delete that. foo") == "Foo", "consecutive clause cues after anchor")
    check(TextCleanup.tidy("go to cafe cafe\u{301}") == "Go to cafe cafe\u{301}", "decomposed accent prevents repeat collapse")
    check(TextCleanup.tidy("\u{200b}um yes\u{200b}") == "Um yes", "U+200B trimmed at ends")
    check(TextCleanup.applyCustomWords("die STRASSE hier", rules: "straße => S") == "die S hier", "full Unicode case fold ß/SS")
    check(TextCleanup.applyCustomWords("ΟΔΟΣ x", rules: "οδος => S") == "S x", "full Unicode case fold Greek final sigma")
    // Verify iterative withUTF8Views does not overflow a 512 KB background thread stack with 1,500 chunks.
    let sem = DispatchSemaphore(value: 0)
    var joinedCount = 0
    let bg = Thread {
        let parts = Array(repeating: "hello", count: 1500)
        joinedCount = TextCleanup.join(parts).split(separator: " ").count
        sem.signal()
    }
    bg.stackSize = 512 * 1024
    bg.start()
    sem.wait()
    check(joinedCount == 1500, "join handles 1,500 parts on a 512 KB thread stack without overflow: \(joinedCount)")
} catch {
    check(false, "failed to load TextCleanup parity fixtures: \(error)")
}

// MARK: Spoken corrections
func fixIs(_ input: String, _ expected: String, line: Int = #line) {
    let got = TextCleanup.corrections(input)
    check(got == expected, "corrections(\"\(input)\") = \"\(got)\", expected \"\(expected)\"", line: line)
}
fixIs("Send it to Bob, scratch that, send it to Alice.", "Send it to Alice.")
fixIs("Call Bob at noon. Scratch that. Call Alice at one.", "Call Alice at one.")
fixIs("First line. Second line, delete that. Third line.", "First line. Third line.")
fixIs("Buy milk. Strike that! Buy bread.", "Buy bread.")
fixIs("I need to scratch that itch.", "I need to scratch that itch.")
fixIs("Please delete that.", "Please delete that.")
fixIs("Scratch that.", "Scratch that.")
fixIs("Let's meet Tuesday, no, Wednesday.", "Let's meet Wednesday.")
fixIs("See you at 3, I mean 4.", "See you at 4.")
fixIs("See you at 3pm, sorry, 4pm.", "See you at 4pm.")
fixIs("Monday, no, Tuesday, no, Wednesday works.", "Wednesday works.")
fixIs("It's due in March, actually, April.", "It's due in April.")
fixIs("I have two, no, three kids.", "I have three kids.")
fixIs("Bring three, I mean 4 chairs.", "Bring 4 chairs.")
fixIs("Is it Tuesday, no?", "Is it Tuesday, no?")
fixIs("We said no, Wednesday is fine.", "We said no, Wednesday is fine.")
fixIs("This one, no, that one.", "This one, no, that one.")

// MARK: Audio preparation (synthetic 16 kHz audio)
var seed: UInt32 = 12345
func noise(_ seconds: Double, _ amp: Float = 0.0005) -> [Float] {
    (0..<Int(seconds * 16_000)).map { _ in seed = seed &* 1_664_525 &+ 1_013_904_223; return (Float(seed >> 8) / Float(1 << 24) * 2 - 1) * amp }
}
func tone(_ seconds: Double, _ amp: Float = 0.1, _ hz: Float = 300) -> [Float] {
    let base = noise(seconds)
    return base.indices.map { base[$0] + amp * sin(2 * .pi * hz * Float($0) / 16_000) }
}
func rms(_ x: ArraySlice<Float>) -> Float { (x.reduce(0) { $0 + $1 * $1 } / Float(max(1, x.count))).squareRoot() }
let click = [Float](repeating: 0.3, count: 960)   // 60 ms stop-key click
let clip = noise(1) + tone(1) + noise(1.5) + tone(1) + noise(1) + click + noise(0.2)
let energies = AudioPrep.frameEnergies(clip)
check(energies.count == clip.count / 480, "one energy per complete 30 ms frame")
let mask = AudioPrep.speechMask(energies)
check(!mask[10] && mask[50] && !mask[90] && mask[120] && !mask[160], "speech mask follows the tones")
check(AudioPrep.hasSpeech(energies) && !AudioPrep.hasSpeech(AudioPrep.frameEnergies(noise(3))), "speech vs silence")
check(!AudioPrep.hasSpeech(AudioPrep.frameEnergies(noise(1) + click + noise(1))), "a click alone is not speech")
if let r = AudioPrep.trimRange(energies, count: clip.count) {
    check(abs(r.lowerBound - Int(0.79 * 16_000)) <= 960, "trim keeps ~200 ms before speech: \(r.lowerBound)")
    check(abs(r.upperBound - Int(4.71 * 16_000)) <= 960, "trim keeps ~200 ms after speech and drops the stop click: \(r.upperBound)")
} else { check(false, "trim found speech") }
check(AudioPrep.trimRange(AudioPrep.frameEnergies(noise(2)), count: 32_000) == nil, "nothing to keep in silence")
let speechOnly = noise(0.5) + tone(1) + noise(0.5) + click + noise(0.1)
if let r = AudioPrep.trimRange(AudioPrep.frameEnergies(speechOnly), count: speechOnly.count) {
    check(r.upperBound >= Int(1.5 * 16_000) && r.upperBound < Int(1.8 * 16_000), "a click soon after speech drops too: \(r.upperBound)")
}
let gappy = tone(1) + noise(2) + tone(1)
let compacted = AudioPrep.compact(gappy[...], mask: AudioPrep.speechMask(AudioPrep.frameEnergies(gappy), hangover: 2))
check(abs(Double(compacted.count) / 16_000 - 2.42) < 0.1, "2 s pause shortened to ~0.3 s (+hangover): \(Double(compacted.count) / 16_000) s")
let shortGap = tone(1) + noise(0.5) + tone(1)
check(AudioPrep.compact(shortGap[...], mask: AudioPrep.speechMask(AudioPrep.frameEnergies(shortGap), hangover: 2)).count == shortGap.count, "short pauses stay")
let prepared = AudioPrep.prepare(clip[...], options: .init(enabled: true, trimSilence: true, normalize: false)) ?? []
check(abs(Double(prepared.count) / 16_000 - 3.0) < 0.15, "prepare trims ends and compacts the 1.5 s pause: \(Double(prepared.count) / 16_000) s")
check(AudioPrep.prepare(noise(5)[...], options: .init()) == nil, "silent chunk is skipped")
check(AudioPrep.prepare(clip[...], options: .off)?.count == clip.count, "no trimming when off")
// High-pass: removes a DC offset and keeps speech-band tones.
let offset = tone(2).map { $0 + 0.2 }
let filtered = AudioPrep.highPass(offset)
let tail = filtered[16_000...]
check(abs(tail.reduce(0, +) / Float(tail.count)) < 0.005, "DC removed")
check(rms(tail) / rms(tone(1)[...]) > 0.95, "300 Hz kept: \(rms(tail) / rms(tone(1)[...]))")
var streaming = AudioPrep.HighPass(), a = Array(offset[..<1000]), b = Array(offset[1000...])
streaming.process(&a); streaming.process(&b)
check(zip(a + b, filtered).allSatisfy { abs($0 - $1) < 1e-6 }, "streaming filter matches one-shot")
// Normalization: quiet speech up (capped at +18 dB), loud speech never cut.
func gainDB(_ x: [Float]) -> Float { 20 * log10(AudioPrep.normalizationGain(x[...], energies: AudioPrep.frameEnergies(x))) }
check(abs(gainDB(tone(1, 0.015)) - 16.5) < 0.2, "quiet mic raised to −23 dBFS: \(gainDB(tone(1, 0.015)))")
check(AudioPrep.maxGainDB == 18 && gainDB(tone(1, 0.005)) == 0, "near-silent audio is not boosted")
check(abs(gainDB(tone(1, 0.05)) - 6) < 0.3, "−29 dBFS speech raised ~6 dB: \(gainDB(tone(1, 0.05)))")
check(gainDB(tone(1, 0.5)) == 0, "loud speech is never attenuated")
check(AudioPrep.normalize(tone(1, 0.9)).allSatisfy { abs($0) <= 0.99 }, "never clips")
let leveled = AudioPrep.normalize(noise(1) + tone(1, 0.02))
check(abs(20 * log10(rms(leveled[16_000...])) - (-23)) < 0.5, "speech RMS lands at −23 dBFS: \(20 * log10(rms(leveled[16_000...])))")
// Pause-aligned chunking.
let talk = tone(14) + noise(0.6) + tone(6)
let talkE = AudioPrep.frameEnergies(talk)
if let cut = AudioPrep.planCut(talkE, minSeconds: 12, maxSeconds: 30) {
    check(abs(Double(cut) / 16_000 - 14.3) < 0.1 && cut % 480 == 0, "cut in the middle of the pause: \(Double(cut) / 16_000) s")
} else { check(false, "pause found") }
check(AudioPrep.planCut(Array(talkE.prefix(333)), minSeconds: 12, maxSeconds: 30) == nil, "waits for 12 s of audio")
check(AudioPrep.planCut(AudioPrep.frameEnergies(tone(20)), minSeconds: 12, maxSeconds: 30) == nil, "no pause yet under 30 s: wait")
if let cut = AudioPrep.planCut(AudioPrep.frameEnergies(tone(31)), minSeconds: 12, maxSeconds: 30) {
    check(cut >= 12 * 16_000 && cut <= 30 * 16_000, "forced cut inside the band without a pause: \(cut)")
} else { check(false, "forced cut at 30 s") }
check(AudioPrep.planCut(AudioPrep.frameEnergies(noise(13)), minSeconds: 12, maxSeconds: 30) != nil, "silence is cut right away")
check(AudioPrep.endsInPause(AudioPrep.frameEnergies(tone(2) + noise(0.5))) && !AudioPrep.endsInPause(AudioPrep.frameEnergies(noise(0.5) + tone(2))), "pause at the end")
check(AudioPrep.peakLevel([]) == 0 && AudioPrep.peakLevel([0.5, 0.5, 0.5]) > 0.49, "peakLevel handles empty and partial frames")
check(abs(AudioPrep.peakLevel(clip) - (energies.max() ?? 0)) < 1e-5, "peakLevel matches max frame energy")

// AudioCollector resampling fidelity across non-power-of-two tap sizes (regression check for input buffer aliasing).
do {
    for rate in [16_000.0, 48_000.0] {
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
        // Reference: feed the 443.7 Hz sine wave in 1024-frame buffers (and verify exact truth at 16 kHz).
        func collect(tapFrames: Int) -> [Float] {
            let col = AudioCollector(input: fmt, highPass: false)!
            var n = 0
            let total = Int(rate * 2.0)
            while n < total {
                let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(tapFrames))!
                buf.frameLength = AVAudioFrameCount(tapFrames)
                let dst = buf.floatChannelData![0]
                for i in 0..<tapFrames {
                    dst[i] = 0.3 * Float(sin(2.0 * Double.pi * 443.7 * Double(n + i) / rate))
                }
                col.append(buf)
                n += tapFrames
            }
            return col.slice(0..<col.count)
        }
        let ref = collect(tapFrames: 1024)
        for tap in [4410, 4800, 6000] {
            let got = collect(tapFrames: tap)
            let n = min(ref.count, got.count)
            check(n >= 31_000, "AudioCollector(\(Int(rate)) Hz, tap \(tap)) captured expected samples: \(n)")
            if rate == 16_000.0 {
                var maxErr: Float = 0
                for i in 0..<n {
                    let truth = 0.3 * Float(sin(2.0 * Double.pi * 443.7 * Double(i) / 16_000.0))
                    maxErr = max(maxErr, abs(got[i] - truth))
                }
                check(maxErr < 1e-4, "AudioCollector 16 kHz tap \(tap) matches exact sine (maxErr=\(maxErr))")
            } else {
                // Skip initial 128-sample resampler warmup; every subsequent sample must match reference within 1e-3.
                var bad = 0
                for i in 128..<n where abs(got[i] - ref[i]) > 1e-3 { bad += 1 }
                check(bad == 0, "AudioCollector 48 kHz tap \(tap) matches reference without corruption (bad=\(bad)/\(n - 128))")
            }
        }
    }
}

// Parity fixtures captured against the original Swift AudioPrep across 20 synthetic clips.
do {
    var pSeed: UInt32 = 12345
    func pNoise(_ seconds: Double, _ amp: Float = 0.0005) -> [Float] {
        (0..<Int(seconds * 16_000)).map { _ in
            pSeed = pSeed &* 1_664_525 &+ 1_013_904_223
            return (Float(pSeed >> 8) / Float(1 << 24) * 2 - 1) * amp
        }
    }
    func pTone(_ seconds: Double, _ amp: Float = 0.1, _ hz: Float = 300) -> [Float] {
        let base = pNoise(seconds)
        return base.indices.map { base[$0] + amp * sin(2 * .pi * hz * Float($0) / 16_000) }
    }
    let pClick = [Float](repeating: 0.3, count: 960)
    let parityClips: [(String, [Float])] = [
        ("empty", []),
        ("subframe", [0.1, -0.1, 0.2]),
        ("silence_3s", pNoise(3)),
        ("click_only", pNoise(1) + pClick + pNoise(1)),
        ("clip_full", pNoise(1) + pTone(1) + pNoise(1.5) + pTone(1) + pNoise(1) + pClick + pNoise(0.2)),
        ("speech_click_soon", pNoise(0.5) + pTone(1) + pNoise(0.5) + pClick + pNoise(0.1)),
        ("gappy", pTone(1) + pNoise(2) + pTone(1)),
        ("short_gap", pTone(1) + pNoise(0.5) + pTone(1)),
        ("dc_offset", pTone(2).map { $0 + 0.2 }),
        ("quiet_0015", pTone(1, 0.015)),
        ("near_silent_0005", pTone(1, 0.005)),
        ("quiet_005", pTone(1, 0.05)),
        ("loud_05", pTone(1, 0.5)),
        ("clip_09", pTone(1, 0.9)),
        ("leveled_combo", pNoise(1) + pTone(1, 0.02)),
        ("talk_pause_14s", pTone(14) + pNoise(0.6) + pTone(6)),
        ("talk_nopause_31s", pTone(31)),
        ("silence_13s", pNoise(13)),
        ("end_pause", pTone(2) + pNoise(0.5)),
        ("end_speech", pNoise(0.5) + pTone(2)),
    ]
    let data = try Data(contentsOf: URL(fileURLWithPath: "Tests/Fixtures/audio_prep_parity.json"))
    let rows = try JSONSerialization.jsonObject(with: data) as! [[String: Any]]
    check(rows.count == parityClips.count, "audio parity fixture count")
    for (row, (name, clip)) in zip(rows, parityClips) {
        check(row["name"] as? String == name, "audio parity name \(name)")
        let e = AudioPrep.frameEnergies(clip)
        check(e.count == (row["frames"] as! Int), "audio parity frames \(name)")
        check(AudioPrep.hasSpeech(e) == (row["hasSpeech"] as! Bool), "audio parity hasSpeech \(name)")
        let th = AudioPrep.speechThreshold(e)
        if let expTh = row["threshold"] as? Double {
            check(th != nil && abs(Double(th!) - expTh) < 1e-5, "audio parity threshold \(name)")
        } else {
            check(th == nil, "audio parity threshold nil \(name)")
        }
        let tr = AudioPrep.trimRange(e, count: clip.count)
        if let lo = row["trimLower"] as? Int, let hi = row["trimUpper"] as? Int {
            check(tr == lo..<hi, "audio parity trim \(name)")
        } else {
            check(tr == nil, "audio parity trim nil \(name)")
        }
        let cut = AudioPrep.planCut(e, minSeconds: 12, maxSeconds: 30)
        if let expCut = row["planCut"] as? Int {
            check(cut == expCut, "audio parity planCut \(name)")
        } else {
            check(cut == nil, "audio parity planCut nil \(name)")
        }
        check(AudioPrep.endsInPause(e) == (row["endsInPause"] as! Bool), "audio parity endsInPause \(name)")
        let g = AudioPrep.normalizationGain(clip[...], energies: e)
        check(abs(Double(g) - (row["gain"] as! Double)) < 1e-4, "audio parity gain \(name)")
        let p = AudioPrep.prepare(clip[...], energies: e, options: AudioPrep.Options())
        if let expLen = row["preparedCount"] as? Int {
            check(p?.count == expLen, "audio parity preparedCount \(name)")
        } else {
            check(p == nil, "audio parity prepared nil \(name)")
        }
    }
} catch {
    check(false, "failed to load AudioPrep parity fixtures: \(error)")
}

// MARK: Clarify checks
let spoken = "so I think we should we should move the meeting to Thursday because Sarah is out"
check(ClarifyGuard.accept("I think we should move the meeting to Thursday because Sarah is out.", for: spoken) != nil, "clean rewrite accepted")
check(ClarifyGuard.accept("<dictation>I think we should move the meeting to Thursday because Sarah is out.</dictation>", for: spoken) == "I think we should move the meeting to Thursday because Sarah is out.", "echoed tags stripped")
check(ClarifyGuard.accept("Sure! I think we should move the meeting to Thursday because Sarah is out.", for: spoken) == nil, "assistant preamble rejected")
check(ClarifyGuard.accept("I think we should move the meeting to Thursday because she is out.", for: spoken) == nil, "dropped name rejected")
check(ClarifyGuard.accept("Send three copies by five today.", for: "send 3 copies by 5 today") == nil, "numbers spelled out rejected")
check(ClarifyGuard.accept("Send 3 copies by 6 today.", for: "send 3 copies by 5 today") == nil, "changed number rejected")
check(ClarifyGuard.accept("Send 3 copies by 5 today.", for: "send 3 copies by 5 today") != nil, "same numbers accepted")
check(ClarifyGuard.accept("The team needs a new plan for the quarter ahead.", for: "we we talked about the budget and the hiring for next year") == nil, "different text rejected (similarity)")
check(ClarifyGuard.accept("", for: spoken) == nil, "empty rewrite rejected")
check(ClarifyGuard.accept("Sure, I can help.", for: "sure I can help") != nil, "an input that starts with sure may keep it")
let twoSentences = "Here is a longer note about the quarterly plan. We need to hire two engineers and one designer before March."
check(ClarifyGuard.accept("We need to hire two engineers and one designer before March.", for: twoSentences) == nil, "dropped sentence rejected: \(ClarifyGuard.verdict("We need to hire two engineers and one designer before March.", for: twoSentences).reason)")
check(ClarifyGuard.accept("Here is a longer note about the quarterly plan. We need to hire two engineers and a designer before March.", for: twoSentences) != nil, "small edits accepted")
check(ClarifyGuard.kept(["a", "b", "c", "d"], in: ["a", "c", "d"]) == [true, false, true, true], "kept flags")
check(ClarifyGuard.similarity("a b c", "a b c") == 1 && ClarifyGuard.similarity("a b", "c d") == 0, "similarity bounds")
check(ClarifyGuard.digits("1,000 and 5") == ["1000", "5"], "digit runs normalized")
check(ClarifyGuard.digits("٣ is 3 and ٤٥ and １２") == ["3", "٣", "٤٥", "１２"], "Unicode decimal digits extracted")
check(ClarifyGuard.accept("We need ４ of them now", for: "We need ５ of them now") == nil, "fullwidth digit change rejected")
check(ClarifyGuard.accept("we need ٤ of them now", for: "we need ٥ of them now") == nil, "Arabic-Indic digit change rejected")
check(ClarifyGuard.names("Then Sarah called. Bob said I'm here with Acme's team.") == ["Sarah", "Acme"], "names: \(ClarifyGuard.names("Then Sarah called. Bob said I'm here with Acme's team."))")
let longText = (1...12).map { "This is sentence number \($0) of the test text." }.joined(separator: " ")
let pieces = ClarifyGuard.pieces(longText)
check(pieces.allSatisfy { (20...45).contains(ClarifyGuard.words($0).count) }, "pieces of 25–40 words: \(pieces.map { ClarifyGuard.words($0).count })")
check(pieces.joined(separator: " ") == longText, "pieces keep every word in order")
check(ClarifyGuard.pieces("Short text here.") == ["Short text here."], "short text is one piece")
let runOn = Array(repeating: "word", count: 90).joined(separator: " ")
check(ClarifyGuard.pieces(runOn).allSatisfy { ClarifyGuard.words($0).count <= 40 }, "run-on sentence split")

// MARK: Warm audio pool and engine retirement (issue #52)
func runWarmAudioPoolTests() {
    final class FakeEngine: RetirableEngine {
        private let onEvent: (String) -> Void
        init(_ onEvent: @escaping (String) -> Void) { self.onEvent = onEvent }
        func stop() { onEvent("stop") }
        func reset() { onEvent("reset") }
        deinit { onEvent("deinit") }
    }

    final class FakeScheduler {
        var delays: [TimeInterval] = []
        private var pending: [() -> Void] = []
        func schedule(onSchedule: (() -> Void)? = nil) -> EngineRetirer.Schedule {
            { [weak self] delay, release in
                onSchedule?()
                self?.delays.append(delay)
                self?.pending.append(release)
            }
        }
        func releaseAll() {
            let releases = pending
            pending.removeAll()
            releases.forEach { $0() }
        }
    }

    // Guard the 2 s default grace period so nobody shortens it silently.
    check(EngineRetirer.defaultGrace == 2, "default engine retirement grace is 2 s")

    // retire() stops and resets before scheduling once with default grace, holds the engine alive during grace, and frees it after release.
    do {
        var log: [String] = []
        let sched = FakeScheduler()
        let retirer = EngineRetirer(schedule: sched.schedule { log.append("schedule") })
        weak var weakEngine: FakeEngine?
        ({
            let engine = FakeEngine { log.append($0) }
            weakEngine = engine
            retirer.retire(engine)
        })()
        check(log == ["stop", "reset", "schedule"], "retire stops and resets before scheduling: \(log)")
        check(sched.delays == [2], "retire schedules once with default 2 s grace: \(sched.delays)")
        check(weakEngine != nil, "retired engine stays alive until release runs")
        sched.releaseAll()
        check(weakEngine == nil && log == ["stop", "reset", "schedule", "deinit"], "retired engine is freed after release runs: \(log)")
    }

    // Custom grace period is forwarded to the scheduler.
    do {
        let sched = FakeScheduler()
        let retirer = EngineRetirer(grace: 5, schedule: sched.schedule())
        weak var weakEngine: FakeEngine?
        ({
            let engine = FakeEngine { _ in }
            weakEngine = engine
            retirer.retire(engine)
        })()
        check(sched.delays == [5] && weakEngine != nil, "retire forwards configured grace and holds engine")
        sched.releaseAll()
        check(weakEngine == nil, "engine with custom grace is freed after release")
    }

    // clear() retires the pooled engine: stopped, reset, kept alive during grace, freed after release.
    do {
        var log: [String] = []
        let sched = FakeScheduler()
        let pool = WarmAudioPool<FakeEngine>(retirer: EngineRetirer(schedule: sched.schedule { log.append("schedule") }))
        weak var weakEngine: FakeEngine?
        let id: ObjectIdentifier = {
            let engine = FakeEngine { log.append($0) }
            weakEngine = engine
            pool.store(engine, voiceIsolation: false)
            return ObjectIdentifier(engine)
        }()
        check(log.isEmpty && sched.delays.isEmpty && pool.owns(id), "store holds engine without retiring")
        pool.clear()
        check(log == ["stop", "reset", "schedule"], "clear stops and resets before scheduling: \(log)")
        check(sched.delays == [2], "clear schedules one 2 s retirement: \(sched.delays)")
        check(weakEngine != nil && !pool.owns(id) && !pool.hasMatching(voiceIsolation: false), "clear empties pool while engine stays alive during grace")
        sched.releaseAll()
        check(weakEngine == nil && log == ["stop", "reset", "schedule", "deinit"], "clear frees engine after grace release: \(log)")
    }

    // take() with mismatched voice isolation returns nil and retires the dropped engine (both directions).
    for (storedFlag, requestedFlag) in [(false, true), (true, false)] {
        var log: [String] = []
        let sched = FakeScheduler()
        let pool = WarmAudioPool<FakeEngine>(retirer: EngineRetirer(schedule: sched.schedule { log.append("schedule") }))
        weak var weakEngine: FakeEngine?
        let id: ObjectIdentifier = {
            let engine = FakeEngine { log.append($0) }
            weakEngine = engine
            pool.store(engine, voiceIsolation: storedFlag)
            return ObjectIdentifier(engine)
        }()
        let taken = pool.take(voiceIsolation: requestedFlag)
        check(taken == nil, "take with mismatched voiceIsolation (\(storedFlag) vs \(requestedFlag)) returns nil")
        check(log == ["stop", "reset", "schedule"] && sched.delays == [2], "mismatched take retires dropped engine: \(log)")
        check(weakEngine != nil && !pool.owns(id), "mismatched take empties pool and keeps engine alive during grace")
        sched.releaseAll()
        check(weakEngine == nil && log == ["stop", "reset", "schedule", "deinit"], "mismatched take frees engine after grace release")
    }

    // store() over a different engine retires the replaced engine and leaves the new engine untouched.
    do {
        var logA: [String] = [], logB: [String] = []
        let sched = FakeScheduler()
        let pool = WarmAudioPool<FakeEngine>(retirer: EngineRetirer(schedule: sched.schedule { logA.append("schedule") }))
        weak var weakA: FakeEngine?
        weak var weakB: FakeEngine?
        let idA: ObjectIdentifier = {
            let engineA = FakeEngine { logA.append($0) }
            weakA = engineA
            pool.store(engineA, voiceIsolation: false)
            return ObjectIdentifier(engineA)
        }()
        let idB: ObjectIdentifier = {
            let engineB = FakeEngine { logB.append($0) }
            weakB = engineB
            pool.store(engineB, voiceIsolation: false)
            return ObjectIdentifier(engineB)
        }()
        check(logA == ["stop", "reset", "schedule"] && sched.delays == [2], "storing a new engine retires the old one: \(logA)")
        check(weakA != nil, "replaced engine stays alive during grace")
        check(logB.isEmpty && weakB != nil && !pool.owns(idA) && pool.owns(idB), "new engine is stored untouched")
        sched.releaseAll()
        check(weakA == nil && logA == ["stop", "reset", "schedule", "deinit"], "replaced engine is freed after release")
        check(weakB != nil && logB.isEmpty && pool.owns(idB), "new engine survives old engine release")
    }

    // Pool deinit retires any stored engine (e.g. when abandonAudioQueue replaces the pool).
    do {
        var log: [String] = []
        let sched = FakeScheduler()
        weak var weakEngine: FakeEngine?
        var pool: WarmAudioPool<FakeEngine>? = WarmAudioPool(retirer: EngineRetirer(schedule: sched.schedule { log.append("schedule") }))
        ({
            let engine = FakeEngine { log.append($0) }
            weakEngine = engine
            pool?.store(engine, voiceIsolation: false)
        })()
        pool = nil
        check(log == ["stop", "reset", "schedule"] && sched.delays == [2], "pool deinit retires its engine: \(log)")
        check(weakEngine != nil, "engine from deallocated pool stays alive during grace")
        sched.releaseAll()
        check(weakEngine == nil && log == ["stop", "reset", "schedule", "deinit"], "engine from deallocated pool is freed after release")
    }

    // take() with a matching flag hands the engine out without stopping or retiring it and empties the pool.
    do {
        var log: [String] = []
        let sched = FakeScheduler()
        let pool = WarmAudioPool<FakeEngine>(retirer: EngineRetirer(schedule: sched.schedule { log.append("schedule") }))
        let id: ObjectIdentifier = {
            let engine = FakeEngine { log.append($0) }
            pool.store(engine, voiceIsolation: true)
            return ObjectIdentifier(engine)
        }()
        let taken = pool.take(voiceIsolation: true)
        check(taken != nil && ObjectIdentifier(taken!) == id, "matching take returns the stored engine")
        check(log.isEmpty && sched.delays.isEmpty, "matching take neither stops nor retires the engine")
        check(!pool.owns(id) && !pool.hasMatching(voiceIsolation: true) && pool.take(voiceIsolation: true) == nil, "matching take empties the pool")
    }

    // Storing the same engine again does not retire or stop it, and updates the stored flag.
    do {
        var log: [String] = []
        let sched = FakeScheduler()
        let pool = WarmAudioPool<FakeEngine>(retirer: EngineRetirer(schedule: sched.schedule { log.append("schedule") }))
        let engine = FakeEngine { log.append($0) }
        pool.store(engine, voiceIsolation: false)
        pool.store(engine, voiceIsolation: false)
        pool.store(engine, voiceIsolation: true)
        check(log.isEmpty && sched.delays.isEmpty, "re-storing the same engine does not stop or retire it")
        check(pool.owns(ObjectIdentifier(engine)) && pool.hasMatching(voiceIsolation: true) && !pool.hasMatching(voiceIsolation: false), "re-storing updates voiceIsolation flag")
    }

    // clear() on an empty pool schedules nothing; clearing twice retires once.
    do {
        var log: [String] = []
        let sched = FakeScheduler()
        let pool = WarmAudioPool<FakeEngine>(retirer: EngineRetirer(schedule: sched.schedule { log.append("schedule") }))
        pool.clear()
        check(sched.delays.isEmpty, "clear on empty pool schedules nothing")
        weak var weakEngine: FakeEngine?
        ({
            let engine = FakeEngine { log.append($0) }
            weakEngine = engine
            pool.store(engine, voiceIsolation: false)
        })()
        pool.clear()
        pool.clear()
        check(log == ["stop", "reset", "schedule"] && sched.delays == [2], "clearing twice retires only once: \(log)")
        check(weakEngine != nil, "engine stays alive after double clear until release")
        sched.releaseAll()
        check(weakEngine == nil && log == ["stop", "reset", "schedule", "deinit"], "engine freed after single release")
    }

    // owns() matches only the stored engine's identifier, turns false after take/clear, and safely rejects freed identifiers.
    do {
        let sched = FakeScheduler()
        let pool = WarmAudioPool<FakeEngine>(retirer: EngineRetirer(schedule: sched.schedule()))
        let liveEngine = FakeEngine { _ in }
        let otherLive = FakeEngine { _ in }
        let liveID = ObjectIdentifier(liveEngine)
        let otherID = ObjectIdentifier(otherLive)
        // Allocate liveEngine before freeing deadEngine so malloc cannot reuse deadEngine's address for liveEngine.
        weak var weakDead: FakeEngine?
        var deadFreed = false
        let deadID: ObjectIdentifier = {
            let dead = FakeEngine { if $0 == "deinit" { deadFreed = true } }
            weakDead = dead
            return ObjectIdentifier(dead)
        }()
        check(weakDead == nil && deadFreed, "dead engine was freed before owns() check")
        check(!pool.owns(liveID) && !pool.owns(deadID), "empty pool owns neither live nor freed identifier")

        pool.store(liveEngine, voiceIsolation: false)
        check(pool.owns(liveID), "owns() is true for stored engine")
        check(!pool.owns(otherID), "owns() is false for another live engine")
        check(!pool.owns(deadID), "owns() safely returns false for an already-freed engine identifier")
        check(!pool.hasMatching(voiceIsolation: true) && pool.owns(liveID) && sched.delays.isEmpty, "hasMatching() mismatch does not retire or clear")

        _ = pool.take(voiceIsolation: false)
        check(!pool.owns(liveID), "owns() is false after take()")

        pool.store(liveEngine, voiceIsolation: false)
        pool.clear()
        check(!pool.owns(liveID), "owns() is false after clear()")
        sched.releaseAll()
    }
}
runWarmAudioPoolTests()
// Parity fixtures captured against the original Swift ClarifyGuard.
do {
    let data = try Data(contentsOf: URL(fileURLWithPath: "Tests/Fixtures/clarify_guard_parity.json"))
    let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    for item in json["pieces"] as! [[String: Any]] {
        let input = item["in"] as! String
        check(ClarifyGuard.pieces(input) == (item["pieces"] as! [String]), "parity clarify pieces")
        check(ClarifyGuard.digits(input) == (item["digits"] as! [String]), "parity clarify digits")
        check(ClarifyGuard.names(input).sorted() == (item["names"] as! [String]), "parity clarify names")
    }
    for item in json["verdicts"] as! [[String: Any]] {
        let reply = item["reply"] as! String
        let input = item["input"] as! String
        let expText = item["text"] as? String
        let expReason = item["reason"] as! String
        let got = ClarifyGuard.verdict(reply, for: input)
        check(got.text == expText && got.reason == expReason, "parity clarify verdict(\(reply.prefix(20))): got \(got) expected (\(String(describing: expText)), \(expReason))")
    }
} catch {
    check(false, "failed to load ClarifyGuard parity fixtures: \(error)")
}

// Crash recovery: text left by an earlier run survives anything a new dictation does.
Draft.folder = FileManager.default.temporaryDirectory.appendingPathComponent("sayso-draft-tests-\(UUID().uuidString)")
Draft.keepInterrupted(); check(Draft.recoverable() == nil, "nothing to recover on a clean launch")
Draft.save("lost in a crash"); Draft.keepInterrupted()
check(Draft.recoverable() == "lost in a crash" && !FileManager.default.fileExists(atPath: Draft.url.path), "launch moves the draft aside")
Draft.clear(); check(Draft.recoverable() == "lost in a crash", "cancelling a new dictation keeps the recovered text")
Draft.save("new dictation"); check(Draft.recoverable() == "lost in a crash", "a new dictation does not overwrite it")
Draft.keepInterrupted(); check(Draft.recoverable() == "lost in a crash\n\nnew dictation", "a second crash keeps both")
check((try? FileManager.default.attributesOfItem(atPath: Draft.recoveredURL.path)[.posixPermissions] as? Int) == 0o600, "owner-only")
let orphanTmp = Draft.folder.appendingPathComponent(".sayso-draft-12345-0.tmp")
try? Data("orphan".utf8).write(to: orphanTmp)
Draft.keepInterrupted()
check(!FileManager.default.fileExists(atPath: orphanTmp.path), "launch cleans leftover draft temp files")
Draft.clearRecoverable(); check(Draft.recoverable() == nil, "recovering removes it")
try? FileManager.default.removeItem(at: Draft.folder)

if failures > 0 { print("\(failures) checks failed"); exit(1) }
print("Tests: all checks passed")
