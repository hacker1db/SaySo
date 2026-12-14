// Assert-based self-check for the tap gesture (top-level code, so it must be main.swift). Run scripts/test.sh.
import Foundation

func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !condition() { print("FAIL line \(line): \(message)"); exit(1) }
}

var g = TapGesture()
// Double-tap starts.
g.triggerDown(at: 0.00); check(g.triggerUp(at: 0.10, active: false) == .none, "first tap only arms")
g.triggerDown(at: 0.30); check(g.triggerUp(at: 0.38, active: false) == .start, "second quick tap starts")
// While listening, one tap stops.
g.triggerDown(at: 5.00); check(g.triggerUp(at: 5.10, active: true) == .stop, "single tap stops while listening")

// Slow second tap does not start.
var h = TapGesture()
h.triggerDown(at: 0); check(h.holdCheck(at: 0.5, active: false) == .start, "holding alone starts")
check(h.triggerUp(at: 2.0, active: true) == .stop, "releasing a hold finishes")
h = TapGesture()
h.triggerDown(at: 0); _ = h.holdCheck(at: 0.5, active: false)
check(h.otherInput() == .cancel, "⌘+key during hold cancels")
check(h.triggerUp(at: 0.8, active: false) == .none, "release after cancelled hold does nothing")
h = TapGesture()
h.triggerDown(at: 0); h.otherInput(); check(h.holdCheck(at: 0.5, active: false) == .none, "⌘C held is not hold-to-talk")
h = TapGesture()
h.triggerDown(at: 0); check(h.holdCheck(at: 0.5, active: true) == .none, "hold while listening does nothing")
h = TapGesture()
h.triggerDown(at: 0); check(h.holdCheck(at: 0.2, active: false) == .none, "short press is not a hold")

g = TapGesture()
g.triggerDown(at: 0); _ = g.triggerUp(at: 0.1, active: false)
g.triggerDown(at: 1.0); check(g.triggerUp(at: 1.1, active: false) == .none, "gap too long")

// A held key is not a tap.
g = TapGesture()
g.triggerDown(at: 0); _ = g.triggerUp(at: 0.1, active: false)
g.triggerDown(at: 0.3); check(g.triggerUp(at: 1.2, active: false) == .none, "held press is not a tap")

// ⌘C between taps: the shortcut spoils the press and voids the pending tap.
g = TapGesture()
g.triggerDown(at: 0); _ = g.triggerUp(at: 0.1, active: false)
g.triggerDown(at: 0.2); g.otherInput(); check(g.triggerUp(at: 0.3, active: false) == .none, "⌘C does not start")
g.triggerDown(at: 0.4); check(g.triggerUp(at: 0.45, active: false) == .none, "pending tap was voided by ⌘C")

// ⌘V while listening does not stop dictation.
g = TapGesture()
g.triggerDown(at: 0); g.otherInput(); check(g.triggerUp(at: 0.1, active: true) == .none, "shortcut while listening keeps going")

// Both ⌘ keys overlapping (hold left ⌘, ⌘C, tap right ⌘): never a clean tap, spoil survives.
g = TapGesture()
g.triggerDown(at: 0); g.otherInput(); g.triggerDown(at: 0.1)
check(g.triggerUp(at: 0.15, active: true) == .none, "overlapping command keys do not stop")
g = TapGesture()
g.triggerDown(at: 0); g.triggerDown(at: 0.05)
check(g.triggerUp(at: 0.1, active: true) == .none, "two keys down at once is not a tap")

// ⌘-click: the click (reported as other input) spoils the press.
g = TapGesture()
g.triggerDown(at: 0); g.otherInput(); check(g.triggerUp(at: 0.2, active: true) == .none, "⌘-click does not stop")

check(ShortcutTrigger.deviceMask(forKeyCode: 54) == 0x10 && ShortcutTrigger.deviceMask(forKeyCode: 55) == 0x08, "device masks")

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
check(FoundryConfig.errorReason(status: 403, body: Data(), streaming: true).contains("Azure AI User"), "403 streaming explains Azure AI User role")
print("ShortcutTests: all checks passed")

check(DictationStatistics.savedSeconds(words: 0, seconds: 0) == 0, "empty stats")
check(DictationStatistics.savedSeconds(words: 120, seconds: 60) == 120, "savings versus 40 wpm")
check(DictationStatistics.savedSeconds(words: 40, seconds: 120) == 0, "no negative savings")
