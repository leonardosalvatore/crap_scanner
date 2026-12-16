#!/usr/bin/env bash
# Run the point cloud viewer, downloading the engine first if needed.
#
#   ./run.sh      run the viewer
#   ./run.sh -e   open the project in the Godot editor instead
#   ./run.sh --sim   play a simulated scan, no scanner needed
set -euo pipefail

cd "$(dirname "$0")/godot"

./get_godot.sh

if [ "${1:-}" = "-e" ]; then
  exec ./godot -e --path src
fi
if [ "${1:-}" = "--sim" ]; then
  exec ./godot --path src -s tests/demo.gd
fi
exec ./godot --path src
