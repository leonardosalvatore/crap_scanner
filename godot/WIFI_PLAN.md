# Wi-Fi streaming from the scanner to the Godot viewer

## Context
The viewer only works over USB. Goal: choose Serial or Wi-Fi at startup, hand the Wi-Fi credentials to the scanner over USB, and unplug the cable once data arrives over Wi-Fi.

Sharing the laptop's network is not always possible, and is not possible where you are now:
- The ESP32-S3 is 2.4 GHz only; the current network was only seen on 5 GHz.
- The current network blocks client-to-client traffic (you can't ping your phone), so two devices on it can't talk.

So there are two Wi-Fi modes with the same stream:
- **Shared network**: your workflow, for home or a phone hotspot.
- **Direct**: the scanner creates its own WPA2 network and the laptop joins it. Works anywhere, but **the laptop has no Wi-Fi internet while connected**. The viewer says so before switching and restores the previous network afterwards.

## User flow
1. Start screen: **Serial** or **Wi-Fi**. Serial behaves as today.
2. Wi-Fi, scanner already set up: try it for a few seconds. If found, stream with no cable.
3. Otherwise: "Plug in the scanner", then a form with the network name prefilled from the laptop (editable) and a password field. The password is always typed, never read from the laptop's saved ones.
   - Warn up front if the network has no 2.4 GHz signal or needs a company login (802.1X, unsupported), and offer **Direct** or another network. For another network, the laptop must be on it too.
4. Progress: sent > scanner joined > viewer reached it > receiving data.
5. When the first valid frames arrive **over Wi-Fi**: release the serial port and show "You can unplug the USB cable".
6. Failures say why: wrong password, network not found, or timeout. If the scanner reports it joined but the viewer can't reach it, say "this network probably blocks devices from talking to each other" and offer **Direct**.
7. **Forget Wi-Fi** erases the saved network. It needs the USB cable.

## Firmware (`sketches/nova20_cloud/`)
**New `wifi_link.h`**: Wi-Fi state, saved settings and a network task.
- TCP server, one viewer at a time. Accepts the existing one-letter commands (`S`, `X`, `c`).
- Advertises `nova20-<id>.local` (ESPmDNS). In Direct mode the address is always `192.168.4.1`.
- Direct-mode password is random, generated once, and given to the viewer over USB.
- Saved in its **own** Preferences namespace: calibration calls `prefs.clear()` on `nova3d`, which would otherwise erase it. Rejoins at boot, in the background, with retries.
- Wi-Fi settings are accepted **only over USB**. Passwords are never logged.

**`stream.h`**: reuse the frames unchanged, but make the output selectable (USB or Wi-Fi).
- `frameEnd()` and the free-space checks in `streamService()` go through the selected output. The Wi-Fi output is a buffer drained by the network task, so a weak signal costs points, never display speed.
- New frames, same `A5 5A` format: viewer to scanner JOIN, DIRECT, FORGET, QUERY; scanner to viewer WIFI_STATUS (state, failure reason, name, address). Status repeats every second during setup, so one garbled by log text is harmless.

**`nova20_cloud.ino`**: `handleSerial()` recognises those frames as well as letters; start the network task in `setup()`; silence logs only when streaming over USB; a dropped Wi-Fi viewer stops the stream.

## Viewer (`godot/src/`)
- **New `scripts/net_port.gd`**: TCP link with the same methods as `SerialPort` (`is_open`, `is_alive`, `take`, `send`, `close`), so `main.gd` and the cloud code treat both alike.
- **New `scripts/wifi_setup.gd`**: the flow above. Calls `nmcli` on a thread to read the current network and its bands, join the scanner's network and restore the old one. The scanner's network profile is set not to auto-connect.
- **`scenes/main.tscn`, `scripts/main.gd`**: start screen, setup form, a "Change connection" button, automatic stream start on Wi-Fi. Unplugging USB after the handover is not an error.
- **`scripts/protocol.gd`**: encode and decode the new frames. **`scripts/serial_port.gd`**: send raw bytes.
- The viewer remembers the scanner's name and last address, not your Wi-Fi password.
- The viewer always opens the connection, because this laptop's firewall (`ufw`) is active and would likely block incoming announcements.

**`README.md`**: update section 10 and the wire-format table.

## Known limits
- The Wi-Fi password is stored unencrypted in the scanner's flash.
- In shared mode, anyone on that network can view the stream. No pairing key in this version.
- If the viewer crashes in Direct mode, you reselect your normal Wi-Fi by hand.

## Order of work
1. Firmware: selectable output, network task, setup frames. Compile.
2. Viewer: `net_port.gd`, protocol, then setup flow and screens.
3. Simulated tests, flash, hardware checks, README.

No commit unless asked.

## Verification
- **Simulated** (extending the fake-board test already used): success, wrong password, network not found, joined but unreachable, handover then unplug, reconnect without cable, and Serial mode unchanged.
- **Compile**: `./flash.sh -c`; check flash and RAM use.
- **On the board**: flash, then compare scan rate (about 10 Hz), bad LiDAR frames and frame time (68 ms measured) with Wi-Fi off and on.
- **Direct mode, where you are now**: set up, unplug, sweep the room, power-cycle the scanner, reconnect without the cable, confirm the old network comes back. This cuts the laptop's internet, and Claude Code with it, so **you run this one** from the viewer; results are written to a log I read afterwards.
- **Shared mode**: needs a 2.4 GHz network that allows device-to-device traffic, such as home or a phone hotspot with the laptop on it too. Also check a recalibration does not erase the Wi-Fi settings.
