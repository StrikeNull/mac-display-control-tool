#!/bin/zsh
set -euo pipefail
SCRIPT_DIR="${0:A:h}"
TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/displaybar-tests.XXXXXX")"
trap 'rm -rf "$TEST_DIR"' EXIT
swiftc \
  -swift-version 5 \
  "$SCRIPT_DIR/Sources/DisplayBar/DisplaySupport.swift" \
  "$SCRIPT_DIR/Sources/DisplayBar/DisplayPreset.swift" \
  "$SCRIPT_DIR/tests/main.swift" \
  -F /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk/System/Library/PrivateFrameworks \
  -framework AppKit -framework ColorSync -framework CoreGraphics \
  -framework CoreDisplay -framework DisplayServices -framework SkyLight \
  -o "$TEST_DIR/DisplayBarTests"
"$TEST_DIR/DisplayBarTests"
clang -Wall -Wextra "$SCRIPT_DIR/tests/hdr-helper.c" -o "$TEST_DIR/HDRHelperTests"
"$TEST_DIR/HDRHelperTests" > "$TEST_DIR/hdr-output"
tail -n 1 "$TEST_DIR/hdr-output"
clang -Wall -Wextra "$SCRIPT_DIR/tests/profile-helper.c" \
  -framework ApplicationServices -framework ColorSync -framework CoreGraphics \
  -o "$TEST_DIR/ProfileHelperTests"
"$TEST_DIR/ProfileHelperTests"
