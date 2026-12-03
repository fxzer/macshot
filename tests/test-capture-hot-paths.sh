#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
test_dir="$(mktemp -d -t macshot-hot-paths)"
trap 'rm -rf "$test_dir"' EXIT
swiftc -O -parse-as-library \
  "$root/macshot/Processors/CaptureRegionPixels.swift" \
  "$root/macshot/Model/AnnotationGradient.swift" \
  "$root/macshot/UI/Overlay/Rendering/Renderers/Annotation+DrawingFreeform.swift" \
  "$root/tests/CaptureHotPathTests.swift" \
  -o "$test_dir/run"
"$test_dir/run" "$@"
