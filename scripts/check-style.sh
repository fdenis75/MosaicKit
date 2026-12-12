#!/bin/bash
set -euo pipefail

format_status=0
git ls-files -z -- Package.swift 'Sources/*.swift' 'SourcesWebP/*.swift' 'Tests/*.swift' 'Examples/*.swift' |
  xargs -0 xcrun swift-format lint --parallel --strict > "$RUNNER_TEMP/format-findings.txt" 2>&1 || format_status=$?
python3 - "$RUNNER_TEMP/format-findings.txt" 1>&2 <<'PYTHON'
import re
import sys
from pathlib import Path

rules = re.compile(r"^(/[A-Za-z0-9_./+-]+\.swift|[A-Za-z0-9_./+-]+\.swift):(\d+):(\d+): (?:warning|error): (.*)$")
for line in Path(sys.argv[1]).read_text(errors="replace").splitlines():
    match = rules.match(line)
    if match:
        path, number, col, message = match.groups()
        print(f"::notice file={path},line={number},col={col}::{message[:300]}")
PYTHON
exit "$format_status"
