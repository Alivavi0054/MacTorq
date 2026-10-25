#!/bin/bash
# Builds a product and prints only diagnostics (the swift-build log is very verbose).
# Usage: scripts/check.sh [product]   (default: all products)
set -o pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/clang-module-cache}"
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-/tmp/swiftpm-module-cache}"
args=(--disable-sandbox --cache-path /tmp/swiftpm-cache)
[ -n "$1" ] && args+=(--product "$1")
out=$(swift build "${args[@]}" 2>&1)
status=$?
echo "$out" | grep -E "^/.*(error|warning): " | grep -v "search path" | sed -E 's/\x1b\[[0-9;]*m//g' | sort -u | head -80
[ $status -eq 0 ] && echo "BUILD OK" || echo "BUILD FAILED"
exit $status
