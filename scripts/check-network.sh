#!/bin/bash
# Fails if any source file other than the download gate or the Azure gate uses a networking API,
# or if the Rust core uses networking, subprocess spawning, or external C symbol imports.
# SaySo's only network access is the model download in Sources/Transcriber.swift (DownloadGate,
# huggingface.co only) and the opt-in Azure Foundry engine (AzureGate); everything else stays offline.
set -euo pipefail
cd "$(dirname "$0")/.."
pattern='URLSession|NWConnection|NWPathMonitor|CFSocket|CFStream|getaddrinfo|socket\(|connect\(|WKWebView|NSURLConnection|URLRequest'
hits="$(grep -nE "$pattern" Sources/*.swift | grep -vE '^Sources/(Transcriber|Foundry)\.swift:' || true)"
if [[ -n "$hits" ]]; then echo "Networking outside the download gate and Azure gate:" >&2; echo "$hits" >&2; exit 1; fi
azure="$(grep -nE "$pattern" Sources/Foundry.swift | grep -v 'AzureGate' || true)"
if [[ -n "$azure" ]]; then echo "Networking in Foundry.swift outside AzureGate:" >&2; echo "$azure" >&2; exit 1; fi
gate="$(grep -nE "$pattern" Sources/Transcriber.swift | grep -vE 'DownloadGate|URLSessionTaskDelegate|URLSessionConfiguration|func urlSession|newRequest request: URLRequest|completionHandler: @escaping \(URLRequest' || true)"
if [[ -n "$gate" ]]; then echo "Networking in Transcriber.swift outside DownloadGate:" >&2; echo "$gate" >&2; exit 1; fi
if [[ -d core ]]; then
  # Every source file of the Rust core and its C bridge, comment lines dropped. `net` and `process` are matched as path
  # segments, so `use std::{net, io}`, `std::os::unix::net` and `process::Command` count too. An `extern` block imports C symbols.
  rust_pattern='std::net|std::process|(::|[{,[:space:]])(net|process)(::|[,;}[:space:]]|$)|TcpStream|TcpListener|UdpSocket|UnixStream|UnixListener|UnixDatagram|ToSocketAddrs|socket|getaddrinfo|posix_spawn|execv|#include[[:space:]]*<(sys/socket|netdb|netinet|spawn)'
  # `extern {` and `extern "C" {` import symbols; `extern "C" fn` only defines one and is not matched.
  extern_pattern='extern[[:space:]]*(r?#*"[^"]*"#*[[:space:]]*)?(\{|$)'
  # Only whole-line `//` comments are dropped: a line that starts with `*` or `/*` can still hold code.
  rust_hits="$( { find core -path core/target -prune -o -type f \( -name '*.rs' -o -name '*.c' -o -name '*.h' \) -print0 | xargs -0 grep -nE "$rust_pattern"
                  find core -path core/target -prune -o -type f -name '*.rs' -print0 | xargs -0 grep -nE "$extern_pattern"
                } | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' || true)"
  if [[ -n "$rust_hits" ]]; then
    echo "Disallowed networking, process spawning, or extern import block in core/:" >&2
    echo "$rust_hits" >&2
    exit 1
  fi
  if [[ -e core/build.rs ]]; then echo "core/build.rs runs code at build time and is not allowed." >&2; exit 1; fi
fi
echo "Network check: only DownloadGate (huggingface.co) and AzureGate (Azure, Foundry engine only) can reach the network; core/src is offline"
