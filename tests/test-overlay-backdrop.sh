#!/bin/bash
set -euo pipefail

BACKDROP_TEST_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BACKDROP_TEST_TMP="$(mktemp -d -t macshot-overlay-backdrop)"
trap 'rm -rf "$BACKDROP_TEST_TMP"' EXIT

swiftc -O -parse-as-library -default-isolation MainActor \
    "$BACKDROP_TEST_ROOT/macshot/UI/Overlay/Rendering/OverlayBackdropView.swift" \
    "$BACKDROP_TEST_ROOT/tests/OverlayBackdropTests.swift" \
    -o "$BACKDROP_TEST_TMP/overlay-backdrop-tests"
"$BACKDROP_TEST_TMP/overlay-backdrop-tests"
