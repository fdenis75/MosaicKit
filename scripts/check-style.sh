#!/bin/bash
set -euo pipefail
git ls-files -z -- Package.swift 'Sources/*.swift' 'SourcesWebP/*.swift' 'Tests/*.swift' 'Examples/*.swift' |
  xargs -0 xcrun swift-format format --in-place --parallel
git diff --binary -- "*.swift" > "$RUNNER_TEMP/swift-format.patch"
python3 - "$RUNNER_TEMP/swift-format.patch" <<'PYTHON'
import base64
import sys
from pathlib import Path

patch = base64.b64encode(Path(sys.argv[1]).read_bytes()).decode()
for i in range(0, len(patch), 5000):
    print(f"::notice title=Swift format patch {i // 5000}::{patch[i:i+5000]}")
sys.exit(bool(patch))
PYTHON
