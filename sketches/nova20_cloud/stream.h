// Binary point stream over the USB serial port, for the Godot viewer in godot/src.
//
// Frame: A5 5A | type u8 | len u16 | payload[len] | crc u8
// All multi-byte fields are little endian. crc is the XOR of every byte from type to the last
// payload byte. The viewer resyncs on the magic pair, so a mid-stream connect costs one frame.
//
// Streaming is off until the serial command 'S' (or the toggle 's') turns it on, and while it is on the sketch's
// human-readable logs are silenced so the port carries nothing but frames.
#pragma once

#include "hal/usb_serial_jtag_ll.h"

#define STREAM_MAGIC0 0xA5
#define STREAM_MAGIC1 0x5A
#define STREAM_PROTO 2

#define PKT_HELLO 0x01   // u8 proto, u8 nch, u16 voxel_mm, u32 capacity, u16 retain_sec, u16 voxel_near_mm, u8 voxel_levels
#define PKT_POINTS 0x02  // u32 t_ms, u32 first_index, u16 count, count x {i16 x,y,z; u8 nrm; u8 refl}
#define PKT_POSE 0x03    // u32 t_ms, i16 pos[3] mm, i16 fwd[3] + i16 up[3] x32767, u16 scan_hz x10, u8 flags
#define PKT_CLEAR 0x04   // u32 t_ms

#define STREAM_PTS_PER_PKT 64  // 64 x 8 B + 16 B around them = 528 B, a comfortable USB write
#define STREAM_PTS_OVERHEAD 16 // 5 B header, 10 B before the points, 1 B crc
#define STREAM_POSE_BYTES 31   // a whole POSE frame
#define STREAM_TX_BUF 2048     // the default of 256 B holds less than one full POINTS frame
#define STREAM_POSE_MS 33      // pose at ~30 Hz

static uint32_t txCursor = 0;   // index of the next point to send, in nPts units
static uint32_t txLost = 0;     // points deleted from the ring before we got to send them

// ---- little-endian packing into a scratch frame
static uint8_t txBuf[STREAM_PTS_OVERHEAD + STREAM_PTS_PER_PKT * 8];
static size_t txLen = 0;

static inline void putU8(uint8_t v) { txBuf[txLen++] = v; }
static inline void putU16(uint16_t v) { putU8(v & 0xFF); putU8(v >> 8); }
static inline void putU32(uint32_t v) { putU16(v & 0xFFFF); putU16(v >> 16); }
static inline void putI16(int16_t v) { putU16((uint16_t)v); }

static void frameBegin(uint8_t type) {
  txLen = 0;
  putU8(STREAM_MAGIC0); putU8(STREAM_MAGIC1);
  putU8(type);
  putU16(0);  // payload length, filled in by frameEnd
}

static void frameEnd() {
  uint16_t payload = txLen - 5;
  txBuf[3] = payload & 0xFF;
  txBuf[4] = payload >> 8;
  uint8_t crc = 0;
  for (size_t i = 2; i < txLen; i++) crc ^= txBuf[i];
  putU8(crc);
  Serial.write(txBuf, txLen);
}

static int16_t quantUnit(float v) { return (int16_t)constrain(v * 32767.0f, -32767.0f, 32767.0f); }
static int16_t clampMM(float v) { return (int16_t)constrain(v, -32000.0f, 32000.0f); }

static void putDir(V3 v) { putI16(quantUnit(v.x)); putI16(quantUnit(v.y)); putI16(quantUnit(v.z)); }

static void sendHello() {
  frameBegin(PKT_HELLO);
  putU8(STREAM_PROTO);
  putU8(NCH);
  putU16((uint16_t)VOXEL_MIN_MM);
  putU32(MAXPTS);
  putU16(RETAIN_SEC);
  putU16((uint16_t)VOXEL_NEAR_MM);
  putU8(VOXEL_LEVELS);
  frameEnd();
}

static void sendClear() {
  frameBegin(PKT_CLEAR);
  putU32(millis());
  frameEnd();
}

// Orientation goes out as the sensor's world-frame forward and up axes rather than the raw
// quaternion: the viewer has no copy of the body axes the quaternion is relative to.
static void sendPose() {
  frameBegin(PKT_POSE);
  putU32(millis());
  putI16(clampMM(lidarPos.x)); putI16(clampMM(lidarPos.y)); putI16(clampMM(lidarPos.z));
  putDir(fwdWorld);
  putDir(upWorld);
  putU16((uint16_t)constrain(scanHz * 10.0f, 0.0f, 65535.0f));
  putU8((recording ? 1 : 0) | (trackPos ? 2 : 0) | (posStill ? 4 : 0) | (dedup ? 8 : 0) |
        (state == RUNNING ? 16 : 0));
  frameEnd();
}

// One batch of points, oldest first. Returns how many went out.
static uint16_t sendPoints(uint32_t from, uint16_t count) {
  frameBegin(PKT_POINTS);
  putU32(millis());
  putU32(from);
  putU16(count);
  for (uint16_t i = 0; i < count; i++) {
    const Pt &q = pts[(from + i) % MAXPTS];
    putI16(q.x); putI16(q.y); putI16(q.z);
    putU8(q.nrm); putU8(q.refl);
  }
  frameEnd();
  return count;
}

// The USB driver (HWCDC in core 3.2.0) sends its buffer from an interrupt that fires when the host
// has taken the last packet. That interrupt can get lost, for example on a hiccup of the USB
// connection, and after that only another write sets it off again. We only write when there is room,
// so a full buffer would never empty and the stream would stop for good. If nothing has left a
// buffer that is in use since the last call, set the interrupt off by hand. Harmless otherwise.
static void streamUnstick(int room) {
  static int lastRoom = STREAM_TX_BUF;
  if (room < STREAM_TX_BUF && room <= lastRoom) {
    usb_serial_jtag_ll_txfifo_flush();
    usb_serial_jtag_ll_ena_intr_mask(USB_SERIAL_JTAG_INTR_SERIAL_IN_EMPTY);
  }
  lastRoom = room;
}

// Called every loop() iteration. Never blocks: it only writes what the USB TX buffer can take, so
// a viewer that stalls (or is not there at all) costs frames, not frame rate. Points that age out
// of the ring before being sent are counted in txLost and show up as a jump in first_index.
//
// Deliberately no "is a host connected?" test: the USB-JTAG CDC only reports a connection once the
// host raises DTR, which a plain reader on the port never does, and the free-space checks below
// already stop us writing into a buffer nobody is draining.
static void streamService() {
  static bool wasOn = false;
  static uint32_t poseAt = 0;

  if (!streamMode) { wasOn = false; return; }
  const int free = Serial.availableForWrite();
  streamUnstick(free);
  if (free < 64) return;  // HELLO and CLEAR have to fit

  uint32_t n = nPts;
  // 'S' restarts the session even when already streaming: the viewer behind it may be a new one that
  // has never seen a HELLO.
  if (!wasOn || streamStartReq) {
    wasOn = true;
    streamStartReq = false;
    txCursor = n;  // start from the live edge; the viewer asks for nothing older
    txLost = 0;
    streamClearReq = false;
    sendHello();
    sendClear();
  }

  if (streamClearReq) {
    streamClearReq = false;
    txCursor = 0;
    sendClear();
    n = nPts;
  }

  // The cloud was wiped just as a session started, and that request was lost: start over.
  if (txCursor > n) txCursor = 0;

  uint32_t oldest = n > MAXPTS ? n - MAXPTS : 0;
  if (txCursor < oldest) { txLost += oldest - txCursor; txCursor = oldest; }

  while (txCursor < n) {
    // Only whole frames: what does not fit makes the driver wait, then drop bytes.
    int room = Serial.availableForWrite() - STREAM_PTS_OVERHEAD;
    if (room < 8) break;
    uint32_t fits = min<uint32_t>(room / 8, STREAM_PTS_PER_PKT);
    uint32_t count = min<uint32_t>(n - txCursor, fits);
    txCursor += sendPoints(txCursor, (uint16_t)count);
  }

  if (millis() - poseAt >= STREAM_POSE_MS && Serial.availableForWrite() >= STREAM_POSE_BYTES) {
    poseAt = millis();
    sendPose();
  }
}
