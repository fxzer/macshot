#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
test_dir="$(mktemp -d -t macshot-image-transform)"
trap 'python3 -c "import shutil, sys; shutil.rmtree(sys.argv[1])" "$test_dir"' EXIT

swiftc -O -parse-as-library \
  "$root/macshot/Processors/ImageRasterizer.swift" \
  "$root/macshot/UI/Overlay/Editing/UndoEntry.swift" \
  "$root/macshot/UI/Overlay/Editing/OverlayView+ImageTransforms.swift" \
  "$root/macshot/UI/Overlay/Editing/OverlayView+UndoRedo.swift" \
  "$root/tests/EditorImageTransformTests.swift" \
  -o "$test_dir/run"
"$test_dir/run"
