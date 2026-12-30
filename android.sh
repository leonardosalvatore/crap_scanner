#!/usr/bin/env bash
# Build the viewer as an Android app, install it on the phone that is connected and start it.
#
#   ./android.sh           plays a simulated scan
#   ./android.sh --bench   measures how fast the phone draws, and prints it. Leave the phone unlocked
#   ./android.sh --wifi    switches to Wi-Fi, to free the phone's USB port for a sensor. Run it once with
#                          the cable in, and again after the phone restarts
#   ./android.sh --bench --rendering-method gl_compatibility    the same with other engine options
#
# Needs USB debugging on the phone, and the Android SDK set in Godot's editor settings along with
# its export templates (Editor > Manage Export Templates).
set -euo pipefail

cd "$(dirname "$0")/godot"

APP=org.crapscanner.viewer
APK=$PWD/build/scanner.apk
DATA=$PWD/build/bench
command -v adb >/dev/null || { echo "adb is required but not installed" >&2; exit 1; }
# With both the cable and Wi-Fi there, adb has to be told which. ANDROID_SERIAL can also be set by hand.
export ANDROID_SERIAL="${ANDROID_SERIAL:-$(adb devices | awk '$2 == "device" { print $1; exit }')}"
[ "$(adb get-state 2>/dev/null)" = device ] || { echo "no phone found: connect one with USB debugging on" >&2; exit 1; }

if [ "${1:-}" = "--wifi" ]; then
  IP=$(adb shell ip -f inet addr show wlan0 | awk '$1 == "inet" { sub("/.*", "", $2); print $2 }')
  [ -n "$IP" ] || { echo "the phone is not on Wi-Fi" >&2; exit 1; }
  adb tcpip 5555
  sleep 2
  adb connect "$IP:5555"
  echo "unplug the cable, ./android.sh goes over Wi-Fi now. To go back: adb -s $IP:5555 usb"
  exit
fi

BENCH=0
if [ "${1:-}" = "--bench" ]; then BENCH=1; shift; fi

./get_godot.sh
mkdir -p build
if [ "$BENCH" = 1 ] && [ ! -f "$DATA/done" ]; then
  ../sr18/build.sh  # one of the scans comes from its simulation
  echo "simulating the scans to measure with"
  ./godot --headless --path src -s tests/bench_data.gd -- "$DATA"
  touch "$DATA/done"
fi
./godot --headless --path src --import >build/export.log 2>&1 || true
rm -f "$APK"
./godot --headless --path src --export-debug Android "$APK" >>build/export.log 2>&1 || true
[ -f "$APK" ] || { tail -20 build/export.log >&2; exit 1; }
adb install -r "$APK"

adb shell am force-stop "$APP"
adb shell run-as "$APP" rm -rf files/bench
if [ "$BENCH" = 1 ]; then
  tar -C build -cf - bench | adb shell "run-as $APP sh -c 'mkdir -p files && tar -C files -xf -'"
fi
ARGS=()
if [ $# -gt 0 ]; then ARGS=(--esa command_line_params "$(IFS=,; echo "$*")"); fi
adb logcat -c
adb shell am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -p "$APP" "${ARGS[@]}"
if [ "$BENCH" = 1 ]; then
  # Until it says that it is done, or is gone: too much to draw can crash the graphics driver
  adb logcat -v raw -s godot >build/bench.log &
  LOG=$!
  trap 'kill $LOG 2>/dev/null || true' EXIT
  sleep 3
  while adb shell pidof "$APP" >/dev/null && ! grep -q 'BENCH done' build/bench.log; do sleep 2; done
  sleep 1
  grep -E '^BENCH|SCRIPT ERROR|device was lost' build/bench.log || true
  grep -q 'BENCH done' build/bench.log || echo "the app ended early, see godot/build/bench.log" >&2
  adb shell run-as "$APP" rm -rf files/bench
fi
