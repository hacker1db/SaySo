#!/bin/bash
# Fails if any source file other than the download gate or the Azure gate uses a networking API. SaySo's only network access is the model
# download in Sources/Transcriber.swift (DownloadGate, huggingface.co only); everything else must stay offline.
set -euo pipefail
cd "$(dirname "$0")/.."
pattern='URLSession|NWConnection|NWPathMonitor|CFSocket|CFStream|getaddrinfo|socket\(|connect\(|WKWebView|NSURLConnection|URLRequest'
hits="$(grep -nE "$pattern" Sources/*.swift | grep -vE '^Sources/(Transcriber|Foundry)\.swift:' || true)"
if [[ -n "$hits" ]]; then echo "Networking outside the download gate and Azure gate:" >&2; echo "$hits" >&2; exit 1; fi
azure="$(grep -nE "$pattern" Sources/Foundry.swift | grep -v 'AzureGate' || true)"
if [[ -n "$azure" ]]; then echo "Networking in Foundry.swift outside AzureGate:" >&2; echo "$azure" >&2; exit 1; fi
gate="$(grep -nE "$pattern" Sources/Transcriber.swift | grep -vE 'DownloadGate|URLSessionTaskDelegate|URLSessionConfiguration|func urlSession|newRequest request: URLRequest|completionHandler: @escaping \(URLRequest' || true)"
if [[ -n "$gate" ]]; then echo "Networking in Transcriber.swift outside DownloadGate:" >&2; echo "$gate" >&2; exit 1; fi
echo "Network check: only DownloadGate (huggingface.co) and AzureGate (Azure, Foundry engine only) can reach the network"
