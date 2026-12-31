#!/bin/bash
# Compiles and runs the Rust unit tests and Swift assert-based tests for the pure logic:
# shortcuts, cleanup, audio preparation, Clarify checks, Foundry config.
set -euo pipefail
cd "$(dirname "$0")/.."

CARGO="${CARGO:-$(command -v cargo || echo "$HOME/.cargo/bin/cargo")}"
if [[ ! -x "$CARGO" ]]; then
  echo "Rust cargo not found (tried PATH and $HOME/.cargo/bin/cargo)." >&2
  exit 1
fi

"$CARGO" test --manifest-path core/Cargo.toml --locked --offline
"$CARGO" build --release --manifest-path core/Cargo.toml --locked --offline

out="$(mktemp -d)/sayso-tests"
swiftc -swift-version 5 -I core/bridge/include \
  Sources/RustCore.swift \
  Sources/Shortcut.swift Sources/AppInfo.swift Sources/Draft.swift Sources/Statistics.swift \
  Sources/TextCleanup.swift Sources/AudioPrep.swift Sources/AudioCollector.swift Sources/ClarifyGuard.swift Sources/FoundryConfig.swift Sources/WarmAudioPool.swift \
  Tests/main.swift \
  core/target/release/libsayso_core.a \
  -o "$out"
"$out"
./scripts/check-network.sh
./scripts/check-audio-lifetime.sh
