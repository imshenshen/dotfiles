#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
out="${root}/rime/.build/input-source-cleanup"
mkdir -p "${out}"
for arch in arm64 x86_64; do
    xcrun swiftc -swift-version 5 -parse-as-library -O -target "${arch}-apple-macos13.0" \
        -module-cache-path "${root}/rime/.build/swift-module-cache" \
        "${root}/rime/native/installer/InputSourceCleanup.swift" -o "${out}/cleanup-${arch}"
done
lipo -create "${out}/cleanup-arm64" "${out}/cleanup-x86_64" -output "${out}/InputSourceCleanup"
printf '%s\n' "${out}/InputSourceCleanup"
