#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
test_dir="$(mktemp -d -t macshot-beautify-wallpaper)"
trap 'rm -rf "$test_dir"' EXIT

cat > "$test_dir/ShaderEngineStub.swift" <<'EOF'
import Cocoa
final class BeautifyShaderEngine {
    static let shared = BeautifyShaderEngine()
    func render(shader: BeautifyShaderDef, width: Int, height: Int, grainIntensity: Float) -> CGImage? { nil }
}
EOF

swiftc -O -parse-as-library \
  -default-isolation MainActor \
  -target arm64-apple-macos13.0 \
  "$root/macshot/Model/BeautifyModels.swift" \
  "$root/macshot/Store/BeautifyWallpaperProvider.swift" \
  "$test_dir/ShaderEngineStub.swift" \
  "$root/macshot/Processors/BeautifyRenderer.swift" \
  "$root/tests/BeautifyWallpaperTests.swift" \
  -o "$test_dir/run"
"$test_dir/run" "$@"
