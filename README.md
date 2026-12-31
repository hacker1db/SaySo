# SaySo for Mac

Private dictation for your Mac menu bar. **Double-tap ⌘** anywhere and start talking. **Tap ⌘ once** to stop, and SaySo pastes the text into the app you were using. Speech becomes text **on your Mac** with [Phonon-2](https://www.fermionresearch.com/models/phonon-2/) on the Apple Neural Engine. Your audio never leaves the computer. You need no account and no API key.

- **Fast and steady at any length.** SaySo transcribes while you talk. The text is ready a fraction of a second after you stop, whether you spoke for 20 seconds or 30 minutes.
- **Long sessions are safe.** The menu bar shows a timer and the number of words captured so far. Each chunk is saved as you go, so a crash cannot lose a long dictation.
- **Cleanup.** *Tidy* removes "um", "uh", repeated words and false starts. *Clarify* uses Apple's on-device model to make each sentence read clearly. *Custom words* fixes names and terms that the model gets wrong.
- **Offline by default.** The only network access is the one-time model download. SaySo asks before it starts, and the download can only reach `huggingface.co`.

<p align="center"><img src="docs/previews/home-light.png" width="420" alt="SaySo home window"> <img src="docs/previews/pill-listening.png" width="300" alt="Recording pill"></p>

## Install

### Homebrew

```sh
brew tap hacker1db/sayso https://github.com/hacker1db/SaySo
brew trust --cask hacker1db/sayso/sayso   # current Homebrew loads third-party casks only once you trust them
brew install --cask sayso
```

You need a Mac with Apple silicon and macOS 15 (Sequoia) or later. The cask installs the signed and notarized app from the latest [GitHub release](https://github.com/hacker1db/SaySo/releases). Update with `brew upgrade --cask sayso`.

If you already installed SaySo by hand (a local build in `/Applications`), add `--force` to the install command so Homebrew replaces it.

**Permissions after switching builds.** macOS links Microphone and Accessibility permissions to the app's signature. If you move from a local build to the Homebrew release, System Settings can show an old SaySo entry that no longer applies, and SaySo reports Accessibility as off. To fix it, clear the old entry:

```sh
tccutil reset Accessibility dev.hacker1db.personal-dictation
```

Then click **Open Settings…** in SaySo › Permissions and turn SaySo on. Later Homebrew updates keep the same signature, so you won't have to do this again.

To check a release download, verify its cosign signature:

```sh
cosign verify-blob --bundle Sayso-vX.Y.Z.zip.sigstore.json \
  --certificate-identity-regexp '^https://github.com/hacker1db/SaySo/' \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com Sayso-vX.Y.Z.zip
```

### Nightly builds (for testing)

The **`nightly`** prerelease is a signed and notarized test build. It is rebuilt from `main` when `main` has changed (checked four times a day, so a check that gets no macOS runner is retried by the next one), and anyone with write access can rebuild it from any branch to test a feature before it merges:

```sh
gh workflow run nightly.yml -R hacker1db/SaySo -f ref=feat/foundry-speech-engine   # build a branch
gh run watch -R hacker1db/SaySo "$(gh run list -R hacker1db/SaySo --workflow nightly.yml --limit 1 --json databaseId -q '.[0].databaseId')"
```

Install it **next to** the stable app. It's a separate app, **SaySo Nightly**, with its own settings, model download, macOS permissions and log:

```sh
brew trust --cask hacker1db/sayso/sayso@nightly
brew install --cask hacker1db/sayso/sayso@nightly
```

| | SaySo (stable) | SaySo Nightly |
|---|---|---|
| App | `/Applications/Sayso.app` | `/Applications/SaySo Nightly.app` |
| Bundle ID | `dev.hacker1db.personal-dictation` | `dev.hacker1db.personal-dictation.nightly` |
| Menu bar | waveform | waveform **N** |
| Default shortcut | double-tap ⌘, backup ⌃⌥Space | double-tap right ⌥, backup ⌃⌥⇧Space |
| Data and log | `~/Library/Application Support/Sayso`, `~/Library/Logs/Sayso.log` | `…/Sayso Nightly`, `~/Library/Logs/Sayso Nightly.log` |

Both apps show their version at the top of the menu and under the name in the window. Nightly also shows the branch and commit it was built from, for example `SaySo Nightly 0.2.3-nightly.20261201.7` and `Built from feat/foundry-speech-engine @ d341233`.

- Update it with `brew reinstall --cask sayso@nightly`.
- Remove it with `brew uninstall --cask sayso@nightly`. Add `--zap` to delete its data too.
- A branch build stays published only until the next check, which replaces it with `main`.
- The [nightly release notes](https://github.com/hacker1db/SaySo/releases/tag/nightly) also say which branch and commit it came from.
- If you change the Nightly shortcut, avoid the stable app's keys. Otherwise one key press starts both apps.

### From source

You need Xcode or the Command Line Tools with Swift 6 (`xcode-select --install`).

```sh
git clone https://github.com/hacker1db/SaySo && cd SaySo
./scripts/build.sh
cp -R build/Sayso.app /Applications/ && open /Applications/Sayso.app
```

Copy the app into `/Applications` **before** you grant permissions. macOS ties permissions to the app's location and signature. A local build is ad hoc signed unless you set `SIGNING_IDENTITY` (see [Signing](#signing-and-releasing)). Because of that, macOS can ask for permissions again after a rebuild. The Keychain can also ask once for access to the model signing key.

## First run

1. **Download the model.** SaySo asks before it connects anywhere. It then downloads Phonon-2 (about 330 MB) from a pinned Hugging Face commit and checks each file against a pinned SHA-256 hash.
2. **Prepare the model.** SaySo compiles and signs the model for your Mac's Neural Engine. This happens **once per Mac** and takes about 3 minutes. The menu shows each step. Later launches load the model in about 1 second.
3. **Permissions.** Select **Enable microphone…** from the menu. Then select **Enable automatic paste…** and allow SaySo under *Accessibility*. Without Accessibility, SaySo copies the transcript instead, and you press ⌘V yourself.
4. Put the cursor in a text field, **double-tap ⌘**, talk, then **tap ⌘**.

## Using it

| Action | How |
|---|---|
| Start | Double-tap the shortcut key (default ⌘), or press ⌃⌥Space |
| Finish and paste | Tap the key once, press ⌃⌥Space, or click ✓ in the pill |
| Cancel (nothing pasted) | Click ✕ in the pill |
| Paste again | Menu › **Copy last transcript** |

### Long sessions

You can talk for as long as you need, for example to plan a project in a T3 Code thread for half an hour.

- SaySo cuts the audio at natural pauses, about every 30 seconds, and transcribes each chunk in the background while you keep talking. Transcribed audio is removed from memory, so memory use stays flat over a long session.
- The menu bar shows `● 12:34`. The status line shows the number of words captured so far, so you know it is working.
- After each chunk, SaySo saves the transcript so far to a private file (`~/Library/Application Support/Sayso/unfinished-dictation.txt`, readable only by you). SaySo deletes this file when the text reaches your clipboard or when you cancel. If SaySo stops in the middle of a session, the next launch moves that text to `recovered-dictation.txt` and shows **Recover unfinished dictation** in the menu. It stays there until you recover it, whatever you dictate or cancel in the meantime.
- A session that runs for **2 hours** stops automatically. This only catches a recording that someone left running. The transcript is copied, not pasted.

### Cleanup and custom words

Open **SaySo › Cleanup**:

| Mode | What it does |
|---|---|
| **Off** | Pastes exactly what Phonon-2 heard |
| **Tidy** (default) | Removes filler sounds (um, uh, er, hmm), repeated words ("the the") and short restarts ("I want I want to"), and fixes capitals and spacing. It runs instantly and does not change any other words. "Like" and "you know" stay, because they often carry meaning, and so do answers like "uh-huh" and "mm-hmm", all-caps words like "ER", units like "5 mm", deliberate repeats ("very very", "no no no", "had had") and names like "Walla Walla". |
| **Clarify** | Runs Tidy right away. Then Apple's on-device foundation model rewrites the text in pieces of 25–40 words in the background so it reads clearly, and keeps your meaning, names and numbers. Choose how long SaySo waits for rewrites after you stop (**Don't wait**, 1, 2 or 4 s; default 2 s). SaySo learns how fast the model is on your Mac and skips pieces that would not finish in time, so the wait never runs over. A piece keeps its Tidy text when it is not ready, when the model is not available or refuses, or when the rewrite changes a number, drops a name or a run of words, reads like an assistant's reply, or shares too few words with the input. Clarify needs Apple Intelligence on macOS 26. |

**Spoken corrections** (on by default in Tidy and Clarify) apply corrections you make out loud. "Scratch that", "delete that" or "strike that" between punctuation removes the sentence or clause before it ("Send it to Bob, scratch that, send it to Alice" → "Send it to Alice"). A day, month, time or number corrected by another of the same kind keeps the new one ("Tuesday, no, Wednesday" → "Wednesday", "at 3, I mean 4" → "at 4").

**Custom words** have one rule per line in the form `heard => wanted`, for example `say so => SaySo` or `cube control => kubectl`. The rules match whole words and ignore case. They apply in every mode. Clarify also tells the model to spell the `wanted` words exactly as written.

### Audio preparation

Before transcription, SaySo prepares the audio on your Mac, for either speech engine (**SaySo › Speech engine › Audio**):

- A high-pass filter removes DC offset and rumble below about 40 Hz.
- Chunks are cut in pauses 12–30 s apart (15–35 s for MAI-Transcribe-2-Streaming), so no word is split across chunks.
- **Trim silence** (on by default) drops the silence before your first word and after your last, including the click of the stop key, and shortens pauses longer than 0.8 s to 0.3 s. With MAI-Transcribe-2-Streaming, silence is not sent at all.
- **Even out a quiet microphone** (on by default) raises quiet speech toward −23 dBFS, by at most +18 dB and never to clipping. It is skipped while **Isolate my voice** is on.

### Speech engine (optional Azure AI Foundry)

SaySo transcribes on your Mac by default. To use Microsoft's **MAI-Transcribe-2** through your team's Azure AI Foundry resource instead:

1. Run `az login` once in Terminal.
2. In SaySo, go to **Speech engine**, choose **Azure AI Foundry**, and paste the resource name.

SaySo checks the resource and picks the model. When it shows **Ready**, you're done. If Azure is unavailable, that part of the dictation is transcribed on your Mac instead.

**[Full setup guide](docs/foundry-setup.md)**: what SaySo checks, privacy, cost (about $0.10 per audio hour), admin commands to create the resource and grant access, and troubleshooting.

### Shortcut

Choose the key in **SaySo › Shortcut**: Command (either side, default), Right ⌘, Left ⌘, Right ⌥, fn/Globe, or Control–Option–Space only.

- A tap counts only when you press the key alone and release it within 0.35 s. The second tap must follow within 0.4 s.
- If you press any other key or modifier, the other ⌘ key, or a mouse button while the key is down, the gesture is cancelled. This means ⌘C, ⌘V and ⌘-click never start or stop dictation.
- SaySo only observes key gestures and blocks no keys. This needs the Accessibility permission. Without Accessibility, use Control–Option–Space.
- If you choose fn, first change the macOS Dictation shortcut "Press fn twice". Otherwise both start.

## Performance

The results below come from an Apple silicon Mac on macOS 26. Each test played a recording into the live dictation path at real time (`Sayso --stream-test`).

| Speech length | Words | Wait after you stop | Peak memory |
|---|---|---|---|
| 5 min | 763 | 0.19 s | 1.27 GB (includes the one-time first-run compile) |
| 10 min | 1,506 | 0.12 s | 848 MB (before transcribed audio was removed from memory) |
| 31 min | 4,542 | 0.20 s | about 330 MB, flat for the whole session |

In the 31-minute test, Tidy removed all 38 "um"s. The unfinished-dictation file grew every few minutes and was deleted at the end. In a separate test, the process was killed with `kill -9` partway through. The file still held every finished chunk, and only its owner could read it (mode `600`).

- **First launch on a Mac:** about 200 s to compile and sign the model. This happens once.
- **Later launches:** about 1.4 s.
- **Accuracy:** Fermion Research reports a 5.21% average word error rate on the Open ASR Leaderboard English sets.

## Privacy and security

**What leaves your Mac:** nothing, except the model download you confirm. If you choose the **Azure AI Foundry** engine, your dictation audio also goes to *your* Azure resource (see [Speech engine](#speech-engine-optional-azure-ai-foundry)).
- The download session only allows `https://huggingface.co` and its CDN (`*.hf.co`). It refuses other hosts, including in redirects. It keeps no cookies and no cache.
- The Foundry engine has its own session, `AzureGate`. It only allows `https://management.azure.com` (resource lookup) and `https://*.cognitiveservices.azure.com` (transcription), and SaySo uses it only while that engine is selected.
- `scripts/check-network.sh` runs in CI. It fails the build if any source file other than these two gates uses a networking API.
- Recognition, cleanup and Clarify all run on your Mac.

**Model integrity.** SaySo pins the model to one Hugging Face commit and checks each file against a SHA-256 hash.
- SaySo checks the hashes again **before every load**. It deletes a damaged or changed file, and offers the download again.
- SaySo compiles the model itself and signs the compiled copy with HMAC-SHA256. The signing key is a random 256-bit secret in your login Keychain. If the signature does not match on the next load, SaySo deletes the compiled copy and compiles it again from the checked files.
- **Limit:** a program that already runs as your user could still replace files between the check and the load. A program with that access could also replace SaySo itself, so this is out of scope.

**Build and code.**
- `phonon-coreml` is pinned exactly in `Package.swift` and `Package.resolved`. The build uses `--force-resolved-versions`, so it cannot pick up a different version.
- The app uses the hardened runtime. Its only entitlement is microphone input, and library validation is on.
- `phonon-coreml` ships its decoder as a prebuilt static library. That library imports only libc, math and pthread symbols. It does not use networking or start other programs.

**What SaySo stores on your Mac:**
- Your shortcut, cleanup mode and custom words.
- Three counters: words, minutes and streak.
- The model and its signed compiled copy.
- During a dictation only, the unfinished-dictation file. After a crash, the recovered text until you collect it.

SaySo keeps no audio and no transcript history. The last transcript stays in memory until you quit, and on the clipboard until something replaces it. Universal Clipboard and clipboard managers can keep a copy. SaySo does not read the text around the cursor and does not take screenshots.

**Isolate my voice** is off by default. When on, Apple voice processing cancels sound your Mac is playing and reduces background noise. While it runs, macOS lowers the volume of other audio a little.

## Credits and licenses

- **Phonon-2** speech model by [Fermion Research](https://www.fermionresearch.com/models/phonon-2/) ([Core ML weights](https://huggingface.co/FermionResearch/Phonon-2-CoreML)), licensed [CC-BY-4.0](https://creativecommons.org/licenses/by/4.0/).
- Phonon-2 is derived from **[NVIDIA Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3)** by NVIDIA, licensed CC-BY-4.0. Thank you to NVIDIA for releasing the original model, and to Fermion Research for the compact Neural Engine version.
- SaySo does not change the weights. It downloads them as published and compiles them for the Neural Engine on your Mac.
- **[phonon-coreml](https://github.com/fermionresearch/phonon-coreml)** 1.1.1 by Fermion Research, licensed Apache 2.0. Its `LICENSE` and `NOTICE` ship in `SaySo.app/Contents/Resources/ThirdParty/phonon-coreml/`.

SaySo is an independent app. It does not contain code or model files from any commercial dictation product.

## Command line

The app binary also runs some checks from a terminal. Replace `$APP` with `/Applications/Sayso.app/Contents/MacOS/Sayso`.

| Command | Purpose |
|---|---|
| `$APP --transcribe <audio>` | Transcribes a file (any format AVFoundation reads, up to 2 h). Use it to check the model install. |
| `$APP --stream-test <audio> [speed] [off\|tidy\|clarify] [prep\|noprep]` | Plays a file into the live dictation path at `speed`× real time. Prints progress, the wait after stopping, and the transcript. `noprep` skips audio preparation, for comparison. |
| `$APP --self-test <seconds>` | Records from the microphone for that many seconds through the full app path. |
| `$APP --render-previews <dir>` | Renders the window and pill to PNG files. |
| `$APP --foundry-lookup <resource>` | Runs **Look up models** for a Foundry resource and prints the result. |

Logs are in `~/Library/Logs/Sayso.log`.

## Development

```sh
./scripts/build.sh   # SwiftPM release build → build/Sayso.app, signed
./scripts/test.sh    # shortcut, statistics, cleanup, audio preparation and Clarify-check tests, plus the network check
```

The main source files:
- `Sources/Transcriber.swift`: model download, loading, the streaming dictation pipeline and cleanup wiring.
- `Sources/ModelCache.swift`: the signed compiled model.
- `Sources/TextCleanup.swift`: Tidy, spoken corrections and custom words.
- `Sources/AudioPrep.swift`: high-pass filter, speech detection, silence trimming, level and pause-aligned chunking.
- `Sources/Clarifier.swift`: Clarify; `Sources/ClarifyGuard.swift`: how its rewrites are split and checked.
- `Sources/WarmAudioPool.swift`: the pre-prepared audio engine and how engines are released.
- `Sources/main.swift`: the app.
- `Sources/UI.swift`: the windows.

CI (`.github/workflows/build.yml`) runs the tests, the build, a signature check, and preview rendering on every push and pull request.

## Signing and releasing

To release, push a version tag on `main`:

```sh
git tag v0.2.0 && git push origin v0.2.0
```

`.github/workflows/release.yml` then does the following:
1. Builds the app and signs it with your Developer ID, using the hardened runtime.
2. Notarizes and staples it.
3. Signs the zip with cosign, without a key, through GitHub OIDC.
4. Publishes the GitHub release.
5. Updates `Casks/sayso.rb` on `main`.

### Signing secrets

The signing secrets live in 1Password (CI/CD vault) and are copied to two GitHub **environments**, so a workflow on an arbitrary branch cannot read them:

| Environment | Used by | Protection |
|---|---|---|
| `signing` | releases, and the nightly from `main` | only `main` and `v*` tags |
| `signing-branch` | a nightly of any other branch | only `main`'s workflow file, and a reviewer must approve each run |

Only repository admins can create, move or delete `v*` tags. The nightly builds a branch in a job that has no secrets, and a second job signs the finished app.

Set all of this up, or update it after changing a secret (needs `gh` as a repository admin, and `op`):

```sh
scripts/setup-signing.sh
scripts/setup-signing.sh --remove-repo-secrets   # also delete repository-level copies, once a nightly has worked
```

| Secret | Value |
|---|---|
| `MACOS_CERT_P12` | base64 of your **Developer ID Application** certificate, exported from Keychain Access as a `.p12` file: `base64 -i cert.p12` |
| `MACOS_CERT_PASSWORD` | the password you set when you exported the `.p12` |
| `APPLE_ID` | your Apple developer account email |
| `APPLE_TEAM_ID` | your 10-character Team ID (developer.apple.com › Membership) |
| `APPLE_APP_PASSWORD` | an app-specific password from account.apple.com › Sign-In and Security |

To sign a local build with the same identity, run `SIGNING_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./scripts/build.sh`.

## Limits

- English only.
- Phonon-2's Core ML runtime has no hot-word or vocabulary biasing. Use **Custom words** to fix terms after transcription.
- Auto-paste uses the clipboard and ⌘V.
  - Before it pastes, SaySo waits up to 2 s for you to release modifier keys.
  - It pastes only if the original app still has focus and the clipboard has not changed.
  - SaySo cannot detect a switch between fields inside one app.
  - Do not dictate into password fields.
- SaySo copies the transcript without pasting it in these cases: a microphone change, a transcription error, or the 2-hour limit.

## Statistics

**Statistics** in the app window shows:
- lifetime words
- dictation time
- average speed
- estimated time saved compared to typing at 40 words per minute

To clear them, use Privacy › Reset stats.

Some names keep their original spelling so that installed copies keep working: the bundle identifier (`dev.hacker1db.personal-dictation`), the `Sayso.app` executable and release file names, and the data paths.
