#!/bin/bash
# Compiles and runs the assert-based tests for the pure logic: shortcuts, cleanup, audio preparation, Clarify checks, Foundry config.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d)/sayso-tests"
swiftc -swift-version 5 Sources/Shortcut.swift Sources/AppInfo.swift Sources/Draft.swift Sources/Statistics.swift Sources/TextCleanup.swift Sources/AudioPrep.swift Sources/ClarifyGuard.swift Sources/FoundryConfig.swift Sources/WarmAudioPool.swift Tests/main.swift -o "$out"
"$out"
./scripts/check-network.sh
./scripts/check-audio-lifetime.sh
