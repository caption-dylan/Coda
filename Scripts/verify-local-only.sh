#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if grep -REn 'URLSession|URLRequest|NWConnection|NWPathMonitor|CloudKit|WKWebView|import Network|import Sparkle|https?://' Sources/CodaLocal Sources/MacOS 'Sources/iOS&iPadOS/CodaIOSApp.swift'; then
  echo 'Unexpected network-related source' >&2
  exit 1
fi
if grep -En '\.package\(|Sparkle' Package.swift; then
  echo 'Unexpected external dependency' >&2
  exit 1
fi
if grep -En 'NSAllowsArbitraryLoads|SUFeedURL|com.apple.security.network|icloud|ubiquity' Scripts/CodaLocal.entitlements 'Sources/iOS&iPadOS/Config/CodaIOS.entitlements' 'Sources/iOS&iPadOS/Config/Info.plist'; then
  echo 'Unexpected network permission' >&2
  exit 1
fi
echo 'Local-only source/dependency/entitlement checks passed.'
