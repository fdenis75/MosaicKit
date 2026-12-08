#!/bin/bash
# Build the published modules and type-check the first example as a Swift 6 client.
set -euo pipefail
out=${1:?Pass an absolute output directory}
mkdir -p "$out"
for scheme in MosaicKit MosaicKitWebP; do
  for platform in macOS 'iOS Simulator'; do
    xcodebuild docbuild -scheme "$scheme" -destination "generic/platform=$platform" \
      -derivedDataPath "$out/build" ONLY_ACTIVE_ARCH=YES \
      > "$out/$scheme-$platform.log" 2>&1 || { tail -100 "$out/$scheme-$platform.log"; exit 1; }
    config=Debug
    suffix=macos
    if [[ "$platform" == "iOS Simulator" ]]; then
      config=Debug-iphonesimulator
      suffix=ios-simulator
    fi
    graph=$(find "$out/build/Build/Intermediates.noindex" -path "*/$config/*/symbol-graph/swift/*-apple-$suffix/$scheme.symbols.json" -print -quit)
    test -n "$graph"
    catalog="Sources/MosaicKit.docc"
    if [[ "$scheme" == MosaicKitWebP ]]; then catalog="SourcesWebP/MosaicKitWebP.docc"; fi
    xcrun docc convert "$catalog" --additional-symbol-graph-dir "$(dirname "$graph")" \
      --output-dir "$out/$scheme-$suffix.doccarchive" --warnings-as-errors \
      --experimental-documentation-coverage --diagnostics-file "$out/$scheme-$suffix.json"
  done
done
products="$out/build/Build/Products/Debug"
test -d "$products/MosaicKitWebP.doccarchive"
python3 - "$out/QuickStart.swift" <<'PY'
from pathlib import Path
import re
import sys
guide = Path("Sources/MosaicKit.docc/Articles/QuickStart.md").read_text()
parts = []
for step in (2, 3):
    section = guide.split(f"## Step {step}: ", 1)[1].split("\n## ", 1)[0]
    parts.append(re.search(r"```swift\n(.*?)\n```", section, re.S)[1])
Path(sys.argv[1]).write_text("\n".join(parts) + "\n")
PY
xcrun swiftc -typecheck -swift-version 6 -target "$(uname -m)-apple-macos26.0" \
  -I "$products" "$out/QuickStart.swift"
