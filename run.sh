#!/usr/bin/env bash
# Run the point cloud viewer, downloading the engine first if needed.
#
#   ./run.sh      run the viewer
#   ./run.sh -e   open the project in the Godot editor instead
#   ./run.sh --sim   play a simulated scan, no scanner needed
#   ./run.sh --sim sr18   the same with a simulated SR18
set -euo pipefail

cd "$(dirname "$0")/godot"

./get_godot.sh

if [ "${1:-}" = "-e" ]; then
  exec ./godot -e --path src
fi
if [ "${1:-}" = "--sim" ]; then
  if [ "${2:-}" = "sr18" ]; then ../sr18/build.sh; fi  # its simulation runs through the helper
  exec ./godot --path src -s tests/demo.gd -- "${2:-nova20}"
fi
# The SR18 needs a helper of its own. The NOVA 20 does without, so carry on if it cannot be built.
../sr18/build.sh || echo "no SR18 support this time, see above. The NOVA 20 works without it." >&2
exec ./godot --path src
