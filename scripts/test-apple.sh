#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# This protocol regression also runs with Command Line Tools, which omit XCTest.
FRIDAY_CHECK_DIR="$(mktemp -d -t friday-swift-check)"
trap 'rm -rf "$FRIDAY_CHECK_DIR"' EXIT
swiftc -parse-as-library \
  apps/apple/Sources/FridayKit/FridayHome.swift \
  apps/apple/Tests/FridayKitTests/FridayHomeTests.swift \
  -o "$FRIDAY_CHECK_DIR/home-check"
"$FRIDAY_CHECK_DIR/home-check"
swiftc -parse-as-library \
  apps/apple/Sources/FridayKit/Models.swift \
  apps/apple/Sources/FridayKit/SnapshotStream.swift \
  apps/apple/Tests/FridayKitTests/SnapshotStreamTests.swift \
  -o "$FRIDAY_CHECK_DIR/check"
"$FRIDAY_CHECK_DIR/check"
swiftc -parse-as-library \
  apps/apple/Sources/FridayKit/Models.swift \
  apps/apple/Sources/FridayKit/MobileChatDelivery.swift \
  apps/apple/Tests/FridayKitTests/MobileChatDeliveryTests.swift \
  -o "$FRIDAY_CHECK_DIR/mobile-chat-check"
"$FRIDAY_CHECK_DIR/mobile-chat-check"
if [[ "$(uname -s)" == "Darwin" ]]; then
  swiftc -parse-as-library \
    apps/apple/Sources/FridayKit/TaskImagePasteboard.swift \
    apps/apple/Sources/FridayKit/TaskAttachmentImport.swift \
    apps/apple/Tests/FridayKitTests/TaskImagePasteboardTests.swift \
    -o "$FRIDAY_CHECK_DIR/clipboard-check"
  "$FRIDAY_CHECK_DIR/clipboard-check"
  swiftc -parse-as-library \
    apps/apple/Sources/FridayKit/MobileVoiceInput.swift \
    apps/apple/Tests/FridayKitTests/MobileVoiceStreamingTests.swift \
    -o "$FRIDAY_CHECK_DIR/mobile-voice-check"
  "$FRIDAY_CHECK_DIR/mobile-voice-check"
fi
