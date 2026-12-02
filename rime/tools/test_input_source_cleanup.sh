#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
out="${root}/rime/.build/input-source-cleanup"
mkdir -p "${out}"
xcrun swiftc -swift-version 5 -parse-as-library -DINPUT_SOURCE_CLEANUP_TEST \
    -module-cache-path "${root}/rime/.build/swift-module-cache" \
    "${root}/rime/native/installer/InputSourceCleanup.swift" "${root}/rime/tests/input_source_cleanup_test.swift" \
    -o "${out}/tests"
"${out}/tests"
