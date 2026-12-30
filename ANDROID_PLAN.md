# The viewer on Android

**Goal:** one app for a phone that shows the NOVA 20 or the SR18 live over a USB-C cable. The Linux viewer stays as it is.

**Phone:** Pixel 6a, Android 17. Reworked on 30 December 2026, after measuring on it.

## What the measurements say
60 frames per second leaves 16.7 ms per frame. `./android.sh --bench` prints all of this again. "Before" is step 1, "now" is after step 2.

| On screen | Graphics time before | Now | Frames per second before | Now |
|---|---|---|---|---|
| NOVA 20 surface, depth shading and glow | 8-9 ms | 8.5 ms | 60 | 60 |
| Dots, 400,000 | 10-12 ms | 12 ms | 30-60 | 60 |
| Voxels, 100,000 | 19-21 ms | 12 ms | 30 | 56 |
| Voxels, 200,000 | 33-37 ms | 18 ms | 20-25 | 44 |
| Voxels, 400,000 | **driver crashed** | 37 ms | - | 24 |
| SR18 surface, depth shading and glow | 7 ms | 6 ms | 60 | 60 |
| SR18 voxels, gaps filled | 23 ms | 9 ms | 30 | 60 |
| The same with depth shading and glow | 26 ms | 14-15 ms | 30 | 46-54 |

- **The number of cubes is what costs**, not the pixels. Depth shading and glow stay on.
- **NOVA 20 on the processor is fine.** The surface takes in 2,000-2,400 points per second; the simulated scan brings about 120.
- **SR18 on the processor:** taking in a turn needs 8-10 ms, five times a second. That can cost a frame, so it moves off the main thread.

## Steps
1. **App without a sensor. Done**, checked by Leonardo: look, sharpness, buttons and two fingers.
2. **Lighter voxels. Done**, and Leonardo checked that Linux still looks right.
   - The SR18 helper puts the lines that get cubes first, and only those are sent to the graphics chip.
   - Only the three sides of a cube that face the camera are drawn.
   - On Android at most 200,000 points are kept. Then the viewer says it is full.
   - Godot no longer drops to 30 frames per second by itself after a hiccup.
   - The aim of 14 ms with everything on was just missed. Sorting the lines by how many cubes they need could still save some.
3. **USB plugin. Done.**
   - `android/usb_serial` is the plugin, on top of `usb-serial-for-android`. It finds devices, asks permission, reads ahead, writes, and notices unplugging. `android.sh` builds it.
   - `usb_port.gd` has the same methods as `SerialPort`, and the NOVA 20 already uses it on Android. That is most of step 5, but not tried with the scanner yet.
   - Debugging over Wi-Fi: `./android.sh --wifi`, once, with the cable still in.
   - `./android.sh --usb-test` listens to the SR18 and counts what is missing. **Measured: 268 kB/s for 20 seconds, 60,044 packets with points, none missing.** The SR18 sent them without a start command.
4. **SR18 live. Works**, checked by Leonardo with the real sensor.
   - `bridge.cpp` and Benewake's SDK are a library in the plugin. The SDK's code is unchanged: it is handed pipes that the plugin fills from the USB ports.
   - `sr18_usb_port.gd` has the same methods as `Sr18Port`. `./android.sh --sim sr18` simulates one.
   - `./android.sh --live` connects and prints how it does. **Measured, 12 s per view: 55-58 frames per second, 5 turns per second, no data lost.** The SDK needs about a third of one processor core.
   - Turns are decoded on a thread (`decoder.gd`). **Frames that came late in 12 s: dots 41 before, 6 now; voxels 56, now 19; surface 31, now 20.** 58-60 frames per second.
   - Not yet tried on the phone: **Latest turn only** off. Points are then added bit by bit, and the surface is only worked out while it is shown.
5. **NOVA 20 live. Skipped for now.** A new port class with the same methods as `SerialPort`. The firmware stays the same.
6. **Touch and layout. Works**; Leonardo tried the button that folds the panel. Everything in the panel is at least 40 units high, the panel scrolls from on top of buttons, folds away, and keeps clear of the camera's hole. All in `phone.gd`; the desktop layout is as it was.
7. **Everyday use. Works**: leaving, coming back and the screen staying on were tested with the live SR18, the back button was not. The screen stays on while connected or playing. Leaving the app stops the sensor and coming back starts it again. The back button stops the sensor before it closes the app.
8. **README** for the Android app.

## Before publishing on the Play Store
Postponed until then by Leonardo, on 30 December 2026.
- **Benewake's permission** to distribute their SDK inside the app. I found no licence, so without it the SR18 part cannot be published. Worth asking early: everything else depends on the answer.
- **Ten-minute test** with each sensor: frame time, lost data and heat.
- NOVA 20 live (step 5), or leave it out of the first version.
- A release build signed with a key of its own, as an app bundle. So far it is a debug build.
- The final name, app id and icon. The id `org.crapscanner.viewer` cannot be changed once published.
- Leave the test tools out of the app, and try it on other phones: only the Pixel 6a has been used.
- Check what the Play Store asks for at that time: privacy statement, target Android version, testing period.

## Checks
- All current tests still pass on Linux after every step, plus new ones for the Android port class with made-up data.
- `./android.sh --bench` after every step that changes drawing.
- On the phone I only read text. You judge the picture.

## Risks
- **Heat:** the measurements last about a minute. A phone slows down when it gets hot, so the test before publishing runs for longer.
- **SR18 over a longer time:** so far no loss while drawing, but only for about 40 seconds. The ten-minute test before publishing will tell.
- **USB cable:** the first one gave no connection at all, a second one works.
- **Power:** the SR18 keeps its own 12-16 V supply. The phone may have to power the NOVA 20 scanner, which drains its battery.
- **SDK licence:** I found none, so keep an app with the SDK inside on your own devices until Benewake agrees to more.

## Decided
- SR18 before NOVA 20: it is the one that will be connected to the phone.
- Debugging over Wi-Fi once the sensor has the USB port. Phone and laptop are on the same network.
- Landscape only to start with, unless Leonardo says otherwise.

## Not included
iPhone, Bluetooth or Wi-Fi to the sensor, and using the phone's own camera or motion sensors.
