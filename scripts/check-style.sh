#!/bin/bash
set -euo pipefail
git ls-files -z -- Package.swift 'Sources/*.swift' 'SourcesWebP/*.swift' 'Tests/*.swift' 'Examples/*.swift' |
  xargs -0 xcrun swift-format lint --parallel --strict
swiftlint lint --strict --baseline .swiftlint.baseline "$@"
