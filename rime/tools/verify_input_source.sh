#!/usr/bin/env bash
# Read-only check of the installed Squirrel input source (TIS + preference arrays).
# Usage: bash rime/tools/verify_input_source.sh [/path/to/Squirrel.app]
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
out="${root}/rime/.build/input-source-verify"
mkdir -p "${out}"
xcrun swiftc -swift-version 5 -module-cache-path "${root}/rime/.build/swift-module-cache" \
    "${root}/rime/tests/verify_input_source.swift" -o "${out}/verify"
"${out}/verify" "$@"
