# Benewake SR18 LiDAR on Linux: handoff report

Written 2026-12-29 for another AI agent continuing this work.
Labels: **[measured]** seen on this hardware, **[docs]** from Benewake's manual, datasheet or SDK source, **[inferred]** my interpretation.

## 1. Summary

- The SR18 works on Linux: point cloud, IMU, faults, registers and calibration angles. [measured]
- **All sensor data was obtained only through the official Benewake SDK v2.2.3**, built from its shipped source, unmodified.
- No protocol reverse engineering was needed. The Windows viewer (`SR18_LIDAR_VIEW`) was never run.
- For completeness: while the sensor was silent, I also used throwaway Python serial scripts, with framing taken from the SDK source, and searched the viewer's `.exe` for text strings. The scripts got 0 bytes back and nothing in the result depends on them.
- No register writes, flash writes or firmware updates were done by us. Commands sent: angle-file read, version register reads, laser enable, system reset (`stop()`).
- The original problem was power, not software (section 4).

## 2. SDK: local copy vs. GitHub

Repo checked: https://github.com/BenewakeTechnology/SR18 (HEAD `09f9d8b`, 2026-12-10).
**Same SDK product, different version: the local copy is newer.**

| | GitHub | Local (used here) |
|---|---|---|
| Version | 2.1.7 | **2.2.3** |
| Vendor commit | `3c8187e` | `39bd1ee` |
| Packaged | 2026-08-14 | 2026-11-13 |
| Form | zip in the repo, plus datasheet and user manual PDFs | unpacked folder, no PDFs |

Differences found by diffing the two:
- **Default channel angles changed**, e.g. horizontal offset of channel 0 is +0.337 deg in 2.1.7 and -3.104 deg in 2.2.3. This matters only when the device angle file cannot be read; `start()` normally reads it.
- **Angle API changed:** process-global functions (`setChannelAnglesDegrees`, ...) became per-instance methods (`SR18Lidar::setChannelAngles`, ...). Not source compatible.
- `readVersion()` now reads registers and needs the command port; in 2.1.7 it read telemetry.
- Added: AB-frame mode, serial number read/write, upper-board LUT download at 115200, `origin_dist` recording status.
- Unsupported stub APIs are now compiled out by default (`SR18_UNSUPPORTED_STUBS`).
- Unchanged: Linux serial code, frame lengths and layouts, `basic_demo`.

Use 2.2.3. 2.1.7 was not built or tested here. Still get the PDFs from GitHub: they contain the pinout.

## 3. Hardware and connection

USB adapter: WCH `1a86:55de`, two CDC-ACM UARTs, in-kernel `cdc_acm` driver. [measured]

| Role | Baud | Device | Stable name ending |
|---|---|---|---|
| Data, sensor to host (SDK `rx_port`) | 3125000 | `/dev/ttyACM2` | `-if02` |
| Commands, host to sensor (SDK `tx_port`) | 9600 | `/dev/ttyACM1` | `-if00` |

Prefix: `/dev/serial/by-id/usb-wch.cn_UART+SPI+I2C+JTAG_BDCDE5ABCD`. `/dev/ttyACM0` is an unrelated device; do not open it.

Sensor connector, PUDP-08V-S [docs]:

| Pin | Wire | Signal |
|---|---|---|
| 1 | red | V+, 9-32 V, **12-16 V recommended** |
| 2 | black | GND |
| 3 / 4 | white / green | RS485 P / N, 3125000 baud |
| 5 | blue | PPS_IN, 3.3 V |
| 6 | yellow | RX_IN, 3.3 V, 9600 baud: GPS NMEA and control messages |
| 7, 8 | - | do not connect |

Power: average up to 4.5 W (manual) or 5 W (datasheet), peak up to 8 W. Power off before plugging or unplugging the connector.

## 4. What happened

1. Sensor not spinning: 0 bytes on both ports, every SDK command timed out.
2. User fitted a dedicated power supply: motor spun and data arrived, but fault `0x0116 input voltage abnormal, state=shutdown` repeated about once a second (23 times in the run).
3. User made a further change (not specified; supply voltage never stated): 20 s run with **0 faults**.

Data kept flowing during the fault, so **receiving points does not prove the sensor is healthy**. Always check the fault callback.

## 5. Results of the fault-free 20 s run [measured]

| Item | Value |
|---|---|
| Frames | 103, about 5 Hz (5 Hz is the documented default) |
| Points per full frame | 10,800 = 18 channels x 600 azimuth steps |
| Points with non-zero distance | about 93% |
| Distances | 0.15 to 6.96 m, mean about 1.3 m (indoor scene, accuracy not checked) |
| Motor | 299-300 RPM |
| Packet loss reported by SDK | 0.000% |
| IMU | about 200 Hz, acc (-0.004, 0.012, 0.995) g |
| Angle source | device angle file |
| Version registers (upper-lower) | `11260218-20010001` |

## 6. Files and how to run

- `SR18_SDK_v2.2.3_20261113_170959/`: vendor SDK, unmodified
- `sr18_linux/capture.cpp`, `CMakeLists.txt`: capture tool, builds the SDK too
- `sr18_linux/capture.log`, `frame.ply`: output of the run in section 5

```bash
cd sr18_linux        # inside the project folder
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release && cmake --build build -j
I=/dev/serial/by-id/usb-wch.cn_UART+SPI+I2C+JTAG_BDCDE5ABCD
./build/capture $I-if02 $I-if00 20 frame.ply   # RX TX seconds output
```

Minimal SDK use:

```cpp
#include "sr18_lidar_driver.h"
benewake::SR18Lidar lidar(rx_port, tx_port);      // 3125000 / 9600 by default
lidar.registFaultCallback(on_fault, nullptr);     // register before start()
if (!lidar.start()) return 1;                     // reads angles, enables laser
benewake::BwPointCloud::Ptr pc; int id;
while (lidar.getData(pc, id, 2000)) { /* pc->points: x, y, z in metres */ }
lidar.stop();                                     // sends a system reset
```

## 7. Things to know

- **Zero distance means no return.** Filter on `distance != 0`.
- `distance` is in cm; `x/y/z` are in metres with finer resolution. Prefer `x/y/z`.
- Axes: right-handed, +Y toward the cable (azimuth 0), +Z up, azimuth clockwise from above. ROS REP-103 uses X forward, so choose a frame or rotate. [docs]
- IMU: SDK outputs g and rad/s; ROS expects m/s^2. IMU centre is at (-17.694, +6.913, -42.3) mm from the point-cloud origin. [docs]
- The first frame after connecting can be partial (1,386 points seen). Discard it.
- A log line like `65399 packets lost` at connection is not real loss: the sequence counter went back by 136 and wrapped. The sensor was probably already streaming. [inferred]
- Ports were briefly "busy" just after plugging in, probably ModemManager probing them. [inferred] Wait about 30 s or add a udev rule setting `ID_MM_DEVICE_IGNORE=1`.
- `stop()` logged one timeout in one run, then the SDK retried.
- `capture` slightly overstates IMU rate, because it counts samples received before its timer starts.
- Avoid without the user's explicit approval: `downloadFirmware`, `downloadLUT`, `setDeviceSN`, and register writes with `updateFlash(true)`. They change persistent device state.

## 8. Open items

- **Window contamination:** about 20% of points carry the worst level seen (2, "poor"). Clean the window, check for film and nearby objects, then re-run.
- Supply voltage: confirm it is 12-16 V at the sensor connector.
- Not tested: long runs, ranging accuracy, PPS/GPS time sync, 10 Hz mode, `origin_dist` mode, raw record/replay.
- Not built yet: live 3D viewer, ROS 2 driver. The datasheet lists a ROS driver, but the GitHub repo does not contain one.
