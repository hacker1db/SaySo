# Rust Core Architecture (`core/`)

SaySo's pure-logic core lives in `core/` (`sayso_core`, Rust 2021 edition, standard library only, zero external crates). Swift remains responsible for macOS UI and Apple framework calls, calling into `libsayso_core.a` through a hand-written C header (`core/bridge/include/sayso_core.h`).

## Layout

- `core/Cargo.toml`, `core/Cargo.lock`, `rust-toolchain.toml`: staticlib (`libsayso_core.a`) + rlib crate with `[dependencies]` empty, `rust-version = "1.88"`, `channel = "stable"`, `opt-level = 3`, `lto = true`, `codegen-units = 1`, `panic = "unwind"`.
- `core/src/lib.rs`: crate root with `#![deny(unsafe_code)]`; every logic module carries `#[forbid(unsafe_code)]`, and only `pub mod ffi` carries `#[allow(unsafe_code)]`.
- Pure safe Rust modules (`#[forbid(unsafe_code)]`):
  - `core/src/text_cleanup.rs`: filler removal (`um`, `umm`, `uh`, `uhh`, `er`, `erm`, `ah`, `hmm`, `hm`, `mm` with digit-unit rules), 1–3 word immediate repeat collapsing, spoken self-corrections, custom word rules, sentence capitalization, and chunk joining. Zero `NSRegularExpression` or lazy regex compilation.
  - `core/src/audio_prep.rs`: 4-way algebraic lookahead DC-blocking high-pass filter, 8-way auto-vectorized 30 ms frame RMS and peak level, O(N) adaptive speech threshold (`select_nth_unstable_by`), speech masking, stop-click trimming, pause compaction, pause-aligned chunk planning, and RMS normalization.
  - `core/src/clarify_guard.rs`: sentence splitting, 25–40 word piece chunking, token LCS similarity and kept-token masks, digit normalization, mid-sentence name extraction, preamble detection, and rewrite verdict checks.
  - `core/src/shortcut.rs`: `TapGesture` double-tap/single-tap/hold-to-talk state machine (`#[repr(C)]`, stack-allocated) and macOS hardware modifier mask helpers.
  - `core/src/statistics.rs`: time-saved calculation versus 40 wpm typing.
  - `core/src/draft.rs`: atomic owner-only (`0o600` from file creation) crash-recovery draft persistence. The live draft save on the dictation path stays in Swift (`Sources/Draft.swift`): Rust's `sync_all` is F_FULLFSYNC on macOS, about 6 ms a save.
  - `core/src/foundry_config.rs`: Azure resource/deployment validation, URL allowlist, PCM16/WAV/multipart/base64 encoding, and a stdlib-only RFC 8259 JSON parser and encoder.
- `core/src/ffi.rs`: C ABI exports, panic boundary (`catch_unwind`), pointer/UTF-8 validation, and owned buffer destructors.
- `core/bridge/`: SwiftPM C target (`CSaysoCore`) exposing `include/sayso_core.h` and `include/module.modulemap`.
- `Sources/RustCore.swift`: thin Swift FFI helpers (zero-copy UTF-8 borrowing via `String.withUTF8` and automatic freeing of Rust-allocated buffers).
- `Tests/Fixtures/`: parity corpora captured from the original Swift implementation (`text_cleanup_parity.json`, `audio_prep_parity.json`, `clarify_guard_parity.json`, `shortcut_parity.json`).

## Building and testing

All Cargo commands use `--locked --offline` (zero network access, zero third-party crates). Both `scripts/build.sh` and `scripts/test.sh` resolve `cargo` from `PATH` or `~/.cargo/bin/cargo`.

```bash
# Rust unit tests and lint
~/.cargo/bin/cargo test --manifest-path core/Cargo.toml --locked --offline
~/.cargo/bin/cargo clippy --manifest-path core/Cargo.toml --locked --offline --all-targets -- -D warnings

# Full test suite (Rust unit tests + Swift bridge tests + parity fixtures + network gate check)
./scripts/test.sh

# Release SwiftPM build (compile Rust core first)
~/.cargo/bin/cargo build --release --manifest-path core/Cargo.toml --locked --offline
swift build -c release --product Sayso --force-resolved-versions

# Reproducible benchmark (not run by scripts/test.sh)
./scripts/bench.sh
```

## C FFI contract and safety

- **No unwinding across FFI:** every `extern "C"` function that can allocate or run non-trivial logic runs inside `catch_unwind(AssertUnwindSafe(...))` and returns `SaysoStatus` (`SAYSO_OK = 0`, `SAYSO_ERR_NULL = 1`, `SAYSO_ERR_INVALID_UTF8 = 2`, `SAYSO_ERR_INVALID_ARG = 3`, `SAYSO_ERR_PANIC = -1`). `[profile.release]` sets `panic = "unwind"`. Swift wrappers never trap on FFI errors: `RustCore.ok(_:_:)` logs once per entry point and falls back safely.
- **Borrowed inputs:** strings pass `(const uint8_t *ptr, size_t len)` UTF-8 views; audio passes `(const float *ptr, size_t len)` or in-place `(float *ptr, size_t len)`. `(NULL, 0)` is treated as an empty slice; `(NULL, >0)` returns `SAYSO_ERR_NULL`.
- **Caller-owned output buffers (audio hot path):** `sayso_audio_high_pass_process`, `sayso_audio_frame_energies`, `sayso_audio_compact`, and `sayso_audio_prepare` write directly into Swift-owned `Array(unsafeUninitializedCapacity:)` buffers with zero Rust audio heap allocation and zero extra copies.
- **Rust-owned outputs (strings/bytes/lists):** returned via `SaysoBuf` or `SaysoStrList` and freed by the caller via `sayso_buf_free` or `sayso_str_list_free`.
- **Stack value structs:** `SaysoHighPass` and `SaysoTapGesture` are `#[repr(C)]` value structs owned directly by Swift on the stack.
- **`unsafe` scope:** all `unsafe` blocks are confined to `core/src/ffi.rs` and limited to four operations: reconstructing borrowed slices (`from_raw_parts` / `from_raw_parts_mut`) after null checks, dereferencing non-null out-pointers and `#[repr(C)]` state pointers, and dropping Rust-allocated buffers in `sayso_*_free` via `Vec::from_raw_parts`.

## What stays in Swift (and why)

- `Sources/UI.swift`, `Sources/main.swift`: AppKit (`NSStatusItem`, `NSPanel`, `NSWindow`, `NSEvent` global/local monitors, `NSPasteboard`), SwiftUI views, Carbon global hotkeys, Accessibility (`AXIsProcessTrusted`, `CGEvent` auto-paste), `SMAppService`, and `AVAudioEngine` / `WarmAudioPool` lifecycle.
- `Sources/Transcriber.swift`: `AVAudioConverter` / `AVAudioPCMBuffer` capture (`AudioCollector`), `PhononCoreML` Neural Engine wrapper (`LocalTranscriber`, Swift-only package), `URLSession` download gate (`DownloadGate`), and `DictationStream` main-queue scheduling.
- `Sources/Clarifier.swift`: Apple `FoundationModels` (`SystemLanguageModel`, `LanguageModelSession`) on-device rewrite integration.
- `Sources/Foundry.swift`: `URLSession` / `URLSessionWebSocketTask` network I/O (`AzureGate`), `az` CLI subprocess token fetch (`AzureCLI`), and streaming session timers.
- `Sources/ModelCache.swift`: `CoreML` model compilation (`MLModel.compileModel`), `CryptoKit` HMAC-SHA256, and macOS Keychain (`Security` framework).
- `Sources/AppInfo.swift`: `Bundle.main.infoDictionary` and `FileManager` standard macOS directory lookup.
- Thin FFI wrappers in `Sources/TextCleanup.swift`, `Sources/AudioPrep.swift`, `Sources/ClarifyGuard.swift`, `Sources/Shortcut.swift`, `Sources/Statistics.swift`, `Sources/Draft.swift`, and `Sources/FoundryConfig.swift` keep existing Swift call sites and SwiftUI enums (`CleanupMode`, `ShortcutTrigger`, `SpeechEngineChoice`, `FoundryProtocol`) unchanged.

## Benchmarks (before vs. after)

Measured on Apple M1 Max (10 cores, 64 GB), macOS 26.6.2 (`arm64`), Apple Swift 6.4.4 (`swiftc -O -swift-version 5`), Rust 1.100.0 (`cargo build --release`), 200 warm iterations and 10 fresh-process cold runs (`./scripts/bench.sh`).

Values are `median / p95` in milliseconds across the real Swift call path, excluding CoreML speech recognition (20–160 ms) and Apple FoundationModels calls (~1.1 s).

### Warm per-dictation app-owned processing

| Duration | Stage | Swift baseline (ms) | Rust core (ms) | Speedup (median) |
| --- | --- | ---: | ---: | ---: |
| 4.0 s | AudioPrep | 0.293 / 0.303 | 0.073 / 0.073 | 4.0x |
| 4.0 s | TextCleanup | 0.124 / 0.138 | 0.011 / 0.011 | 11.3x |
| 4.0 s | ClarifyGuard | 0.394 / 0.415 | 0.008 / 0.009 | 49.3x |
| 4.0 s | **Total Tidy** | **0.418 / 0.430** | **0.084 / 0.095** | **5.0x** |
| 4.0 s | **Total Clarify** | **0.818 / 0.845** | **0.092 / 0.096** | **8.9x** |
| 7.7 s | AudioPrep | 0.596 / 0.613 | 0.141 / 0.142 | 4.2x |
| 7.7 s | TextCleanup | 0.203 / 0.211 | 0.016 / 0.016 | 12.7x |
| 7.7 s | ClarifyGuard | 0.802 / 0.863 | 0.015 / 0.015 | 53.5x |
| 7.7 s | **Total Tidy (target < 1 ms)** | **0.786 / 0.850** | **0.158 / 0.159** | **5.0x** |
| 7.7 s | **Total Clarify (target < 1 ms)** | **1.588 / 1.673** | **0.173 / 0.175** | **9.2x** |
| 15.0 s | AudioPrep | 1.144 / 1.153 | 0.273 / 0.273 | 4.2x |
| 15.0 s | TextCleanup | 0.290 / 0.300 | 0.026 / 0.026 | 11.2x |
| 15.0 s | ClarifyGuard | 0.827 / 0.876 | 0.015 / 0.015 | 55.1x |
| 15.0 s | **Total Tidy** | **1.457 / 1.573** | **0.299 / 0.300** | **4.9x** |
| 15.0 s | **Total Clarify** | **2.291 / 2.363** | **0.314 / 0.320** | **7.3x** |
| 39.0 s | AudioPrep | 3.154 / 3.283 | 0.718 / 0.724 | 4.4x |
| 39.0 s | TextCleanup | 0.722 / 0.827 | 0.074 / 0.074 | 9.8x |
| 39.0 s | ClarifyGuard | 2.980 / 3.213 | 0.059 / 0.059 | 50.5x |
| 39.0 s | **Total Tidy (stretch < 1 ms)** | **3.882 / 4.150** | **0.794 / 0.800** | **4.9x** |
| 39.0 s | **Total Clarify (stretch < 1 ms)** | **6.887 / 7.347** | **0.860 / 0.866** | **8.0x** |

### Cold first-call latency (7.7 s input, 10 fresh processes)

| Stage | Swift baseline (ms) | Rust core (ms) | Speedup (median) |
| --- | ---: | ---: | ---: |
| TextCleanup (1st call) | 4.797 / 4.886 | 0.089 / 0.093 | 53.9x |
| ClarifyGuard (1st call) | 1.069 / 1.077 | 0.044 / 0.050 | 24.3x |
| AudioPrep 7.7 s (1st call) | 0.634 / 0.643 | 0.172 / 0.172 | 3.7x |

## Start-of-dictation latency breakdown

Between a modifier key event and audio capture starting:

- **Gesture state machine (`TapGesture`):** < 0.001 ms (measured 0.0000 ms median over 1,000 runs).
- **UI feedback (`pill.show`, menu bar update):** immediate on `toggle()` (< 1 ms; panel is prewarmed at launch).
- **Live audio callback overhead (`AudioCollector`):** scratch `AVAudioPCMBuffer` reuse, 10 s initial sample reserve, in-place Rust high-pass filtering, and Rust RMS eliminate per-callback allocations on the audio thread.
- **Unavoidable Apple/design latency:** `AVAudioEngine.start()` takes ~64 ms warm / ~180–237 ms cold inside CoreAudio/AVFAudio; hold-to-talk waits `holdDelay` = 400 ms by design; double-tap waits for the user's second key-down.
