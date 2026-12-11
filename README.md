# crap_scanner: handheld LiDAR point-cloud scanner

A handheld 3D scanner built from the Waveshare **ESP32-S3-Touch-AMOLED-1.8** board and a
**Benewake NOVA 20** solid-state line LiDAR (20 channels spread across a 40° fan). The ESP32 reads
the sensor over UART, shows a live distance fan on the AMOLED screen, and, with the onboard
QMI8658 IMU, builds a 3D point cloud as you sweep the device around.

**Online demos:** https://www.youtube.com/watch?v=nCVPLip8-nk

## Hardware

| Part | Role |
|---|---|
| Waveshare ESP32-S3-Touch-AMOLED-1.8 | ESP32-S3, 16 MB flash, OPI PSRAM, 368×448 SH8601 QSPI AMOLED, FT3168 touch, QMI8658 IMU, AXP2101 PMU, PCF85063 RTC, ES8311 codec, SD slot |
| Benewake NOVA 20 | 20-channel line LiDAR, 3.3 V UART at 921600 baud, 5 V supply |

Wiring: NOVA20 VCC to VBUS (5 V), GND to GND, sensor TX to **IO17**, sensor RX to **IO18**.
Leave TOF_EN unconnected.

## Repository layout

```
sketches/     Arduino sketches (one folder per sketch)
libraries/    Libraries the sketches depend on (vendored, see below)
```

## Sketches (Arduino, ESP32 core 3.x)

| Folder | Purpose |
|---|---|
| `sketches/nova20_diag/` | Baud-rate scan and hex dump, for checking that the sensor talks at all |
| `sketches/nova20_test/` | Parses NOVA20 9-byte frames and prints distance, signal strength and temperature per channel over USB serial, plus link statistics |
| `sketches/imu_probe/` | Prints QMI8658 accelerometer and gyroscope readings |
| `sketches/nova20_fan/` | Live 2D distance fan on the AMOLED (landscape, auto range 0.25–20 m) |
| `sketches/nova20_cloud/` | 3D point cloud: each LiDAR ray is placed in space using IMU orientation (Mahony 6-DOF filter) |

### nova20_cloud controls

- **BOOT button, short press** (board flat and still): calibrate gyro bias and up axis, zero
  heading, clear the cloud.
- **BOOT button, hold 2 s**: forget all calibration (including NVS) and redo it. On first run the
  screen asks you to point the LiDAR at the ceiling once, then lay the board flat again.
- **Drag**: rotate, move or zoom the view (cycle the mode with the top-right button).
- **Crossed-arrows button**: sensor view, where the IMU steers a camera sitting on the LiDAR.
- **Double-tap**: pause recording; double-tap again to clear the cloud and start over.

The point cloud handles rotation only: there is no position tracking, so stay in one spot while
sweeping. Heading drifts slowly because the board has no magnetometer.

## Building

Built with [`arduino-cli`](https://arduino.github.io/arduino-cli/) and the
[ESP32 Arduino core](https://github.com/espressif/arduino-esp32) 3.x, using the libraries in this
repo:

```bash
FQBN=esp32:esp32:esp32s3:CDCOnBoot=cdc,PSRAM=opi,FlashSize=16M,PartitionScheme=default_8MB

arduino-cli compile --fqbn $FQBN --libraries libraries sketches/nova20_cloud
arduino-cli upload  --fqbn $FQBN -p /dev/ttyACM0 sketches/nova20_cloud
```

`nova20_test` and `nova20_diag` only need `esp32:esp32:esp32s3:CDCOnBoot=cdc`.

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

Known issue: on ESP32 core 3.x, don't use Waveshare's `ESP32_IO_Expander` library together with
`Wire`, because the board aborts at boot with an I2C driver conflict. The sketches drive the
TCA9554 IO expander (I2C address 0x20) directly through `Wire` instead.

## License

The sketches are released under the [MIT License](LICENSE). Vendored libraries in `libraries/`
are under their own licenses.
