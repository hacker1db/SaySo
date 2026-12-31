#!/bin/bash
# Reproducible benchmark for SaySo's app-owned processing path (excluding CoreML recognition and FoundationModels).
# Not run by scripts/test.sh.
set -euo pipefail
cd "$(dirname "$0")/.."

ITERS="${BENCH_ITERS:-200}"
COLD_RUNS="${BENCH_COLD_RUNS:-10}"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
bin="$tmp/sayso-bench"

swift_flags=(-O -swift-version 5)
extra_args=()
if [[ -f core/Cargo.toml && -f core/bridge/include/sayso_core.h ]]; then
  CARGO="${CARGO:-$(command -v cargo || echo "$HOME/.cargo/bin/cargo")}"
  "$CARGO" build --release --manifest-path core/Cargo.toml --locked --offline
  extra_args=(-I core/bridge/include core/target/release/libsayso_core.a)
  rust_ver="$("$CARGO" --version)"
else
  rust_ver="none (pure Swift baseline)"
fi

swift_sources=(
  Sources/Shortcut.swift
  Sources/AppInfo.swift
  Sources/Draft.swift
  Sources/Statistics.swift
  Sources/TextCleanup.swift
  Sources/AudioPrep.swift
  Sources/ClarifyGuard.swift
  Sources/FoundryConfig.swift
)
if [[ -f Sources/RustCore.swift ]]; then
  swift_sources=(Sources/RustCore.swift "${swift_sources[@]}")
fi

swiftc "${swift_flags[@]}" ${extra_args[@]+"${extra_args[@]}"} "${swift_sources[@]}" Benchmarks/main.swift -o "$bin"

echo "Machine: $(sysctl -n machdep.cpu.brand_string) ($(sysctl -n hw.ncpu) cores, $(($(sysctl -n hw.memsize) / 1073741824)) GB)"
echo "macOS:   $(sw_vers -productVersion) ($(uname -m))"
echo "Swift:   $(swiftc --version | head -n 1)"
echo "Rust:    $rust_ver"
echo "Flags:   swiftc ${swift_flags[*]} | warm iters=$ITERS, cold runs=$COLD_RUNS"
echo "Format:  median / p95 (ms)"
echo ""

"$bin" --iters "$ITERS"

echo ""
echo "Cold first-call latency ($COLD_RUNS fresh processes, 7.7 s input):"
text_vals=()
guard_vals=()
audio_vals=()
for _ in $(seq 1 "$COLD_RUNS"); do
  line="$("$bin" --cold)"
  read -r _ t g a <<<"$line"
  text_vals+=("$t")
  guard_vals+=("$g")
  audio_vals+=("$a")
done

summarize() {
  local label="$1"; shift
  local sorted
  sorted=($(printf '%s\n' "$@" | sort -n))
  local n="${#sorted[@]}"
  local mid=$((n / 2))
  local p95_idx=$(( (n - 1) * 95 / 100 ))
  printf "  %-24s median %7.3f ms / p95 %7.3f ms\n" "$label" "${sorted[$mid]}" "${sorted[$p95_idx]}"
}

summarize "TextCleanup (1st call):" "${text_vals[@]}"
summarize "ClarifyGuard (1st call):" "${guard_vals[@]}"
summarize "AudioPrep 7.7s (1st):" "${audio_vals[@]}"
