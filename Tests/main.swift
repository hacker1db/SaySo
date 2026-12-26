// Assert-based self-check for the tap gesture (top-level code, so it must be main.swift). Run scripts/test.sh.
import Foundation

func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !condition() { print("FAIL line \(line): \(message)"); exit(1) }
}

var g = TapGesture()
// Double-tap starts immediately on the second key-down; releasing that second tap keeps listening.
check(g.triggerDown(at: 0.00, keyCode: 54) == .none, "first press only starts a tap")
check(g.triggerUp(at: 0.10, active: false) == .none, "first tap only arms")
check(g.triggerDown(at: 0.30, keyCode: 54) == .start, "second quick press starts immediately on key-down")
check(g.triggerUp(at: 0.38, active: true) == .none, "releasing the tap that started double-tap does not stop")
// While listening, one tap stops.
check(g.triggerDown(at: 5.00, keyCode: 54, active: true) == .none, "press while listening waits for release")
check(g.triggerUp(at: 5.10, active: true) == .stop, "single tap stops while listening")

// Hold-to-talk (0.35 s, matching maxTap so there is no dead zone).
var h = TapGesture()
h.triggerDown(at: 0, keyCode: 54); check(h.holdCheck(at: 0.35, active: false) == .start, "holding alone starts at 0.35 s")
check(h.triggerUp(at: 2.0, active: true) == .stop, "releasing a hold finishes")
h = TapGesture()
h.triggerDown(at: 0, keyCode: 54); _ = h.holdCheck(at: 0.35, active: false)
check(h.otherInput() == .cancel, "⌘+key during hold cancels")
check(h.triggerUp(at: 0.8, active: false) == .none, "release after cancelled hold does nothing")
h = TapGesture()
h.triggerDown(at: 0, keyCode: 54); h.otherInput(); check(h.holdCheck(at: 0.35, active: false) == .none, "⌘C held is not hold-to-talk")
h = TapGesture()
h.triggerDown(at: 0, keyCode: 54); check(h.holdCheck(at: 0.35, active: true) == .none, "hold while listening does nothing")
h = TapGesture()
h.triggerDown(at: 0, keyCode: 54); check(h.holdCheck(at: 0.2, active: false) == .none, "short press is not a hold")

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
check(TapGesture().holdDelay == 0.35 && TapGesture().maxTap == 0.35 && TapGesture().maxGap == 0.45, "gesture timing defaults")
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

print("ShortcutTests: all checks passed")

check(DictationStatistics.savedSeconds(words: 0, seconds: 0) == 0, "empty stats")
check(DictationStatistics.savedSeconds(words: 120, seconds: 60) == 120, "savings versus 40 wpm")
check(DictationStatistics.savedSeconds(words: 40, seconds: 120) == 0, "no negative savings")
