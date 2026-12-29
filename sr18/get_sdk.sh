#!/usr/bin/env bash
# Download Benewake's SR18 SDK 2.1.7 from their public repository into sr18/sdk, which git ignores.
#   https://github.com/BenewakeTechnology/SR18
# The commit and the checksum are fixed, so what gets built is what was tested.
set -euo pipefail

cd "$(dirname "$0")"

COMMIT=09f9d8b5b7da7cb8aafb35830d3a7154946ccf60
SHA=161ca9561db9692669885a6d76a96f0d6bd5b1e7562ef159a8feb1f4de72845f
URL=https://raw.githubusercontent.com/BenewakeTechnology/SR18/$COMMIT/SR18%20Benewake%20LiDAR/SR18_SDK_v2.1.7_20260814_224339.zip

[ -f sdk/include/sr18_lidar_driver.h ] && exit 0

for t in curl unzip sha256sum; do
  command -v "$t" >/dev/null || { echo "$t is required but not installed" >&2; exit 1; }
done

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
echo "downloading Benewake's SR18 SDK 2.1.7"
curl -fsSL -o "$TMP/sdk.zip" "$URL"
echo "$SHA  $TMP/sdk.zip" | sha256sum -c --quiet
# The zip was made on Windows. unzip puts its backslashes right, but reports that as exit code 1.
unzip -q -o "$TMP/sdk.zip" -d "$TMP/out" 2>/dev/null || [ $? -eq 1 ]
rm -rf sdk
mv "$TMP"/out/SR18_SDK_* sdk
