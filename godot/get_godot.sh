#!/usr/bin/env bash
# Download the latest stable Godot 4 for Linux x86_64 into this directory.
#
#   ./get_godot.sh          download unless ./godot already works
#   ./get_godot.sh --force  download again, replacing what is here
#
# The binary and the zip are gitignored; only this script is versioned.
set -euo pipefail

cd "$(dirname "$0")"

FORCE=0
[ "${1:-}" = "--force" ] && FORCE=1

if [ "$FORCE" = 0 ] && [ -x ./godot ]; then
  echo "godot already here: $(./godot --version 2>/dev/null | head -1)"
  exit 0
fi

for t in curl unzip; do
  command -v "$t" >/dev/null || { echo "$t is required but not installed" >&2; exit 1; }
done

API=https://api.github.com/repos/godotengine/godot/releases/latest
echo "querying $API"
JSON=$(curl -fsSL -H 'Accept: application/vnd.github+json' "$API")

# The release carries one asset per platform. We want the plain editor build:
# Godot_v<version>_linux.x86_64.zip, not the _mono_ (C#) or export-template ones.
pick_asset() {
  if command -v python3 >/dev/null; then
    python3 -c '
import json, re, sys
rel = json.load(sys.stdin)
for a in rel["assets"]:
    n = a["name"]
    if re.fullmatch(r"Godot_v.*_linux\.x86_64\.zip", n) and "mono" not in n:
        print(a["browser_download_url"])
        break
' <<<"$JSON"
  else
    grep -o 'https://[^"]*_linux\.x86_64\.zip' <<<"$JSON" | grep -v mono | head -1
  fi
}

URL=$(pick_asset)
[ -n "$URL" ] || { echo "no linux.x86_64 asset in the latest release" >&2; exit 1; }

ZIP=${URL##*/}
echo "downloading $ZIP"
curl -fL --progress-bar -o "$ZIP" "$URL"

rm -f Godot_v*.x86_64
unzip -o -q "$ZIP"
rm -f "$ZIP"

BIN=$(ls -1 Godot_v*.x86_64 2>/dev/null | head -1)
[ -n "$BIN" ] || { echo "the zip did not contain a Godot_v*.x86_64 binary" >&2; exit 1; }
chmod +x "$BIN"
ln -sfn "$BIN" godot

echo "installed $(./godot --version 2>/dev/null | head -1) as godot/$BIN"
