#!/usr/bin/env bash
# Compile and flash any sketch in this repo with the board settings it expects.
#
#   ./flash.sh                     compile + upload nova20_cloud
#   ./flash.sh nova20_diag         ... a different sketch
#   ./flash.sh -m nova20_diag      ... and open the serial monitor afterwards
#   ./flash.sh -c                  compile only, don't touch the board
#   ./flash.sh -p /dev/ttyACM0     force the port instead of detecting it
#
# ARDUINO_CLI=/path/to/arduino-cli overrides the search for the tool.
set -euo pipefail

cd "$(dirname "$0")"

FQBN=esp32:esp32:esp32s3:CDCOnBoot=cdc,PSRAM=opi,FlashSize=16M,PartitionScheme=default_8MB
BAUD=115200
SKETCH=nova20_cloud
PORT=
MONITOR=0
COMPILE_ONLY=0

while getopts ":cmp:h" opt; do
  case $opt in
    c) COMPILE_ONLY=1 ;;
    m) MONITOR=1 ;;
    p) PORT=$OPTARG ;;
    h) sed -n '2,9p' "$0" | cut -c3-; exit 0 ;;
    *) echo "unknown option -$OPTARG (try -h)" >&2; exit 2 ;;
  esac
done
shift $((OPTIND - 1))
[ $# -gt 0 ] && SKETCH=$1

[ -d "sketches/$SKETCH" ] || { echo "no such sketch: sketches/$SKETCH" >&2; ls sketches >&2; exit 2; }

# The tool. Not always on PATH: the Arduino IDE and App Lab ship their own copy, and both use
# the standard ~/.arduino15 data directory, so a bundled one finds the installed ESP32 core.
find_cli() {
  [ -n "${ARDUINO_CLI:-}" ] && { echo "$ARDUINO_CLI"; return; }
  command -v arduino-cli 2>/dev/null && return
  local c
  for c in \
    "$HOME/.local/share/arduino_applab_workspace/resources/arduino/arduino-cli/arduino-cli" \
    "$HOME/.arduinoIDE/arduino-cli" \
    /usr/local/bin/arduino-cli \
    /opt/arduino-cli/arduino-cli
  do
    [ -x "$c" ] && { echo "$c"; return; }
  done
  return 1
}

CLI=$(find_cli) || {
  echo "arduino-cli not found. Install it, or point ARDUINO_CLI at a copy:" >&2
  echo "  https://arduino.github.io/arduino-cli/latest/installation/" >&2
  exit 1
}

# The port the board is on. Other USB serial devices are common, so trust the core the CLI
# reports rather than picking the first /dev/ttyACM*.
find_port() {
  local listing hits
  listing=$("$CLI" board list)
  hits=$(echo "$listing" | awk '/esp32:esp32/ {print $1}')
  [ "$(echo "$hits" | grep -c .)" = 1 ] && { echo "$hits"; return; }
  echo "could not identify the board's port. Pass it with -p. Ports seen:" >&2
  echo "$listing" >&2
  # A board sitting in bootloader mode reports no core, so it won't be matched above.
  echo "(a board held in bootloader mode shows up as Unknown)" >&2
  return 1
}

echo "cli    $CLI"
echo "sketch $SKETCH"

"$CLI" compile --fqbn "$FQBN" --libraries libraries "sketches/$SKETCH"
[ "$COMPILE_ONLY" = 1 ] && exit 0

[ -n "$PORT" ] || PORT=$(find_port)
echo "port   $PORT"
"$CLI" upload --fqbn "$FQBN" -p "$PORT" "sketches/$SKETCH"

# Uploading resets the board, which re-enumerates the USB CDC port.
[ "$MONITOR" = 1 ] && { sleep 2; exec "$CLI" monitor -p "$PORT" -c "baudrate=$BAUD"; }
exit 0
