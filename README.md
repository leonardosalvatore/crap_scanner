# crap_scanner: a handheld LiDAR point-cloud scanner

Build a handheld 3D scanner from a Waveshare **ESP32-S3-Touch-AMOLED-1.8** board and a
**Benewake NOVA 20** solid-state line LiDAR. The ESP32 reads the 20 LiDAR channels over UART,
uses the board's IMU to work out where each ray is pointing, and draws a live 3D point cloud on
the AMOLED screen. It can also stream the cloud over USB to a **Godot desktop viewer** that keeps
the whole session and renders it as dots, voxels or shaded triangles. The viewer also takes a
**Benewake SR18**, a 360° LiDAR that plugs straight into the PC.

**Online demos:** https://www.youtube.com/shorts/PyxGydQC7p0

This README is a step-by-step tutorial: wire it, install the tools, test each part on its own,
configure, flash, calibrate, scan, tune, and view it on a desktop.

---

## 1. What you need

**Hardware**

| Part | Notes |
|---|---|
| Waveshare ESP32-S3-Touch-AMOLED-1.8 | ESP32-S3, 16 MB flash, 8 MB OPI PSRAM, 368×448 AMOLED, FT3168 touch, QMI8658 IMU |
| Benewake NOVA 20 | 20 channels over a 40° fan, 3.3 V UART at 921600 baud, 5 V supply |
| USB-C cable | Power, flashing and serial log |
| 4 jumper wires | Sensor to board |
| A ruler | Only for testing position tracking (step 9) |

**Software**

- [`arduino-cli`](https://arduino.github.io/arduino-cli/) (tested with 1.6.0). The Arduino IDE
  works too if you set the same board options.
- [ESP32 Arduino core](https://github.com/espressif/arduino-esp32) **3.x** (tested with 3.2.0).
- Python 3 is optional, for logging and analysing serial data.

---

## 2. Wire the sensor

| NOVA 20 | Board |
|---|---|
| VCC | VBUS (5 V) |
| GND | GND |
| TX (green) | **IO17** (ESP32 RX) |
| RX (white) | **IO18** (ESP32 TX) |
| TOF_EN | leave unconnected |

Mount the sensor on the board's **top edge** (the short edge the IMU's +X axis points out of),
looking away from you when you hold the board screen-up. Write down roughly where the sensor's
optical centre sits relative to the middle of the board: forward, below and left/right. You
need those numbers in step 5.

---

## 3. Install the tools and get the code

```bash
# ESP32 core
arduino-cli core update-index \
  --additional-urls https://espressif.github.io/arduino-esp32/package_esp32_index.json
arduino-cli core install esp32:esp32 \
  --additional-urls https://espressif.github.io/arduino-esp32/package_esp32_index.json

# this repo
git clone https://github.com/leonardosalvatore/crap_scanner
cd crap_scanner
```

The repository layout is:

```
sketches/     one folder per Arduino sketch
libraries/    the libraries the sketches need (vendored, nothing else to install)
flash.sh      build and upload a sketch
```

Every sketch is built with the same board settings and the bundled libraries, so `flash.sh`
has them baked in. It also finds the board's port by itself, and falls back to the `arduino-cli`
bundled with the Arduino IDE or App Lab when there is none on your `PATH`:

```bash
./flash.sh                     # compile + upload nova20_cloud
./flash.sh nova20_diag         # ... a different sketch
./flash.sh -m nova20_diag      # ... and open the serial monitor afterwards
./flash.sh -c                  # compile only, don't touch the board
./flash.sh -p /dev/ttyACM0     # force the port instead of detecting it
```

The equivalent by hand, if you'd rather not use the script:

```bash
FQBN=esp32:esp32:esp32s3:CDCOnBoot=cdc,PSRAM=opi,FlashSize=16M,PartitionScheme=default_8MB
arduino-cli board list          # find the port; the examples below use /dev/ttyACM0

arduino-cli compile --fqbn $FQBN --libraries libraries sketches/<name>
arduino-cli upload  --fqbn $FQBN -p /dev/ttyACM0 sketches/<name>
arduino-cli monitor -p /dev/ttyACM0 -c baudrate=115200
```

---

## 4. Test each part on its own

Before building the full scanner, check the sensor link and the IMU separately with three small
sketches. Each one prints to the serial monitor.

### 4a. Is the sensor talking at all? `nova20_diag`

This sketch cycles through common baud rates, counts bytes and `0x59 0x59` frame headers, and
dumps the first bytes in hex. **Expect** lots of headers at **921600**. If every rate shows
0 bytes, check power and the TX/RX wires: sensor TX must go to IO17.

### 4b. Are the frames valid? `nova20_test`

This sketch parses the NOVA 20's 9-byte frames and prints one line per channel:

```
ch7 dist=1234 mm peak=812 temp=31
[stat] bytes=184320 ok=20480 bad=0
```

**Expect** channels `ch0` to `ch19`, distances that change when you move your hand in front of
the sensor, and `bad=0` or close to it.

### 4c. Is the IMU working? `imu_probe`

This sketch prints accelerometer and gyroscope readings five times a second:

```
acc +0.001 -0.002 -0.998 g   gyr   +0.12   -0.05   +0.08 dps
```

**Expect** about 1 g on one axis when the board lies flat, and gyro values close to 0 when it
is still.

### Optional: 2D view, `nova20_fan`

This sketch shows a live distance fan on the screen in landscape, auto-ranging from 0.25 to
20 m. It's a quick visual check that all 20 channels behave.

---

## 5. Configure the sensor mounting

Open the `config` block at the top of
[`sketches/nova20_cloud/nova20_cloud.ino`](sketches/nova20_cloud/nova20_cloud.ino) and set it
to match your build. Directions are for the board held flat, screen up, with the LiDAR edge
pointing away from you.

| Setting | Default | Meaning |
|---|---|---|
| `LIDAR_FWD_MM` | `60` | The LiDAR's optical centre is this far **forward** of the IMU (board centre) |
| `LIDAR_DOWN_MM` | `20` | ...this far **below** the board (away from the screen) |
| `LIDAR_LEFT_MM` | `20` | ...this far to the **left**. Use a negative value if it sits to the right |
| `FAN_HORIZONTAL` | `1` | `1` if the 20-ray fan spreads left/right with the board flat, `0` if it spreads up/down |
| `FAN_CH19_POSITIVE` | `1` | Side channel 19 is on: `1` = right (horizontal fan) or towards the screen (vertical fan) |

Why the offsets matter: the board rotates around the IMU, not around the LiDAR. Each ray
starts at the IMU position plus the offset, rotated by the current orientation. If the offsets
are wrong, the walls smear when you tilt the board.

---

## 6. Build and flash the scanner

```bash
./flash.sh nova20_cloud
```

If the upload can't connect, hold **BOOT**, tap **RST**, release BOOT, and upload again. A board
held in bootloader mode reports no board type, so port detection can't see it: pass the port
yourself with `./flash.sh -p /dev/ttyACM0`.

---

## 7. Calibrate (first run)

The screen walks you through calibration:

1. Lay the board **flat**, screen up, and press **BOOT**. Keep it still for a second while it
   measures gyro bias and which way is up.
2. **First run only:** point the LiDAR at the **ceiling** and hold it still. This teaches the
   sketch which board axis the sensor looks along.
3. Lay it **flat** again. Calibration is saved to flash (NVS), so later boots skip it.

Afterwards, a **short BOOT press** (board flat) recalibrates gyro bias and level, resets heading
and clears the cloud. **Holding BOOT for 2 seconds** forgets everything and starts again from
step 1.

---

## 8. Scan

Stand in one spot and slowly sweep the device across the room. Each LiDAR ray becomes a point.

**What you see**

- **Point colour** has three modes, switched with the colour button. The legend at the bottom
  always shows the current scale.
  - **DIST:** distance from the LiDAR's current position, from red near the
    sensor through yellow and green to blue. The scale stretches to the furthest surfaces in the
    cloud, and the legend shows how far that is. Colours update as you move.
  - **SURF:** which way each surface faces. Floors and tabletops are white, ceilings grey, and
    walls take a colour from the compass direction they face, so each wall of a room gets its
    own colour and furniture stands out from the walls behind it. Sweep the device across
    surfaces for the best result (see "How the code works").
  - **REFL:** reflectivity, from the sensor's signal strength, from dark purple to bright
    yellow, stretched over the range seen in the current cloud. Light materials show yellow, while
    dark, absorbent or angled surfaces show purple. The fading of the signal with distance is
    measured from the cloud and taken out.
- **White squares** are the latest reading from each channel.
- The **white dot and yellow line** show the LiDAR's position and direction.
- The **top bar** holds four buttons, left to right: clear and reset, colour mode, sensor view,
  and drag mode. The point count, yaw, pitch and scan rate are on the serial monitor (every
  2 seconds).

The board keeps only a **rolling window** of the scan: once the buffer is full, every new point
deletes the oldest. It is sized by `RETAIN_SEC` (10 s) at the fastest the sensor could fill it,
which is one point per channel per scan at `SCAN_HZ_MAX`. The NOVA 20 actually runs at about
10 scans/s, and rays that miss or land where the device has already measured never become points
at all, so in practice the window reaches well past 10 seconds. For a scan you want to keep,
stream it to the desktop viewer (step 10), which remembers everything the board forgets.

**Controls**

| Control | Action |
|---|---|
| Drag | Rotate, move or zoom the view, depending on the mode |
| **R / M / Z** button (rightmost) | Cycle the drag mode |
| **Crossed arrows** button | Sensor view: the camera sits on the LiDAR and follows the IMU. Only zoom (field of view) stays manual |
| **DIST / SURF / REFL** button | Cycle the colour mode. The stored cloud is recoloured instantly |
| **Circular arrow** button (leftmost) | Clear and reset: wipes the cloud, sets the current position as the origin and the current LiDAR direction as the heading, and resets the view. Calibration is kept |
| Double-tap | Pause recording. Double-tap again to resume. The cloud is kept |
| BOOT short / 2 s hold | Recalibrate / start from scratch (step 7) |

**Position tracking (disabled)**

Position tracking is **off** and the serial `t` command does nothing. The integration drifts far
enough to smear the cloud, which matters much more now that the desktop viewer accumulates a whole
session, so the sensor stays at the origin and only its orientation is used: rotate in place to
scan. The accelerometer is still read, as the gravity reference that keeps the orientation filter
level.

To bring it back, set `TRACK_POS` to 1 in `sketches/nova20_cloud/nova20_cloud.ino` and reflash.
The rest of this section describes how it behaves when enabled. The bottom bar shows `still` or
`MOVING` and the position in metres.

Accelerometer integration drifts, so use the technique it's designed for:

1. Hold still until the bar says `still`. That moment resets velocity and re-learns gravity.
2. Make one smooth move of a few centimetres, taking about 1 second, with a clear stop.
3. Hold still again before the next move.

Each time the board comes to rest, any velocity left over is treated as error and taken back out
of the position. In testing with a ruler, 5 cm moves measured 49 mm on average, with typically
±10 mm per move. Expect a few centimetres of drift per minute, and more if you tilt the board
while moving.

---

## 9. Test and tune position tracking

`nova20_cloud` accepts single-character commands over the serial port at 115200 baud:

| Key | Action |
|---|---|
| `t` | Position tracking on/off (no effect unless `TRACK_POS` is 1) |
| `z` | Zero the position without clearing the cloud |
| `c` | Clear the cloud |
| `m` | Cycle the colour mode (same as the colour button) |
| `l` | Per-sample tracking log on/off |
| `d` | Duplicate removal on/off (clears the cloud) |
| `v` | Point shape: range-sized splats or 2x2 dots |
| `s` | Toggle streaming the cloud to the desktop viewer (step 10). Silences every log below |
| `S` / `X` | Start / stop that stream, whatever state it is in. This is what the viewer sends |

With the log on, the board prints about 220 lines per second:

```
I <ms> <linX> <linY> <linZ> <gyro> <jitter> <still> <vX> <vY> <vZ> <pX> <pY> <pZ>
G <gravity x y z in g> fw <LiDAR direction x y z>          (once per second)
```

- `lin*` is world-frame linear acceleration with gravity removed, in units of 0.1 mg. World axes:
  **+X** is right and **+Y** is forward at calibration time, and **+Z** is up.
- `gyro` is the filtered rotation rate in 0.1 °/s, and `jitter` is how much the acceleration is
  changing, in 0.1 mg. Both must stay below the `STILL_*` thresholds for `still` to become 1.
- `v*` is velocity in mm/s and `p*` is position in mm.

**A ruler test**

1. Open the port, send `t` (if tracking is off) and `l`, then hold the board level and still.
2. Send `z`, then move 5 cm right along a ruler, pause 3 seconds, move 5 cm back, pause, and
   repeat three times.
3. Read `pX` at each pause. It should step about +50 mm, then back to about 0, with `pY` and
   `pZ` staying near 0. Do the same for up/down (`pZ`) and forward/back (`pY`).

**Tuning values** (in the same `config` block)

| Setting | Default | Effect |
|---|---|---|
| `STILL_GYRO_DPS` | `2.5` | Rotation rate below which the board can count as still. Raise it if `still` never shows while you hold it |
| `STILL_ACC_G` | `0.008` | Acceleration jitter limit for still. Hand tremor is about 3–7 mg |
| `STILL_MS` | `150` | How long both must stay below their limits |
| `GRAV_LEARN_MS` | `500` | Still for this long before the gravity reference is updated |
| `KP_MOVING` | `0.05` | Orientation filter gain while moving, so movement isn't mistaken for tilt |
| `VEL_MAX_MMS` | `1500` | Velocity limit |

---

## 10. The desktop viewer

The board's screen is small and its buffer only holds the last few seconds. `godot/` holds a
desktop viewer that reads the cloud over the USB cable and keeps the whole session, with a
camera you can fly around it.

```bash
./run.sh          # downloads the engine on first run, then opens the viewer
./run.sh -e       # open the project in the Godot editor instead
./run.sh --sim    # play a simulated 360 degree scan, no scanner needed
./run.sh --sim sr18  # the same place seen live by a simulated SR18, with a ball going round it
```

`get_godot.sh` fetches the latest stable Godot 4 for Linux from GitHub into `godot/`. The binary
is gitignored, so only the scripts and the project in `godot/src/` are versioned. Re-run it with
`--force` to upgrade.

### With a Benewake SR18 instead

The [SR18](https://github.com/BenewakeTechnology/SR18) sees 360° around itself and 48° up and down, up
to 50 m away, 54,000 points a second. It needs neither the ESP32 nor its firmware: its adapter box plugs
into the PC, and it needs a power supply of its own, 12 to 16 V. Pick **SR18** under **Sensor options**,
then **Connect**. The viewer remembers the choice.

| Option | What it does |
|---|---|
| **Maximum range** | Leaves out everything further away |
| **Smallest voxel** | How finely the cloud is kept within 30 voxel sizes of the sensor (1.5 m for 50 mm). It gets coarser further out. Only for when points add up, so greyed out while **Delete old points** is on |
| **Mounted upside down** | Turns the cloud the right way up |
| **Hide dirty window points** | Leaves out what was seen through a dirty part of the window |
| **Delete old points** | On: every turn replaces the one before, so the view is live and things that move leave no trail. Off: points add up as with the NOVA 20 until you clear them |
| **Fill the gaps** | Puts extra voxels between the sensor's 18 rows, as many as fit at the chosen **Voxel size** without overlapping, and closes small holes where nothing came back, there and in the surface. **Dots** shows only what was measured. Both are worked out from the points around them, not measured. Only while **Delete old points** is on. Recordings hold the closed holes, and the extra voxels are added when played |

**Fill the gaps** and **Hide dirty window points** are further down, below **Net on surface**. Changing any of them but **Fill the gaps** starts the cloud over. The status shows the motor speed, lost data, how dirty
the window is, and faults in red: points can keep coming while the sensor reports one, `0x0116` for
example if its supply voltage is off.

- **Keep it still while it scans.** Its position is not tracked, so what it sees turns and shifts along with
  it, and without **Delete old points** it smears.
- **Laser rays** and **Impact spots** are only there for the NOVA 20, and **Delete old points** only for the
  SR18: the NOVA 20 makes no turns that could replace each other.

The work is done by `sr18/bridge.cpp`, which `run.sh` builds the first time. That takes `cmake` and `g++`,
and downloads Benewake's own SDK 2.1.7 from the repository above into `sr18/sdk/`. The SDK is theirs and is not
part of this repository. Without all this the viewer still works with the NOVA 20. The helper asks the
sensor only to start, to restart and for its angle file, and changes nothing stored on it. What the SDK
logs ends up in `sr18.log` in the viewer's data folder, `~/.local/share/godot/app_userdata/`.

### With the NOVA 20

In the viewer, pick the port in the top-left panel (the scanner shows up as an
**Espressif USB JTAG** device), and press **Connect**. Streaming starts by itself, and stops
when you disconnect. The panel shows the point count, the arrival rate, the scanner's state, and the mouse and keyboard controls.

**Recording** keeps what the sensor sends, to look at again without it. It works with both sensors.
Pick one of the five slots and press **Rec**, then **Stop**. **Rec** connects to the sensor if need be. **Play**
shows it again at the speed it was made, disconnecting the sensor first. Faded slots are empty.

- **Rec** replaces what is in the slot, without asking. What is already on screen is not included.
- **Limit per slot** is 20, 100 or 300 MB. Once it is reached, the oldest part goes to make room for the newest.
- With **Delete old points** on, the SR18 sends about 9 MB a second: the limits hold about the last 2, 11 and 33
  seconds. The NOVA 20 sends far less. Its cloud adds up, so once the oldest part is gone, places seen
  only then are missing when played.

The recordings are in `recordings` in the viewer's data folder. `scripts/recording.gd` describes the format.

The three buttons under **Render as** pick how the cloud is drawn, and the one in use stays lit.

| Render mode | What it draws |
|---|---|
| **Dots** | One screen-space point per sample. Fastest, and the easiest way to judge coverage |
| **Voxels** | A cube per sample, the size of the firmware's dedup grid: 25 mm near the scanner, larger further away. Reads as solid geometry. For live SR18 turns, a cube grows with its distance instead, 9 mm wide for each metre, so that neighbours in a row do not overlap. The **Voxel size** slider draws every cube 0.2 to 5 times that size |
| **Surface** | One connected, shaded surface that grows as you scan. Noise is averaged out, holes up to about 25 cm across are closed, and larger places that were never scanned stay open. Flat areas are merged into large triangles, and detail stays where the shape needs it. **Net on surface** draws the triangles' outlines over it, which makes the shape easier to read |

With **Voxels** and **Surface**, two switches set the look. **Depth shading** (eye-dome lighting) darkens
the edges of whatever stands in front of something else, which makes shapes easier to tell apart.
**Glow** lets bright parts shine into the dark around them.

The window can show the scan twice. The **main view** fills it, and watches the scan from behind and
above the scanner, following what is being scanned and staying inside the walls found so far. Drag
or use the arrow keys to turn it (**Q** and **E** also turn it left and right), right-drag or WASD to slide it, and the wheel to zoom. On a touch
screen one finger turns, two slide and pinch to zoom. As soon as you move it, the camera stops
following the scan and only does what you tell it; tick **Camera animation** to have it follow again. It also shows where the scanner
points: a green spot where each of its 20 laser beams lands, the beams themselves as see-through
rays, and what the sensor view sees as a see-through blue pyramid. A ray is green where its beam
found something and red where it met nothing known and runs its full 8 m into the open, which also
leaves it without a spot. The spots appear in both views and grow with the distance, as a real
beam's footprint does; the rays only in the main view, the one that sees them from the side.
**Laser rays** and **Impact spots** in the panel switch either lot off.
**Drawing range** adds three planes that cross at the scanner, with circles to read distances off:
every 10 cm while all points are within 2 m, every 1 m once any is further. The
**sensor view** rides on the scanner and looks along its beam, like the device's own sensor view. For the SR18 it looks away from the cable (-Y), as
a phone's camera mounted on it does.
It starts out hidden: tick **Sensor view** in the panel to show it. It floats over the main view in a window of its own, a quarter of the screen's area in the top right
corner to start with: drag the bar at its top to move it, and pull any edge or corner to resize it.
It keeps to the corner it was left in when the window is resized or goes full screen. The wheel
zooms either view,
and **Reset view** undoes the zoom and has the camera follow the scan again. **R** steps through the render modes and **C** through the colours.

The buttons under **Colour by** pick the scale, and the one in use stays lit as the render ones do.

| Colour by | What it shows |
|---|---|
| **Height** | Blue at the floor to red at the top. Furniture stands out from the floor and walls |
| **Distance** | Sixteen steps from red at the closest point to blue at the furthest one so far, each wider than the one before, with a faint line every 50 cm. Measured when the point was captured |
| **Surface** | Which way it faces: floors grey, ceilings darker grey, walls coloured by direction |
| **Reflectivity** | Dark purple to bright yellow. The fading of the signal with distance is measured from the scan and taken out |
| **Coverage** | Red where there are few points, or where a hole was closed without any, to green after about three passes |
| **None** | No colours. The surface goes black and shows only its net, even with **Net on surface** off. Dots and voxels are plain grey |

The scales stretch to fit what has been scanned; the strip under the list shows what the colours
mean. The device has its own versions of distance, surface and reflectivity.

The surface code is in `scripts/surface_grid.gd`. `FLAT_MM` there sets how flat an area has to be
to be merged: raise it for fewer, larger triangles. It is tested against a simulated scanner:

```bash
cd godot
./godot --headless --path src -s tests/test_surface.gd
./godot --headless --path src -s tests/test_colour.gd
./godot --headless --path src -s tests/test_voxels.gd
./godot --headless --path src -s tests/test_aim.gd
./godot --headless --path src -s tests/test_range.gd
./godot --headless --path src -s tests/test_camera.gd
./godot --headless --path src -s tests/test_sensor_window.gd
./godot --headless --path src -s tests/test_sensors.gd
./godot --headless --path src -s tests/test_recording.gd
./godot --headless --path src -s tests/test_usb_port.gd
./godot --headless --path src -s tests/test_phone.gd
./godot --headless --path src -s tests/test_demo.gd
./godot --headless --path src -s tests/test_picture.gd
./godot --headless --path src -s tests/test_phone_camera.gd
../sr18/build/test_turn    # the SR18 helper's own, built along with it
```

Godot has no serial API, and its `FileAccess` refuses to open a character device, so
`scripts/serial_port.gd` reaches the port through the shell: `stty` puts the line in raw mode and
two `cat` processes carry bytes each way. Nothing beyond `stty` and `cat` is needed.

**The wire format** is defined in `sketches/nova20_cloud/stream.h` and decoded by
`godot/src/scripts/protocol.gd`; the two have to agree on every offset. Frames are
`A5 5A | type | length (u16) | payload | crc`, little endian, with the crc being the XOR of
everything from the type byte to the end of the payload.

| Type | Name | Payload |
|---|---|---|
| `0x01` | HELLO | Protocol version, channel count, smallest voxel size, buffer capacity, retention seconds, range up to which the smallest voxel applies, number of voxel sizes |
| `0x02` | POINTS | Timestamp, index of the first point, count, then 8 bytes per point: `i16` x/y/z in mm, a normal packed into one byte, and reflectivity |
| `0x03` | POSE | Timestamp, LiDAR position, its forward and up axes, scan rate, status flags |
| `0x04` | CLEAR | Sent when the cloud is wiped, so the viewer drops its copy |
| `0x05` | FAR POINTS | SR18 only. As POINTS, with a byte before the points for the size of a coordinate step in mm |
| `0x06` | STATE | SR18 only. Motor speed, lost data, dirty window, points per turn, and the current fault |
| `0x07` | TEXT | SR18 only. A message for the status, and whether the helper is giving up |
| `0x08` | TURN | SR18 only, a piece of a whole turn with its surface, ready to be drawn. Its crc is 0 and not checked |

The index in POINTS lets the viewer notice points the board deleted before it could send them,
which it reports as "points missed". The firmware only writes as much as the USB buffer has room
for, so a viewer that stalls costs points rather than frame rate.

---

## 11. How the code works

`nova20_cloud.ino` runs two FreeRTOS tasks:

- **Sensor task (core 0)** parses LiDAR frames from `Serial1`, reads the IMU, touch panel and
  BOOT button, and handles calibration.
  - **Orientation:** a Mahony filter (gyro plus gravity, 6 degrees of freedom) gives a
    quaternion from board to world.
  - **Position** (only with `TRACK_POS` set to 1, off by default): rotate the accelerometer
    reading into the world frame, subtract the learned gravity vector, integrate twice, zero the
    velocity when still, and correct the position at each stop.
  - **Points:** each LiDAR frame gives a channel and a distance. The channel sets the ray's angle
    in the fan (−20° to +20°). The ray is rotated into the world frame and added to the LiDAR
    position. Near-duplicates are skipped while the device is still.
  - **Per-point attributes**, computed once at capture: x, y and z as 16-bit millimetres, plus
    two bytes, in a ring buffer in PSRAM holding `RETAIN_SEC` of scanning. Overwriting the
    oldest point also releases the voxel it had claimed, so a surface that scrolls out of the
    window can be scanned again:
    - **Surface normal:** the cross product of two directions along the surface. One runs to the
      neighbouring channel in the same scan, along the fan. The other runs to the same channel
      in an earlier scan, along your sweep, once it has moved 3 cm or more. Neighbours that jump
      in range count as a different surface and are ignored. With only one direction available,
      for example while holding still, the surface is assumed to face the sensor across the
      other direction. The normal is flipped to face the sensor and compressed into one byte
      (octahedral encoding, 4 bits per coordinate, about 6° average error).
    - **Reflectivity:** `16 × log2(signal strength + 1)`.
- **Render loop (core 1)** handles touch gestures and serial commands, projects every point (an
  orthographic orbit camera, or a perspective camera on the LiDAR), and colours it with a lookup
  table per mode:
  - distance uses a table indexed by squared distance, so no square root;
  - surface orientation uses a 256-entry table indexed directly by the normal byte;
  - reflectivity uses a 256-entry grey ramp rebuilt each frame for the cloud's range.

  Switching modes costs nothing because every point carries all its attributes. Finally the frame
  is pushed to the AMOLED, and `stream.h` sends whatever points the USB buffer has room for.

Heading (yaw) can't be corrected from gravity, and the board has no magnetometer, so it drifts
slowly. Gyro bias is refined every time the board is still for a full second, which keeps that
drift low.

---

## 12. Troubleshooting

| Symptom | Fix |
|---|---|
| `nova20_diag` sees no bytes | Check 5 V on VBUS, and that sensor **TX goes to IO17** |
| Many `bad` frames | Loose wire or noise. Keep the UART wires short |
| Board aborts at boot with an I2C error | Don't use Waveshare's `ESP32_IO_Expander` library with `Wire` on core 3.x. These sketches drive the TCA9554 expander (0x20) directly |
| Upload fails | Hold BOOT, tap RST, release BOOT, retry. Check the port with `arduino-cli board list` |
| "NOT FLAT" during calibration | The screen must face up, within about 25° of level |
| Fan is mirrored or on the wrong axis | Flip `FAN_CH19_POSITIVE` or `FAN_HORIZONTAL` (step 5) |
| Walls smear when tilting | Measure and set the `LIDAR_*_MM` offsets (step 5) |
| Position races off with tracking on | Make sure the bar shows `still` between moves. If it never does in your hand, raise `STILL_ACC_G` / `STILL_GYRO_DPS` |

---

## Libraries

These come from Waveshare's demo package for the board and are vendored as-is, because
Waveshare's copy of `Arduino_DriveBus` differs from upstream. Each keeps its own license.

| Library | Use | Upstream |
|---|---|---|
| `Mylibrary/pin_config.h` | Board pin definitions | Waveshare |
| `GFX_Library_for_Arduino` | SH8601 QSPI display driver and canvas | [moononournation/Arduino_GFX](https://github.com/moononournation/Arduino_GFX) |
| `Arduino_DriveBus` | FT3168 touch driver (GPL-3.0) | [Xk-w/Arduino_DriveBus](https://github.com/Xk-w/Arduino_DriveBus) |
| `SensorLib` | QMI8658 IMU driver | [lewisxhe/SensorLib](https://github.com/lewisxhe/SensorLib) |

The full vendor package (more examples, LVGL, ESP-IDF demos, factory firmware) is on the
[Waveshare wiki](https://www.waveshare.com/wiki/ESP32-S3-Touch-AMOLED-1.8).

## License

The sketches are released under the [MIT License](LICENSE). Vendored libraries in `libraries/`
are under their own licenses.
