#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin ]]; then
  echo "Build this app on macOS 13+ with Xcode Command Line Tools (xcode-select --install)." >&2
  exit 1
fi
app="$PWD/build/Sayso.app"
mkdir -p "$app/Contents/MacOS"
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
