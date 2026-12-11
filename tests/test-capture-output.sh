#!/bin/bash
set -euo pipefail

TEST_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_DIR="$(mktemp -d -t macshot-capture-output)"
trap 'rm -rf "$TEST_DIR"' EXIT

swiftc -parse-as-library -O \
  "$TEST_ROOT/macshot/Capture/ScrollCaptureAlignment.swift" \
  "$TEST_ROOT/macshot/Capture/ScrollCaptureFrameSignature.swift" \
  "$TEST_ROOT/macshot/Capture/ScrollCaptureSettlement.swift" \
  "$TEST_ROOT/macshot/Capture/ScrollCaptureStrip.swift" \
  "$TEST_ROOT/macshot/Model/FormatToken.swift" \
  "$TEST_ROOT/macshot/Processors/ImageRasterizer.swift" \
  "$TEST_ROOT/macshot/Services/FilenameFormat.swift" \
  "$TEST_ROOT/macshot/Services/FilenameTemplate.swift" \
  "$TEST_ROOT/macshot/Services/ImageSaveService.swift" \
  "$TEST_ROOT/macshot/Services/PasteboardWriter.swift" \
  "$TEST_ROOT/macshot/Services/ShareImagePreparation.swift" \
  "$TEST_ROOT/macshot/Services/TemporaryFileManager.swift" \
  "$TEST_ROOT/macshot/Services/VisionOCR.swift" \
  "$TEST_ROOT/macshot/Store/HistoryEntry.swift" \
  "$TEST_ROOT/macshot/Store/HistoryPreview.swift" \
  "$TEST_ROOT/macshot/Store/ScreenshotHistory.swift" \
  "$TEST_ROOT/macshot/UI/Windows/HistoryDragFilePromise.swift" \
  "$TEST_ROOT/tests/ScrollCaptureAlignmentTests.swift" \
  "$TEST_ROOT/tests/CaptureOutputRegressionTests.swift" \
  -o "$TEST_DIR/capture-output-tests"

TMPDIR="$TEST_DIR/" "$TEST_DIR/capture-output-tests" \
  -sharedTokenFormat same -sharedTokenFormatMigrationVersion 1 \
  -historySize 10 -keepEditableRedactionHistory NO
