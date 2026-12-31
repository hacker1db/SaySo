import Foundation

// Reproducible benchmark for SaySo's app-owned processing path (excluding speech recognition and FoundationModels).
// Run via scripts/bench.sh. Supports `--cold` (measures first-call latency in a fresh process) and `--iters N`.

private var blackhole: Int = 0

@inline(never)
private func consume(_ x: Int) { blackhole &+= x }

@inline(never)
private func consume(_ s: String) { blackhole &+= s.utf8.count }

@inline(never)
private func consume(_ a: [Float]) { blackhole &+= a.count &+ Int((a.first ?? 0) * 1000) }

private func nowNs() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

private func makeAudio(seconds: Double) -> [Float] {
    var seed: UInt32 = 0x1234_5678
    func rand() -> Float {
        seed = seed &* 1_664_525 &+ 1_013_904_223
        return (Float(seed >> 8) / Float(1 << 24) * 2 - 1)
    }
    let total = Int(seconds * 16_000)
    var samples = [Float](repeating: 0, count: total)
    // Realistic speech pattern: 0.4s lead silence, alternating 1.6s speech and pauses (some > 800ms),
    // trailing 0.3s silence + 60ms stop-key click + 0.1s silence, plus 0.05 DC offset.
    let tailStart = max(0, total - Int(0.55 * 16_000))
    let clickStart = max(0, total - Int(0.20 * 16_000))
    let clickEnd = min(total, clickStart + 960)
    for i in 0..<total {
        let t = Double(i) / 16_000.0
        var v = rand() * 0.0005 + 0.05 // noise floor + DC offset
        if i >= Int(0.4 * 16_000) && i < tailStart {
            let cycle = t.truncatingRemainder(dividingBy: 3.0)
            if cycle < 1.8 {
                // Quiet speech (~-29 dBFS) so normalization actually computes & applies gain.
                v += 0.045 * sin(2 * .pi * 280 * Float(t)) + 0.02 * sin(2 * .pi * 560 * Float(t))
            }
        } else if i >= clickStart && i < clickEnd {
            v += 0.25
        }
        samples[i] = v
    }
    return samples
}

private let customRulesText = """
# Common custom words
say so => SaySo
k8s => Kubernetes
gRPC => gRPC
c i => CI
open a i => OpenAI
"""

struct BenchCase {
    let label: String
    let seconds: Double
    let rawChunks: [String]
    let clarifyReplies: [String]
}

private func makeCases() -> [BenchCase] {
    let c4 = [
        "um so I think uh we should use say so on Tuesday, no, Wednesday at 3, I mean 4 pm."
    ]
    let c77 = [
        "Um, so I want I want to check the the k8s cluster before we ship say so, uh, on Tuesday, no, Wednesday, e.g. the 5 mm cable and Dr. Smith's notes."
    ]
    let c15 = [
        "So, um, let me think. We had had a meeting with Sarah about say so and k8s, uh, send it to Bob, scratch that, send it to Alice by 3pm, sorry, 4pm. I think — uh — the the rollout in March, actually, April looks good, you know, and c i is green."
    ]
    let c39 = [
        "Um, first of all, we talked with Sarah and Dr. Smith about moving say so and the k8s pipeline to the new cluster. We went, uh, through the the metrics from 1,000 runs and saw a 5 mm variance on the sensor. Send the summary to Bob, scratch that, send the summary to Alice on Monday, no, Tuesday, no, Wednesday morning at 9, I mean 10 am.",
        "And then, uh, we also checked open a i compatibility and c i build times. It was very very fast after the the change, hmm, so I think I think we can ship say so in March, actually, April. Please keep the 250 test cases green before we tag the release."
    ]

    func mockReply(for cleaned: String) -> String {
        // Slightly polished reply preserving names, digits, and high similarity for ClarifyGuard.
        cleaned.replacingOccurrences(of: " ,", with: ",")
    }

    return [
        BenchCase(label: "4.0 s", seconds: 4.0, rawChunks: c4, clarifyReplies: c4.map(mockReply)),
        BenchCase(label: "7.7 s", seconds: 7.7, rawChunks: c77, clarifyReplies: c77.map(mockReply)),
        BenchCase(label: "15.0 s", seconds: 15.0, rawChunks: c15, clarifyReplies: c15.map(mockReply)),
        BenchCase(label: "39.0 s", seconds: 39.0, rawChunks: c39, clarifyReplies: c39.map(mockReply)),
    ]
}

struct Stats {
    let medianMs: Double
    let p95Ms: Double
}

private func summarize(_ nsSamples: [UInt64]) -> Stats {
    let sorted = nsSamples.sorted()
    let n = sorted.count
    let med: Double
    if n % 2 == 1 {
        med = Double(sorted[n / 2]) / 1e6
    } else {
        med = Double(sorted[n / 2 - 1] + sorted[n / 2]) / 2e6
    }
    let p95Idx = min(n - 1, Int(Double(n - 1) * 0.95))
    let p95 = Double(sorted[p95Idx]) / 1e6
    return Stats(medianMs: med, p95Ms: p95)
}

private func measure(iters: Int, warmup: Int = 10, setup: () -> Void = {}, _ body: () -> Void) -> Stats {
    for _ in 0..<warmup { setup(); body() }
    var times = [UInt64](repeating: 0, count: iters)
    for i in 0..<iters {
        setup()
        let t0 = nowNs()
        body()
        let t1 = nowNs()
        times[i] = t1 &- t0
    }
    return summarize(times)
}

private func runTextCleanup(_ chunks: [String]) -> String {
    var cleaned: [String] = []
    cleaned.reserveCapacity(chunks.count)
    for raw in chunks {
        let tidied = TextCleanup.tidy(raw)
        let fixed = TextCleanup.corrections(tidied)
        let custom = TextCleanup.applyCustomWords(fixed, rules: customRulesText)
        cleaned.append(custom)
    }
    return TextCleanup.join(cleaned)
}

private func runClarifyGuard(_ text: String) -> Int {
    let pieces = ClarifyGuard.pieces(text)
    var accepted = 0
    for p in pieces {
        let v = ClarifyGuard.verdict(p, for: p)
        if v.text != nil { accepted += 1 }
    }
    return accepted
}

let args = CommandLine.arguments
let coldMode = args.contains("--cold")
var iters = 200
if let idx = args.firstIndex(of: "--iters"), idx + 1 < args.count, let n = Int(args[idx + 1]), n > 0 {
    iters = n
}

let cases = makeCases()

if coldMode {
    // Measure first-call latency in a fresh process (no prior regex compile or warmup).
    let c77 = cases[1]
    let audio = makeAudio(seconds: c77.seconds)
    var work = audio

    let tText0 = nowNs()
    let cleaned = runTextCleanup(c77.rawChunks)
    let tText1 = nowNs()
    consume(cleaned)

    let tGuard0 = nowNs()
    let acc = runClarifyGuard(cleaned)
    let tGuard1 = nowNs()
    consume(acc)

    let tAudio0 = nowNs()
    var hp = AudioPrep.HighPass()
    hp.process(&work)
    let energies = AudioPrep.frameEnergies(work)
    let prepared = AudioPrep.prepare(work[...], energies: energies, options: AudioPrep.Options()) ?? []
    let tAudio1 = nowNs()
    consume(prepared)

    let textMs = Double(tText1 &- tText0) / 1e6
    let guardMs = Double(tGuard1 &- tGuard0) / 1e6
    let audioMs = Double(tAudio1 &- tAudio0) / 1e6
    print(String(format: "COLD %.4f %.4f %.4f", textMs, guardMs, audioMs))
    exit(0)
}

private func pad(_ s: String, _ w: Int) -> String {
    s.count >= w ? s : s + String(repeating: " ", count: w - s.count)
}

print("\(pad("Duration", 8)) | \(pad("AudioPrep (ms)", 18)) | \(pad("TextCleanup (ms)", 18)) | \(pad("ClarifyGuard (ms)", 18)) | \(pad("Total Tidy (ms)", 18)) | \(pad("Total Clarify (ms)", 18)) | \(pad("HP/Eng/Prep (ms)", 18))")
print(String(repeating: "-", count: 132))

for c in cases {
    let baseAudio = makeAudio(seconds: c.seconds)
    var buf = [Float](repeating: 0, count: baseAudio.count)
    let resetBuf = {
        buf.withUnsafeMutableBufferPointer { dst in
            baseAudio.withUnsafeBufferPointer { src in
                dst.baseAddress!.update(from: src.baseAddress!, count: src.count)
            }
        }
    }
    let prepOpts = AudioPrep.Options(enabled: true, trimSilence: true, normalize: true)

    let sHP = measure(iters: iters, setup: resetBuf) {
        var hp = AudioPrep.HighPass()
        hp.process(&buf)
        consume(buf)
    }

    var hpAudio = baseAudio
    var hpOnce = AudioPrep.HighPass()
    hpOnce.process(&hpAudio)

    let sEng = measure(iters: iters) {
        let e = AudioPrep.frameEnergies(hpAudio)
        consume(e)
    }
    let preEnergies = AudioPrep.frameEnergies(hpAudio)

    let sPrep = measure(iters: iters) {
        let out = AudioPrep.prepare(hpAudio[...], energies: preEnergies, options: prepOpts) ?? []
        consume(out)
    }

    let sAudio = measure(iters: iters, setup: resetBuf) {
        var hp = AudioPrep.HighPass()
        hp.process(&buf)
        let e = AudioPrep.frameEnergies(buf)
        let out = AudioPrep.prepare(buf[...], energies: e, options: prepOpts) ?? []
        consume(out)
    }

    let sText = measure(iters: iters) {
        let out = runTextCleanup(c.rawChunks)
        consume(out)
    }

    let cleanedForGuard = runTextCleanup(c.rawChunks)
    let sGuard = measure(iters: iters) {
        consume(runClarifyGuard(cleanedForGuard))
    }

    let sTotalTidy = measure(iters: iters, setup: resetBuf) {
        var hp = AudioPrep.HighPass()
        hp.process(&buf)
        let e = AudioPrep.frameEnergies(buf)
        let out = AudioPrep.prepare(buf[...], energies: e, options: prepOpts) ?? []
        let text = runTextCleanup(c.rawChunks)
        consume(out)
        consume(text)
    }

    let sTotalClarify = measure(iters: iters, setup: resetBuf) {
        var hp = AudioPrep.HighPass()
        hp.process(&buf)
        let e = AudioPrep.frameEnergies(buf)
        let out = AudioPrep.prepare(buf[...], energies: e, options: prepOpts) ?? []
        let text = runTextCleanup(c.rawChunks)
        let acc = runClarifyGuard(text)
        consume(out)
        consume(text)
        consume(acc)
    }

    func fmt(_ s: Stats) -> String { String(format: "%6.3f / %6.3f", s.medianMs, s.p95Ms) }
    let split = String(format: "%.2f/%.2f/%.2f", sHP.medianMs, sEng.medianMs, sPrep.medianMs)
    print("\(pad(c.label, 8)) | \(pad(fmt(sAudio), 18)) | \(pad(fmt(sText), 18)) | \(pad(fmt(sGuard), 18)) | \(pad(fmt(sTotalTidy), 18)) | \(pad(fmt(sTotalClarify), 18)) | \(pad(split, 18))")
}

// Start-path pure logic microbenchmark (TapGesture double-tap + Cleaner.make equivalent).
let sGesture = measure(iters: 1000) {
    var g = TapGesture()
    _ = g.triggerDown(at: 0.0, keyCode: 54, active: false)
    _ = g.triggerUp(at: 0.08, active: false)
    let out = g.triggerDown(at: 0.22, keyCode: 54, active: false)
    consume(out == .start ? 1 : 0)
}
print(String(format: "\nTapGesture double-tap (1000 runs): median %.4f ms / p95 %.4f ms (blackhole=%d)",
             sGesture.medianMs, sGesture.p95Ms, blackhole))
