#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if grep -REn --exclude-dir=Acquisition 'URLSession|URLRequest|NWConnection|NWPathMonitor|CloudKit|WKWebView|import Network|import Sparkle|https?://' Sources/CodaLocal Sources/MacOS 'Sources/iOS&iPadOS/CodaIOSApp.swift'; then
  echo 'Unexpected network-related source' >&2
  exit 1
fi
if grep -En '\.package\(|Sparkle' Package.swift; then
  echo 'Unexpected external dependency' >&2
  exit 1
fi
if grep -En 'NSAllowsArbitraryLoads|SUFeedURL|com.apple.security.network.server|icloud|ubiquity' Scripts/CodaLocal.entitlements 'Sources/iOS&iPadOS/Config/CodaIOS.entitlements' 'Sources/iOS&iPadOS/Config/Info.plist'; then
  echo 'Unexpected network permission' >&2
  exit 1
fi
if grep -REn 'AVPlayer|AVURLAsset|AVAudioPlayer|import AVFoundation' Sources/CodaLocal/Acquisition; then
  echo 'Acquisition must not perform playback' >&2
  exit 1
fi
if ! grep -q 'com.apple.security.network.client' Scripts/CodaLocal.entitlements; then
  echo 'Missing outbound client permission' >&2
  exit 1
fi
echo 'Local playback boundary and acquisition permissions checked.'
