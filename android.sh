#!/usr/bin/env bash
# Build the viewer as an Android app, install it on the phone that is connected and start it.
#
#   ./android.sh           the viewer, for a sensor on the phone's USB port
#   ./android.sh --sim     plays a simulated scan
#   ./android.sh --sim sr18   the same with a simulated SR18
#   ./android.sh --live    connects to the SR18 and prints how well the phone keeps up
#   ./android.sh --usb-test    counts what the phone misses of the SR18's data. Only listens
#   ./android.sh --bench   measures how fast the phone draws, and prints it. Leave the phone unlocked
#   ./android.sh --wifi    switches to Wi-Fi, to free the phone's USB port for a sensor. Run it once with
#                          the cable in, and again after the phone restarts
#   ./android.sh --bench --rendering-method gl_compatibility    the same with other engine options
#
# Needs USB debugging on the phone, and the Android SDK set in Godot's editor settings along with
# its export templates (Editor > Manage Export Templates).
set -euo pipefail

cd "$(dirname "$0")/godot"

mkdir -p build
exec 9>build/lock
flock -n 9 || { echo "android.sh is already running" >&2; exit 1; }

APP=org.crapscanner.viewer
APK=$PWD/build/scanner.apk
DATA=$PWD/build/bench
# Godot stops adb when it is done, which would drop a phone on Wi-Fi. So it gets one of its own.
godot() { ANDROID_ADB_SERVER_PORT=5038 ./godot "$@" 9>&-; }
adb() { command adb "$@" 9>&-; }
type -P adb >/dev/null || { echo "adb is required but not installed" >&2; exit 1; }
# With both the cable and Wi-Fi there, adb has to be told which. ANDROID_SERIAL can also be set by hand.
if [ -f build/phone ] && ! adb devices | grep -q 'device$'; then timeout 10 adb connect "$(cat build/phone)" || true; fi
export ANDROID_SERIAL="${ANDROID_SERIAL:-$(adb devices | awk '$2 == "device" { print $1; exit }')}"
[ "$(adb get-state 2>/dev/null)" = device ] || { echo "no phone found: connect one with USB debugging on" >&2; exit 1; }

if [ "${1:-}" = "--wifi" ]; then
  IP=$(adb shell ip -f inet addr show wlan0 | awk '$1 == "inet" { sub("/.*", "", $2); print $2 }')
  [ -n "$IP" ] || { echo "the phone is not on Wi-Fi" >&2; exit 1; }
  adb tcpip 5555
  sleep 2
  adb connect "$IP:5555"
  mkdir -p build
  echo "$IP:5555" >build/phone
  echo "unplug the cable, ./android.sh goes over Wi-Fi now. To go back: adb -s $IP:5555 usb"
  exit
fi

BENCH=0
MODE=
WHAT=
case "${1:-}" in --sim|--usb-test|--live) MODE=${1#--}; shift ;; esac
if [ "$MODE" = sim ] && [ "${1:-}" = sr18 ]; then WHAT=sr18; shift; fi
if [ "${1:-}" = "--bench" ]; then BENCH=1; shift; fi

./get_godot.sh
mkdir -p build
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Android/Sdk}"

# The USB plugin, see android/usb_serial. The first time this downloads what Gradle needs.
../sr18/get_sdk.sh  # the SR18's part is built into the plugin
PLUGIN=$PWD/../android/usb_serial
AAR=$PWD/src/addons/usb_serial/usb_serial.aar
if [ ! -f "$AAR" ] || [ -n "$(find "$PLUGIN/src" "$PLUGIN/build.gradle" ../sr18/*.cpp ../sr18/*.h -newer "$AAR")" ]; then
  echo "building the USB plugin"
  (cd "$PLUGIN" && ./gradlew --console=plain assembleRelease) >build/plugin.log 2>&1 || { tail -30 build/plugin.log >&2; exit 1; }
  cp "$PLUGIN/build/outputs/aar/usb_serial-release.aar" "$AAR"
fi
if [ "$BENCH" = 1 ] && [ ! -f "$DATA/done" ]; then
  ../sr18/build.sh  # one of the scans comes from its simulation
  echo "simulating the scans to measure with"
  godot --headless --path src -s tests/bench_data.gd -- "$DATA"
  touch "$DATA/done"
fi
godot --headless --path src --import >build/export.log 2>&1 || true
rm -f "$APK"
godot --headless --path src --install-android-build-template --export-debug Android "$APK" >>build/export.log 2>&1 || true
[ -f "$APK" ] || { tail -20 build/export.log >&2; exit 1; }
adb install -r "$APK"

adb shell am force-stop "$APP"
adb shell run-as "$APP" rm -rf files/bench files/sim files/usb-test files/live
if [ -n "$MODE" ]; then adb shell "run-as $APP sh -c 'mkdir -p files && echo $WHAT >files/$MODE'"; fi
if [ "$BENCH" = 1 ]; then
  tar -C build -cf - bench | adb shell "run-as $APP sh -c 'mkdir -p files && tar -C files -xf -'"
fi
ARGS=()
if [ $# -gt 0 ]; then ARGS=(--esa command_line_params "$(IFS=,; echo "$*")"); fi
adb shell am force-stop "$APP"  # again: it may have been opened by hand meanwhile
adb logcat -c
adb shell am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -p "$APP" "${ARGS[@]}"
if [ "$BENCH" = 1 ] || [ "$MODE" = usb-test ] || [ "$MODE" = live ]; then
  # Until it says that it is done, or is gone: too much to draw can crash the graphics driver
  adb logcat -v raw -s godot >build/bench.log &
  LOG=$!
  trap 'kill $LOG 2>/dev/null || true' EXIT
  sleep 3
  while adb shell pidof "$APP" >/dev/null && ! grep -q 'BENCH done' build/bench.log; do sleep 2; done
  sleep 1
  grep -E '^BENCH|SCRIPT ERROR|device was lost' build/bench.log | sed 's/^BENCH //' || true
  grep -q 'BENCH done' build/bench.log || echo "the app ended early, see godot/build/bench.log" >&2
  adb shell run-as "$APP" rm -rf files/bench files/usb-test files/live
  if [ "$MODE" = usb-test ]; then
    adb exec-out run-as "$APP" cat files/sr18_raw.bin >build/sr18_raw.bin 2>/dev/null || true
  fi
fi
