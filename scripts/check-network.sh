#!/bin/bash
# Fails if any source file other than the download gate uses a networking API. SaySo's only network access is the model
# download in Sources/Transcriber.swift (DownloadGate, huggingface.co only); everything else must stay offline.
set -euo pipefail
cd "$(dirname "$0")/.."
pattern='URLSession|NWConnection|NWPathMonitor|CFSocket|CFStream|getaddrinfo|socket\(|connect\(|WKWebView|NSURLConnection|URLRequest'
hits="$(grep -nE "$pattern" Sources/*.swift | grep -v '^Sources/Transcriber.swift:' || true)"
if [[ -n "$hits" ]]; then echo "Networking outside the download gate:" >&2; echo "$hits" >&2; exit 1; fi
gate="$(grep -nE "$pattern" Sources/Transcriber.swift | grep -vE 'DownloadGate|URLSessionTaskDelegate|URLSessionConfiguration|func urlSession|newRequest request: URLRequest|completionHandler: @escaping \(URLRequest' || true)"
if [[ -n "$gate" ]]; then echo "Networking in Transcriber.swift outside DownloadGate:" >&2; echo "$gate" >&2; exit 1; fi
echo "Network check: only DownloadGate (huggingface.co) can reach the network"
