#!/usr/bin/env bash
# Build the SR18 helper, build/sr18_bridge, unless it is up to date. Fetches the SDK the first time.
set -euo pipefail

cd "$(dirname "$0")"

BIN=build/sr18_bridge
if [ -x "$BIN" ] && [ -z "$(find bridge.cpp bridge.h turn.h test_turn.cpp CMakeLists.txt get_sdk.sh -newer "$BIN")" ]; then
  exit 0
fi
for t in cmake g++; do
  command -v "$t" >/dev/null || { echo "$t is required but not installed" >&2; exit 1; }
done
./get_sdk.sh
echo "building the SR18 helper"
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release >/dev/null
cmake --build build -j"$(nproc)" >build/build.log 2>&1 || { tail -20 build/build.log >&2; exit 1; }
touch "$BIN"
