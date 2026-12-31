#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin ]]; then
  echo "Build this app on macOS 13+ with Xcode Command Line Tools (xcode-select --install)." >&2
  exit 1
fi
# SAYSO_CHANNEL=nightly builds "SaySo Nightly.app": its own bundle id, name, data folder, log, Keychain key and default
# shortcut, so it installs and runs next to the stable app (see Sources/AppInfo.swift).
channel="${SAYSO_CHANNEL:-stable}"
case "$channel" in
  stable) app="$PWD/build/Sayso.app" ;;
  nightly) app="$PWD/build/SaySo Nightly.app" ;;
  *) echo "SAYSO_CHANNEL must be stable or nightly, not $channel" >&2; exit 1 ;;
esac
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
# Build the pure-Rust core static library first (zero external crates; deterministic, offline-safe).
CARGO="${CARGO:-$(command -v cargo || echo "$HOME/.cargo/bin/cargo")}"
if [[ ! -x "$CARGO" ]]; then
  echo "Rust cargo not found (tried PATH and $HOME/.cargo/bin/cargo)." >&2
  exit 1
fi
"$CARGO" build --release --manifest-path core/Cargo.toml --locked --offline
# SwiftPM fetches phonon-coreml (pinned in Package.swift / Package.resolved) and links its decoder statically.
# --force-resolved-versions: build exactly what Package.resolved pins (fails if it is missing or stale) instead of re-resolving.
swift build -c release --product Sayso --force-resolved-versions
cp "$(swift build -c release --show-bin-path --force-resolved-versions)/Sayso" "$app/Contents/MacOS/Sayso"
cp Info.plist "$app/Contents/Info.plist"
mkdir -p "$app/Contents/Resources"
cp Resources/Sayso.icns "$app/Contents/Resources/Sayso.icns"
# phonon-coreml (Apache 2.0) is linked statically, so its LICENSE and NOTICE ship with the app (§4(a), §4(d)).
third="$app/Contents/Resources/ThirdParty/phonon-coreml"
mkdir -p "$third"
# install, not cp: SwiftPM checkouts are read-only, and cp keeps that mode, so a rebuild could not overwrite them.
install -m 0644 .build/checkouts/phonon-coreml/LICENSE .build/checkouts/phonon-coreml/NOTICE "$third/"
# A stable Developer ID is preferable for persistent permissions. Ad hoc signing supports local testing.
# Prefer a real certificate: macOS ties Accessibility/Microphone grants to the signature, and ad-hoc
# signatures change on every rebuild, which silently revokes auto-paste.
identity="${SIGNING_IDENTITY:-$(security find-identity -p codesigning -v 2>/dev/null | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -1)}"
plist="$app/Contents/Info.plist"
ref="${SAYSO_REF:-$(git rev-parse --abbrev-ref HEAD 2>/dev/null || true)}"
commit="${SAYSO_COMMIT:-$(git rev-parse HEAD 2>/dev/null || true)}"
/usr/libexec/PlistBuddy -c "Add :SaysoChannel string $channel" -c "Add :SaysoRef string $ref" -c "Add :SaysoCommit string $commit" "$plist"
if [[ "$channel" == nightly ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier dev.hacker1db.personal-dictation.nightly" \
    -c "Set :CFBundleName SaySo Nightly" -c "Set :CFBundleDisplayName SaySo Nightly" "$plist"
fi
if [[ -n "${SAYSO_VERSION:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${SAYSO_VERSION}" "$app/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${SAYSO_BUILD:-1}" "$app/Contents/Info.plist"
fi
if [[ -n "$identity" ]]; then
  # Hardened runtime + secure timestamp are required for notarization.
  codesign --force --options runtime --timestamp --entitlements Sayso.entitlements --sign "$identity" "$app"
else
  codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"
echo "Built: $app"
echo "Copy it to /Applications before granting permissions, then open it there."
