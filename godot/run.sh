#!/usr/bin/env bash
# Run the point cloud viewer, downloading the engine first if needed.
#
#   ./run.sh      run the viewer
#   ./run.sh -e   open the project in the Godot editor instead
set -euo pipefail

cd "$(dirname "$0")"

./get_godot.sh

if [ "${1:-}" = "-e" ]; then
  exec ./godot -e --path src
fi
exec ./godot --path src
