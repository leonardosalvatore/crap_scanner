// NOVA20 + QMI8658 -> 3D point cloud on the Waveshare ESP32-S3-Touch-AMOLED-1.8
//
// Mount: NOVA20 points out the board's top edge (IMU +X). Sensor rotated 90 deg (2026-12-06) so
// the 20-ray fan spreads LEFT/RIGHT with the board flat (FAN_HORIZONTAL 1).
// (Earlier mount, emitter top-right/receiver left, gave a vertical fan: ch0 down, ch19 up.)
// Use: stand in one spot and sweep/tilt the device; each ray becomes a 3D point
// using the IMU orientation. Rays start at the LiDAR, offset from the IMU by LIDAR_FWD_MM /
// LIDAR_DOWN_MM / LIDAR_LEFT_MM, so rotating the board also moves the ray origin.
//
// BOOT button (GPIO0), board lying flat & still:
//   short press  -> calibrate (gyro bias + up axis), zero heading, clear cloud
//   hold 2 s     -> recalibrate from scratch: forget all calibration (incl. NVS),
//                   then flat step + one-time "LiDAR at the ceiling" step
// First run: after the flat press the screen asks you to point the LiDAR at the
// ceiling once, then lay it flat again. Stored in NVS.
// Touch: drag = rotate / move / zoom (cycle with the on-screen button, top-right).
//        crossed-arrows button (left of it) = sensor view: the IMU steers a perspective camera
//        sitting on the LiDAR and looking along the beam; only zoom (FOV) stays manual.
//        double-tap = pause recording; double-tap again = resume (the cloud is kept).
//        circular-arrow button (leftmost) = clear the cloud, zero the position, heading = current
//        LiDAR direction, reset the view.
//        DIST/SURF/REFL button = point colour: distance from the LiDAR, surface orientation
//        (normal estimated at capture from neighbouring rays), or reflectivity (signal strength,
//        with its fading over distance taken out). The scales stretch to fit the cloud.
// Serial 't' = position tracking: the accelerometer is double-integrated so the sensor origin
//        moves through the world. DISABLED (TRACK_POS 0): the integration drifts far enough to
//        smear the cloud, so the sensor stays at the origin and only orientation is used.
//        The accelerometer still feeds the Mahony filter as the gravity reference.
// Serial 'v' = point shape: 2x2 dots, or squares sized to the ray spacing at each point's range
//        (depth-tested, so near surfaces stay in front). Tune with SPLAT_GAIN / SPLAT_MAX_PX.
// Serial 'd' = duplicate removal: keep at most one point per voxel (small near, large far), so sweeping the same
//        wall again adds nothing. Clears the cloud, since the two modes only compare from empty.
// Serial 's' = stream the cloud to the Godot viewer in godot/src as binary frames (stream.h).
//        The logs below go quiet while it runs so the port carries nothing but frames.
//        's' toggles, for use by hand; the viewer sends 'S' = start and 'X' = stop, which mean
//        the same thing whatever state a previous viewer left the stream in.
// The cloud itself is a rolling RETAIN_SEC window: once full, each new point deletes the oldest.
#include <Arduino.h>
#include <Wire.h>
#include <Preferences.h>
#include "pin_config.h"
#include "Arduino_GFX_Library.h"
#include "Arduino_DriveBus_Library.h"
#include "SensorQMI8658.hpp"
#include "vec3.h"

// ------------------------------------------------------------------ config
#define LIDAR_RX 17
#define LIDAR_TX 18
#define BOOT_BTN 0
#define NCH 20
#define FAN_HORIZONTAL 1          // 1: fan spreads left/right with the board flat (sensor mounted flat)
                                  // 0: fan spreads up/down (sensor mounted on its side)
#define FAN_CH19_POSITIVE 1       // horizontal: 1 = ch19 on the RIGHT (looking at the screen), 0 = left
                                  // vertical:   1 = ch19 toward the screen side, 0 = away
#define LIDAR_FWD_MM 60.0f        // NOVA20 optical centre relative to the IMU (board centre):
#define LIDAR_DOWN_MM 20.0f       //   forward along the beam, below (away from the screen), and left
#define LIDAR_LEFT_MM 20.0f       //   (looking at the screen, LiDAR edge pointing away from you)
#define SCALE_FIT_MS 1000         // how often the distance and reflectivity colours are fitted to the cloud
#define RAY_PITCH_DEG (40.0f / 19.0f)  // angle between adjacent fan channels (see onLidarFrame)
#define SPLAT_GAIN 1.0f           // splat size vs. the ray spacing at that range: 1 = just closes the gap
#define SPLAT_MAX_PX 5            // half-extent cap in px; the whole cloud is redrawn every frame
// The cloud is a rolling window: once full, every new point deletes the oldest one. The size is
// RETAIN_SEC at the fastest the sensor could possibly fill it, which is one point per channel per
// scan. The NOVA 20 measures about 10 scans/s (the "hz=" field in the log), so SCAN_HZ_MAX leaves
// double headroom; at the real rate, or with rays missing or the device held still, the same
// buffer reaches much further back than RETAIN_SEC.
#define RETAIN_SEC 10
#define SCAN_HZ_MAX 20
#define MAXPTS (RETAIN_SEC * SCAN_HZ_MAX * NCH)
#define MIN_DIST_MM 30
// Duplicate removal: the cloud keeps at most one point per voxel, so re-scanning a surface costs
// nothing. The rays spread out with distance, so the voxels grow with it: VOXEL_MIN_MM up to
// VOXEL_NEAR_MM from the sensor, then twice the size for every doubling of the distance. Sizes step
// rather than grow smoothly because cells only line up between scans if they share a grid. The
// steps sit where the size is never more than a factor of 1.4 from the ray spacing (37 mm per m).
#define VOXEL_MIN_MM 25.0f
#define VOXEL_NEAR_MM 960.0f
#define VOXEL_LEVELS 5            // 25, 50, 100, 200, 400 mm
#define VHASH_BITS 14             // 16384 slots x 8 B = 128 kB in PSRAM, ~0.24 load at MAXPTS
#define VHASH_PROBES 8            // linear probing; a crowded run keeps the point rather than drop it
#define VHASH_TOMB 1ULL           // released slot: still probed through, but free to reuse (real keys set bit 63)
#define VSLOT_NONE 0xFFFFFFFFu    // a point that claimed no voxel
#define KP 1.0f                   // Mahony gains
#define KI 0.02f
#define KP_MOVING 0.05f           // Mahony gain while tracking position and moving: a hand move's
                                  //   acceleration must not be mistaken for a tilt
#define TRACK_POS 0               // 1 re-enables accelerometer position tracking (serial 't')
#define VEL_MAX_MMS 1500.0f
#define STILL_GYRO_DPS 2.5f       // stillness (zero-velocity update): rotation rate and accel jitter
#define STILL_ACC_G 0.008f        //   (change vs. its 0.25 s average) below these, hand-held...
#define STILL_MS 150              //   ...for this long
#define GRAV_LEARN_MS 500         // still this long -> refine the gravity reference

// ------------------------------------------------------------------ hardware
Arduino_DataBus *bus = new Arduino_ESP32QSPI(LCD_CS, LCD_SCLK, LCD_SDIO0, LCD_SDIO1, LCD_SDIO2, LCD_SDIO3);
Arduino_GFX *panel = new Arduino_SH8601(bus, -1, 0, false, LCD_WIDTH, LCD_HEIGHT);
Arduino_Canvas *gfx = new Arduino_Canvas(LCD_WIDTH, LCD_HEIGHT, panel, 0, 0, 0);
const int W = LCD_WIDTH, H = LCD_HEIGHT;  // 368 x 448 portrait

SensorQMI8658 qmi;
std::shared_ptr<Arduino_IIC_DriveBus> IIC_Bus = std::make_shared<Arduino_HWIIC>(IIC_SDA, IIC_SCL, &Wire);
void touchISR();
std::unique_ptr<Arduino_IIC> touch(new Arduino_FT3x68(IIC_Bus, FT3168_DEVICE_ADDRESS, DRIVEBUS_DEFAULT_VALUE, TP_INT, touchISR));
void touchISR() { touch->IIC_Interrupt_Flag = true; }

Preferences prefs;

// TCA9554 expander (0x20) P0-P2 = display/touch resets. Direct Wire access: the bundled
// ESP_IOExpander lib uses the legacy I2C driver and aborts at boot on core 3.x.
static void tcaWrite(uint8_t reg, uint8_t val) {
  Wire.beginTransmission(0x20); Wire.write(reg); Wire.write(val); Wire.endTransmission();
}

// Snap to the nearest +/- board axis if within ~25 deg (IMU axes are aligned with the PCB)
static V3 snapAxis(V3 a) {
  a = norm(a);
  float ax = fabsf(a.x), ay = fabsf(a.y), az = fabsf(a.z);
  const float c = 0.906f;
  if (ax >= ay && ax >= az && ax > c) return v3(a.x > 0 ? 1 : -1, 0, 0);
  if (ay >= ax && ay >= az && ay > c) return v3(0, a.y > 0 ? 1 : -1, 0);
  if (az > c) return v3(0, 0, a.z > 0 ? 1 : -1);
  return a;
}

// ------------------------------------------------------------------ orientation (Mahony 6-DOF)
// q rotates body -> world. World: Z up, +Y = heading at calibration.
float q0 = 1, q1 = 0, q2 = 0, q3 = 0;
float iex = 0, iey = 0, iez = 0;

static void mahony(float gx, float gy, float gz, float ax, float ay, float az, float dt, float kp) {
  float n = sqrtf(ax * ax + ay * ay + az * az);
  if (n > 0.85f && n < 1.15f) {  // only trust gravity when not accelerating much
    ax /= n; ay /= n; az /= n;
    float vx = 2 * (q1 * q3 - q0 * q2), vy = 2 * (q0 * q1 + q2 * q3), vz = q0 * q0 - q1 * q1 - q2 * q2 + q3 * q3;
    float ex = ay * vz - az * vy, ey = az * vx - ax * vz, ez = ax * vy - ay * vx;
    float ki = kp < KP ? 0 : KI;
    iex += ki * ex * dt; iey += ki * ey * dt; iez += ki * ez * dt;
    gx += kp * ex + iex; gy += kp * ey + iey; gz += kp * ez + iez;
  }
  float a = q0, b = q1, c = q2;
  q0 += (-b * gx - c * gy - q3 * gz) * 0.5f * dt;
  q1 += (a * gx + c * gz - q3 * gy) * 0.5f * dt;
  q2 += (a * gy - b * gz + q3 * gx) * 0.5f * dt;
  q3 += (a * gz + b * gy - c * gx) * 0.5f * dt;
  float r = 1.0f / sqrtf(q0 * q0 + q1 * q1 + q2 * q2 + q3 * q3);
  q0 *= r; q1 *= r; q2 *= r; q3 *= r;
}

static V3 rotBW(V3 v) {  // body -> world
  float r00 = 1 - 2 * (q2 * q2 + q3 * q3), r01 = 2 * (q1 * q2 - q0 * q3), r02 = 2 * (q1 * q3 + q0 * q2);
  float r10 = 2 * (q1 * q2 + q0 * q3), r11 = 1 - 2 * (q1 * q1 + q3 * q3), r12 = 2 * (q2 * q3 - q0 * q1);
  float r20 = 2 * (q1 * q3 - q0 * q2), r21 = 2 * (q2 * q3 + q0 * q1), r22 = 1 - 2 * (q1 * q1 + q2 * q2);
  return {r00 * v.x + r01 * v.y + r02 * v.z, r10 * v.x + r11 * v.y + r12 * v.z, r20 * v.x + r21 * v.y + r22 * v.z};
}

// Set q from a measured body "up" vector, with body forward F mapped to world +Y heading.
static void initPose(V3 upB, V3 F) {
  V3 u = norm(upB);
  V3 f = add(F, mul(u, -dot(F, u)));
  if (len(f) < 0.2f) {  // forward is near vertical: use any horizontal reference
    f = cross(u, fabsf(u.x) < 0.9f ? v3(1, 0, 0) : v3(0, 1, 0));
  }
  f = norm(f);
  V3 r = cross(f, u);
  // rows of world<-body matrix: X=r, Y=f, Z=u
  float m00 = r.x, m01 = r.y, m02 = r.z, m10 = f.x, m11 = f.y, m12 = f.z, m20 = u.x, m21 = u.y, m22 = u.z;
  float tr = m00 + m11 + m22;
  if (tr > 0) {
    float s = sqrtf(tr + 1.0f) * 2;
    q0 = 0.25f * s; q1 = (m21 - m12) / s; q2 = (m02 - m20) / s; q3 = (m10 - m01) / s;
  } else if (m00 > m11 && m00 > m22) {
    float s = sqrtf(1.0f + m00 - m11 - m22) * 2;
    q0 = (m21 - m12) / s; q1 = 0.25f * s; q2 = (m01 + m10) / s; q3 = (m02 + m20) / s;
  } else if (m11 > m22) {
    float s = sqrtf(1.0f + m11 - m00 - m22) * 2;
    q0 = (m02 - m20) / s; q1 = (m01 + m10) / s; q2 = 0.25f * s; q3 = (m12 + m21) / s;
  } else {
    float s = sqrtf(1.0f + m22 - m00 - m11) * 2;
    q0 = (m10 - m01) / s; q1 = (m02 + m20) / s; q2 = (m12 + m21) / s; q3 = 0.25f * s;
  }
  float n = 1.0f / sqrtf(q0 * q0 + q1 * q1 + q2 * q2 + q3 * q3);
  q0 *= n; q1 *= n; q2 *= n; q3 *= n;
  iex = iey = iez = 0;
}

// ------------------------------------------------------------------ calibration state
enum State { NEED_CAL, CAL_FLAT, CAL_FORWARD, CAL_FLAT_AGAIN, RUNNING };
volatile State state = NEED_CAL;
V3 gyroBias = {0, 0, 0};   // dps
V3 axisUp = {0, 0, -1};    // body axis pointing out of the screen when flat (measured up)
V3 axisFwd = {0, 1, 0};    // body axis toward the LiDAR
bool fwdValid = false, calValid = false;
V3 fanAxis;                // body direction ch19 tilts toward (perpendicular to axisFwd)
V3 axisRight, axisUpOrtho; // body right / up, both perpendicular to axisFwd (sensor-view camera)
V3 lidarOffB;              // body-frame lever arm IMU -> LiDAR (mm)

static void computeFanAxes() {
  V3 u = norm(add(axisUp, mul(axisFwd, -dot(axisUp, axisFwd))));
  // board's right side (looking at the screen, LiDAR edge away from you) = forward x up
  axisRight = norm(cross(axisFwd, u));
  axisUpOrtho = u;
  V3 a = FAN_HORIZONTAL ? axisRight : u;
  fanAxis = mul(a, FAN_CH19_POSITIVE ? 1.0f : -1.0f);
  lidarOffB = add(add(mul(axisFwd, LIDAR_FWD_MM), mul(u, -LIDAR_DOWN_MM)), mul(axisRight, -LIDAR_LEFT_MM));
}

static void saveCal() {
  prefs.putBytes("bias", &gyroBias, sizeof(V3));
  prefs.putBytes("up", &axisUp, sizeof(V3));
  prefs.putBytes("fwd", &axisFwd, sizeof(V3));
  prefs.putBool("fwdOk", fwdValid);
  prefs.putBool("calOk", calValid);
}

static void loadCal() {
  calValid = prefs.getBool("calOk", false);
  fwdValid = prefs.getBool("fwdOk", false);
  if (calValid) {
    prefs.getBytes("bias", &gyroBias, sizeof(V3));
    prefs.getBytes("up", &axisUp, sizeof(V3));
  }
  if (fwdValid) prefs.getBytes("fwd", &axisFwd, sizeof(V3));
  // reject a stored "up" that is not the screen normal or coincides with forward
  if (calValid && (fabsf(axisUp.z) < 0.9f || (fwdValid && fabsf(dot(axisUp, axisFwd)) > 0.5f))) calValid = false;
}

// Stillness detector: 1 s windows; still = gyro spread < 2 dps, accel spread < 0.03 g, |a| ~ 1 g
struct StillWin {
  uint32_t t0 = 0, n = 0;
  V3 sa = {0, 0, 0}, sg = {0, 0, 0};
  V3 amin, amax, gmin, gmax;
  void reset() { t0 = millis(); n = 0; sa = sg = v3(0, 0, 0); amin = gmin = v3(1e9, 1e9, 1e9); amax = gmax = v3(-1e9, -1e9, -1e9); }
  static void mm(V3 &lo, V3 &hi, V3 v) {
    lo.x = min(lo.x, v.x); lo.y = min(lo.y, v.y); lo.z = min(lo.z, v.z);
    hi.x = max(hi.x, v.x); hi.y = max(hi.y, v.y); hi.z = max(hi.z, v.z);
  }
  // returns 1 = still window done, -1 = window done but moving, 0 = still collecting
  int add(V3 a, V3 g, V3 &aMean, V3 &gMean) {
    sa = ::add(sa, a); sg = ::add(sg, g); n++;
    mm(amin, amax, a); mm(gmin, gmax, g);
    if (millis() - t0 < 1000) return 0;
    aMean = mul(sa, 1.0f / n); gMean = mul(sg, 1.0f / n);
    bool still = (gmax.x - gmin.x < 2 && gmax.y - gmin.y < 2 && gmax.z - gmin.z < 2) &&
                 (amax.x - amin.x < 0.03f && amax.y - amin.y < 0.03f && amax.z - amin.z < 0.03f) &&
                 fabsf(len(aMean) - 1.0f) < 0.08f;
    reset();
    return still ? 1 : -1;
  }
} stillWin;

// ------------------------------------------------------------------ shared data (sensor task -> UI)
struct Pt {
  int16_t x, y, z;  // world mm
  uint8_t nrm;      // surface normal, octahedral-encoded (4+4 bits), facing the sensor
  uint8_t refl;     // reflectivity: 16 * log2(signal strength + 1)
  uint32_t vslot;   // voxel-hash slot this point claimed, released when it is overwritten
};
Pt *pts = nullptr;
uint64_t *vhash = nullptr;         // voxel occupancy, 0 = free, else the voxel's packed key
volatile uint32_t nDup = 0;        // points suppressed as duplicates, for the ratio in the log
volatile bool dedup = true;        // serial 'd'
volatile uint32_t nPts = 0;           // total written; index = n % MAXPTS
volatile int16_t bbMin[3], bbMax[3];  // cloud bounding box (includes origin)
V3 livePt[NCH];                       // latest point per channel (world mm)
volatile bool liveValid[NCH];
volatile float yawDeg = 0, pitchDeg = 0;
V3 fwdWorld = {0, 1, 0};
V3 rightWorld = {1, 0, 0}, upWorld = {0, 0, 1};  // sensor right / up in world (sensor-view camera)
volatile float scanHz = 0;
volatile uint32_t badFrames = 0;
volatile int touchX = -1, touchY = -1;     // finger 1
volatile int touch2X = -1, touch2Y = -1;   // finger 2 (when touchN == 2)
volatile int touchN = 0;                   // fingers currently down
volatile bool touchDown = false;
volatile uint32_t touchIrqs = 0, touchReads = 0;
volatile uint16_t rawDist[NCH];  // latest raw distance per channel (for the serial "near" list)
volatile bool clearReq = false;
volatile bool resetReq = false;  // reset button: clear cloud, zero position, heading = current direction
volatile bool recording = true;  // false = paused: live rays still shown, nothing added to the cloud
volatile uint32_t calMsgUntil = 0;
volatile bool notFlat = false;
volatile bool trackPos = false;      // accelerometer position tracking on/off (serial 't', TRACK_POS)
V3 sensorPos = {0, 0, 0};            // world mm, IMU / board centre (only moves while trackPos)
V3 lidarPos = {0, 0, 0};             // world mm, LiDAR origin = sensorPos + rotated lever arm
V3 sensorVel = {0, 0, 0};            // mm/s
V3 gravWorld = {0, 0, 1};            // measured gravity in world frame (g), refined while still
volatile bool posStill = true;
volatile bool imuLog = false;        // serial 'l': per-sample tracking log ("I ..." lines)
volatile bool zeroPosReq = false;    // serial 'z': zero position + velocity, keep the cloud
// Serial 'v': draw each point as a square sized to the ray spacing at its range instead of a 2x2 dot.
// The fan diverges, so samples on a surface sit RAY_PITCH_DEG * range apart: a splat that closes
// that gap grows with range, which perspective then cancels back to a near-constant size on screen.
// Overlapping splats need a depth test, otherwise a far surface drawn later paints over a near one.
volatile bool splatMode = true;
uint16_t *zbuf = nullptr;            // view-axis depth per pixel, 2 mm units biased by 32768
// Serial 's': stream the cloud to the Godot viewer as binary frames (see stream.h). The chatty
// human-readable logs go quiet while it runs, so the port carries nothing but frames.
volatile bool streamMode = false;
volatile bool streamStartReq = false;  // serial 'S': greet a newly connected viewer, even if already streaming
volatile bool streamClearReq = false;  // the cloud was wiped: tell the viewer to drop its copy

static void clearCloud() {
  nPts = 0;
  nDup = 0;
  streamClearReq = true;
  if (vhash) memset(vhash, 0, (size_t)(1u << VHASH_BITS) * sizeof(uint64_t));
  sensorPos = sensorVel = v3(0, 0, 0);
  for (int i = 0; i < 3; i++) { bbMin[i] = 0; bbMax[i] = 0; }
  for (int i = 0; i < NCH; i++) liveValid[i] = false;
}

#include "stream.h"

// Unit normal <-> 1 byte, octahedral mapping with 4 bits per coordinate (~10 deg resolution)
static uint8_t encNormal(V3 n) {
  float s = fabsf(n.x) + fabsf(n.y) + fabsf(n.z);
  float u = n.x / s, v = n.y / s;
  if (n.z < 0) {
    float fu = (1 - fabsf(v)) * (u >= 0 ? 1 : -1), fv = (1 - fabsf(u)) * (v >= 0 ? 1 : -1);
    u = fu; v = fv;
  }
  int iu = constrain((int)lroundf((u + 1) * 7.5f), 0, 15), iv = constrain((int)lroundf((v + 1) * 7.5f), 0, 15);
  return iu | (iv << 4);
}
static V3 decNormal(uint8_t c) {
  float u = (c & 15) / 7.5f - 1, v = (c >> 4) / 7.5f - 1;
  V3 n = v3(u, v, 1 - fabsf(u) - fabsf(v));
  if (n.z < 0) {
    float ou = n.x;
    n.x = (1 - fabsf(n.y)) * (ou >= 0 ? 1 : -1);
    n.y = (1 - fabsf(ou)) * (n.y >= 0 ? 1 : -1);
  }
  return norm(n);
}

// ------------------------------------------------------------------ sensor task (core 0): LiDAR, IMU, touch, button
static V3 lastAdded[NCH];
static V3 sweepRef[NCH];        // last point used as the far end of the sweep tangent, per channel
static V3 sweepDir[NCH];        // latest sweep tangent direction, per channel
static uint32_t sweepAt[NCH];   // when sweepDir was measured (ms)

// Same surface if the range doesn't jump by more than this between neighbouring samples
static bool sameSurface(V3 a, V3 b, float d) { return len(add(a, mul(b, -1))) < max(60.0f, d * 0.12f); }

// Voxel size for a point this far from the sensor. The viewer's NovaProtocol.voxel_at has to agree.
static inline int voxelLevel(float range) {
  int l = 0;
  while (l < VOXEL_LEVELS - 1 && range > VOXEL_NEAR_MM * (1 << l)) l++;
  return l;
}
static inline float voxelSize(float range) { return VOXEL_MIN_MM * (1 << voxelLevel(range)); }

// Which voxel a point falls in: 20 bits per axis, and the size level in 3 bits so that cells of
// different sizes never match. floorf, not a cast, or the cell straddling zero would be twice as
// wide as the rest. World coordinates are clamped to +/-32000 mm, so 20 bits is plenty. Bit 63
// marks the slot used, so a zero slot always means free.
static inline uint64_t voxelKey(V3 p, float range) {
  const int level = voxelLevel(range);
  const float size = VOXEL_MIN_MM * (1 << level);
  int32_t vx = (int32_t)floorf(p.x / size), vy = (int32_t)floorf(p.y / size), vz = (int32_t)floorf(p.z / size);
  return (1ULL << 63) | ((uint64_t)level << 60) | ((uint64_t)(vx & 0xFFFFF) << 40) |
         ((uint64_t)(vy & 0xFFFFF) << 20) | (uint64_t)(vz & 0xFFFFF);
}

// Claim a point's voxel; true means it was already taken, so this point is a duplicate. Slots hold
// the whole key rather than a hash of it, so distinct voxels can never be confused for each other
// and no real point is ever dropped. Only the probe index is hashed. On a miss the slot that was
// claimed comes back in *slot, so the point can hand its voxel back when it is overwritten.
static bool voxelTaken(V3 p, float range, uint32_t *slot) {
  *slot = VSLOT_NONE;
  if (!vhash) return false;
  const uint64_t k = voxelKey(p, range);
  uint32_t h = (uint32_t)(k ^ (k >> 32)) * 0x9e3779b1u;
  h ^= h >> 15;
  const uint32_t mask = (1u << VHASH_BITS) - 1;
  uint32_t i = h & mask;
  uint32_t tomb = VSLOT_NONE;
  for (int n = 0; n < VHASH_PROBES; n++) {
    uint64_t s = vhash[i];
    if (s == VHASH_TOMB) {
      if (tomb == VSLOT_NONE) tomb = i;  // reusable, but keep probing: the key may be further along
    } else if (s == 0) {
      uint32_t t = tomb == VSLOT_NONE ? i : tomb;
      vhash[t] = k;
      *slot = t;
      return false;
    } else if (s == k) {
      return true;
    }
    i = (i + 1) & mask;
  }
  if (tomb != VSLOT_NONE) { vhash[tomb] = k; *slot = tomb; return false; }
  return false;  // crowded run: keep the point, a stray duplicate beats losing a real one
}

// Hand a voxel back when its point falls out of the rolling window, so the surface can be scanned
// again. A slot in the middle of a probe run has to stay occupied as a tombstone or the run would
// break; one at the end can go fully free, and so can the tombstones that led up to it.
static void voxelRelease(uint32_t slot) {
  if (!vhash || slot == VSLOT_NONE) return;
  const uint32_t mask = (1u << VHASH_BITS) - 1;
  if (vhash[(slot + 1) & mask] != 0) { vhash[slot] = VHASH_TOMB; return; }
  vhash[slot] = 0;
  for (uint32_t i = (slot - 1) & mask; vhash[i] == VHASH_TOMB; i = (i - 1) & mask) vhash[i] = 0;
}

// Surface normal from two tangents: along the fan (neighbouring channel in this scan) and along the
// sweep (same channel, earlier scan). Without a usable sweep tangent, assume the surface is tilted
// only along the fan and otherwise faces the sensor.
static V3 estimateNormal(uint8_t ch, V3 p, V3 ray, float d) {
  V3 tFan = {0, 0, 0};
  int nb = ch > 0 ? ch - 1 : 1;  // ch0: channel 1 of the previous scan
  if (liveValid[nb] && sameSurface(p, livePt[nb], d)) tFan = norm(add(p, mul(livePt[nb], -1)));

  V3 tSweep = {0, 0, 0};
  float moved = len(add(p, mul(sweepRef[ch], -1)));
  if (moved >= 30.0f && moved < max(150.0f, d * 0.15f)) {
    sweepDir[ch] = norm(add(p, mul(sweepRef[ch], -1)));
    sweepAt[ch] = millis();
    sweepRef[ch] = p;
  } else if (moved >= max(150.0f, d * 0.15f)) {
    sweepRef[ch] = p;  // jumped to another surface: start over
    sweepAt[ch] = 0;
  }
  if (sweepAt[ch] && millis() - sweepAt[ch] < 400) tSweep = sweepDir[ch];

  V3 back = mul(ray, -1);  // from the point towards the sensor
  V3 n;
  if (len(tFan) > 0.5f && len(tSweep) > 0.5f && fabsf(dot(tFan, tSweep)) < 0.9f) {
    n = norm(cross(tFan, tSweep));
  } else if (len(tFan) > 0.5f) {
    n = norm(add(back, mul(tFan, -dot(back, tFan))));
  } else if (len(tSweep) > 0.5f) {
    n = norm(add(back, mul(tSweep, -dot(back, tSweep))));
  } else {
    n = back;
  }
  return dot(n, back) < 0 ? mul(n, -1) : n;
}

static void onLidarFrame(uint8_t ch, uint16_t d, uint16_t peak) {
  rawDist[ch] = d;
  if (state != RUNNING) return;
  if (d == 0xFFFF || d < MIN_DIST_MM) { liveValid[ch] = false; return; }
  float e = (-20.0f + ch * 40.0f / 19.0f) * DEG_TO_RAD;
  V3 dirB = add(mul(axisFwd, cosf(e)), mul(fanAxis, sinf(e)));
  V3 ray = rotBW(dirB);
  V3 p = add(lidarPos, mul(ray, (float)d));
  V3 n = estimateNormal(ch, p, ray, d);
  livePt[ch] = p;
  liveValid[ch] = true;
  if (!recording) return;
  // skip near-duplicates when the device is still
  V3 dlt = add(p, mul(lastAdded[ch], -1));
  if (len(dlt) < max(15.0f, d * 0.01f)) return;
  // ...and anywhere this voxel is still filled by a point inside the window
  uint32_t slot = VSLOT_NONE;
  if (dedup && voxelTaken(p, (float)d, &slot)) { nDup = nDup + 1; return; }
  lastAdded[ch] = p;
  int16_t c[3] = {(int16_t)constrain(p.x, -32000.f, 32000.f), (int16_t)constrain(p.y, -32000.f, 32000.f),
                  (int16_t)constrain(p.z, -32000.f, 32000.f)};
  uint8_t refl = (uint8_t)min(255.0f, 16.0f * log2f((float)peak + 1));
  Pt &q = pts[nPts % MAXPTS];
  if (nPts >= MAXPTS) voxelRelease(q.vslot);  // this slot holds the oldest point: it is being deleted now
  q.x = c[0]; q.y = c[1]; q.z = c[2];
  q.nrm = encNormal(n);
  q.refl = refl;
  q.vslot = slot;
  for (int k = 0; k < 3; k++) { if (c[k] < bbMin[k]) bbMin[k] = c[k]; if (c[k] > bbMax[k]) bbMax[k] = c[k]; }
  nPts = nPts + 1;
}

static void sensorTask(void *) {
  uint8_t buf[9]; int idx = 0;
  uint32_t lastImuUs = micros(), lastTouch = 0, scanCount = 0, hzT0 = millis(), hzS0 = 0;
  bool btnPrev = true; uint32_t btnDownAt = 0;
  bool longFired = false;

  for (;;) {
    // ---- LiDAR
    while (Serial1.available()) {
      uint8_t b = Serial1.read();
      if (idx == 0 && b != 0x59) continue;
      if (idx == 1 && b != 0x59) { idx = 0; continue; }
      buf[idx++] = b;
      if (idx < 9) continue;
      idx = 0;
      uint8_t sum = 0;
      for (int i = 0; i < 8; i++) sum += buf[i];
      if (sum != buf[8]) { badFrames = badFrames + 1; continue; }
      if (buf[7] >= NCH) continue;
      onLidarFrame(buf[7], buf[2] | (buf[3] << 8), buf[4] | (buf[5] << 8));
      if (buf[7] == NCH - 1) {
        scanCount++;
        if (streamMode) continue;
        // per-scan channel strip for debugging: ch0 ... ch19, '#' <40cm, '+' <1m, '.' farther, ' ' none
        char strip[NCH + 1];
        for (int c = 0; c < NCH; c++) {
          uint16_t d = rawDist[c];
          strip[c] = (d == 0xFFFF || d == 0) ? ' ' : d < 400 ? '#' : d < 1000 ? '+' : '.';
        }
        strip[NCH] = 0;
        Serial.printf("scan |%s| ch0..ch19\n", strip);
      }
    }
    if (millis() - hzT0 >= 1000) { scanHz = (scanCount - hzS0) * 1000.0f / (millis() - hzT0); hzT0 = millis(); hzS0 = scanCount; }

    // ---- clear request (serial 'c'): wipe the cloud only
    if (clearReq) {
      clearCloud();
      for (int c = 0; c < NCH; c++) lastAdded[c] = v3(1e9f, 1e9f, 1e9f);
      clearReq = false;
    }

    // ---- BOOT button
    bool btn = digitalRead(BOOT_BTN);
    if (!btn && btnPrev) { btnDownAt = millis(); longFired = false; }
    if (!btn && !longFired && millis() - btnDownAt >= 2000) {
      // held 2 s: forget everything (RAM + NVS) and restart the full setup
      longFired = true;
      prefs.clear();
      calValid = fwdValid = false;
      gyroBias = v3(0, 0, 0);
      clearCloud();
      state = CAL_FLAT;
      notFlat = false;
      stillWin.reset();
    }
    if (btn && !btnPrev && !longFired && millis() - btnDownAt > 40) {  // short press released
      state = CAL_FLAT;
      notFlat = false;
      stillWin.reset();
    }
    btnPrev = btn;

    // ---- IMU
    if (qmi.getDataReady()) {
      V3 a, g;
      qmi.getAccelerometer(a.x, a.y, a.z);
      qmi.getGyroscope(g.x, g.y, g.z);
      uint32_t now = micros();
      float dt = min((now - lastImuUs) * 1e-6f, 0.05f);
      lastImuUs = now;

      V3 aMean, gMean;
      if (state == CAL_FLAT || state == CAL_FLAT_AGAIN) {
        int r = stillWin.add(a, g, aMean, gMean);
        // "Flat" = IMU Z axis (screen normal on this board) within ~25 deg of vertical.
        bool flat = r == 1 && fabsf(norm(aMean).z) > 0.9f;
        if (r == 1) notFlat = !flat;
        bool ok = flat;
        if (ok) {
          gyroBias = gMean;
          axisUp = snapAxis(aMean);
          calValid = true;
          if (!fwdValid) {
            state = CAL_FORWARD;
          } else {
            computeFanAxes();
            initPose(aMean, axisFwd);
            gravWorld = v3(0, 0, len(aMean));
            saveCal();
            clearCloud();
            calMsgUntil = millis() + 1500;
            stillWin.reset();
            state = RUNNING;
          }
        }
      } else if (state == CAL_FORWARD) {
        int r = stillWin.add(a, g, aMean, gMean);
        if (r == 1 && fabsf(norm(aMean).z) < 0.5f) {  // board upright: LiDAR pointing up
          V3 f = snapAxis(aMean);
          axisFwd = norm(add(f, mul(axisUp, -dot(f, axisUp))));
          fwdValid = true;
          state = CAL_FLAT_AGAIN;
          notFlat = false;
          stillWin.reset();
        }
      } else if (state == RUNNING) {
        // Zero-rate update: whenever the device is still for a 1 s window, refine the gyro bias
        // (yaw is not observable from gravity, so this is what keeps heading drift down).
        if (stillWin.add(a, g, aMean, gMean) == 1) gyroBias = add(mul(gyroBias, 0.5f), mul(gMean, 0.5f));
        V3 gc = add(g, mul(gyroBias, -1));
        mahony(gc.x * DEG_TO_RAD, gc.y * DEG_TO_RAD, gc.z * DEG_TO_RAD, a.x, a.y, a.z, dt,
               trackPos && !posStill ? KP_MOVING : KP);
        V3 fw = rotBW(axisFwd);
        fwdWorld = fw;
        rightWorld = rotBW(axisRight);
        upWorld = rotBW(axisUpOrtho);
        yawDeg = atan2f(fw.x, fw.y) * RAD_TO_DEG;
        pitchDeg = asinf(constrain(fw.z, -1.f, 1.f)) * RAD_TO_DEG;

        // ---- position tracking: double-integrate world-frame linear acceleration
        static V3 linLP = {0, 0, 0}, aSlow = a;
        static float gyroLP = 0, jitLP = 0;
        static uint32_t stillSince = 0;
        static bool trackPrev = false;
        V3 aw = rotBW(a);
        V3 lin = add(aw, mul(gravWorld, -1));  // g
        linLP = add(mul(linLP, 0.9f), mul(lin, 0.1f));
        gyroLP = 0.9f * gyroLP + 0.1f * len(gc);
        // Stillness from how much the accel is changing, not its offset from gravWorld: an offset
        // test can never pass while gravWorld is wrong, and gravWorld is only refined when still.
        aSlow = add(mul(aSlow, 0.98f), mul(a, 0.02f));
        jitLP = 0.9f * jitLP + 0.1f * len(add(a, mul(aSlow, -1)));
        if (resetReq) {
          // clear + reset: current pose becomes the origin, heading = current LiDAR direction
          initPose(aSlow, axisFwd);
          gravWorld = v3(0, 0, len(aSlow));
          clearCloud();
          for (int c = 0; c < NCH; c++) lastAdded[c] = v3(1e9f, 1e9f, 1e9f);
          linLP = v3(0, 0, 0);
          resetReq = false;
        }
        bool stillNow = gyroLP < STILL_GYRO_DPS && jitLP < STILL_ACC_G;
        if (!stillNow) stillSince = millis();
        bool still = millis() - stillSince >= STILL_MS;
        posStill = still;
        if (millis() - stillSince >= GRAV_LEARN_MS) gravWorld = add(mul(gravWorld, 0.98f), mul(aw, 0.02f));
        if (trackPos != trackPrev) { sensorVel = v3(0, 0, 0); trackPrev = trackPos; }
        if (zeroPosReq) { sensorPos = sensorVel = v3(0, 0, 0); zeroPosReq = false; }
        static float moveT = 0;  // s since the last still moment
        static bool stillPrev = true;
        if (trackPos) {
          if (still) {
            // Back at rest, so any velocity left is integration error. Assuming it built up
            // linearly over the move, it added v*T/2 of false displacement: take that back out.
            if (!stillPrev) sensorPos = add(sensorPos, mul(sensorVel, -0.5f * moveT));
            sensorVel = v3(0, 0, 0);
            moveT = 0;
          } else {
            sensorVel = add(sensorVel, mul(linLP, 9806.65f * dt));  // g -> mm/s^2
            float sp = len(sensorVel);
            if (sp > VEL_MAX_MMS) sensorVel = mul(sensorVel, VEL_MAX_MMS / sp);
            sensorPos = add(sensorPos, mul(sensorVel, dt));
            moveT += dt;
          }
        }
        stillPrev = still;
        lidarPos = add(sensorPos, rotBW(lidarOffB));
        if (imuLog && !streamMode) {
          // I ms lin(0.1 mg, world, raw) gyroLP(0.1 dps) jitLP(0.1 mg) still vel(mm/s) pos(mm)
          Serial.printf("I %lu %d %d %d %d %d %d %d %d %d %d %d %d\n", (unsigned long)millis(), (int)(lin.x * 1e4f),
                        (int)(lin.y * 1e4f), (int)(lin.z * 1e4f), (int)(gyroLP * 10), (int)(jitLP * 1e4f),
                        (int)still, (int)sensorVel.x,
                        (int)sensorVel.y, (int)sensorVel.z, (int)sensorPos.x, (int)sensorPos.y, (int)sensorPos.z);
          static uint32_t gLogAt = 0;
          if (millis() - gLogAt > 1000) {
            gLogAt = millis();
            Serial.printf("G %.4f %.4f %.4f fw %.3f %.3f %.3f\n", gravWorld.x, gravWorld.y, gravWorld.z, fw.x, fw.y, fw.z);
          }
        }
      }
    }

    // ---- touch (all I2C stays on this task). Read only on TP_INT: the FT3168 sleeps
    // and NACKs when idle. No interrupt for 80 ms = finger lifted.
    if (touch->IIC_Interrupt_Flag) {
      touch->IIC_Interrupt_Flag = false;
      touchIrqs = touchIrqs + 1;
      int fingers = (int)touch->IIC_Read_Device_Value(touch->Arduino_IIC_Touch::Value_Information::TOUCH_FINGER_NUMBER);
      if (fingers > 0) {
        if (fingers >= 2) {
          touchX = (int)touch->IIC_Read_Device_Value(touch->Arduino_IIC_Touch::Value_Information::TOUCH1_COORDINATE_X);
          touchY = (int)touch->IIC_Read_Device_Value(touch->Arduino_IIC_Touch::Value_Information::TOUCH1_COORDINATE_Y);
          touch2X = (int)touch->IIC_Read_Device_Value(touch->Arduino_IIC_Touch::Value_Information::TOUCH2_COORDINATE_X);
          touch2Y = (int)touch->IIC_Read_Device_Value(touch->Arduino_IIC_Touch::Value_Information::TOUCH2_COORDINATE_Y);
          touchN = 2;
        } else {
          touchX = (int)touch->IIC_Read_Device_Value(touch->Arduino_IIC_Touch::Value_Information::TOUCH_COORDINATE_X);
          touchY = (int)touch->IIC_Read_Device_Value(touch->Arduino_IIC_Touch::Value_Information::TOUCH_COORDINATE_Y);
          touchN = 1;
        }
        touchDown = true;
        lastTouch = millis();
        touchReads = touchReads + 1;
      }
    }
    if (touchDown && millis() - lastTouch > 80) { touchDown = false; touchN = 0; }
    vTaskDelay(1);
  }
}

// ------------------------------------------------------------------ rendering (core 1)
enum DragMode { DM_ROTATE, DM_MOVE, DM_ZOOM };
DragMode dragMode = DM_ROTATE;  // cycled by the on-screen button
// top bar: four equal buttons spread across the width, left to right:
// clear + reset, colour mode, sensor view, drag mode
const int BTN_MARGIN = 4, BTN_GAP = 6, BTN_H = 43, BTN_Y = 3;
const int BTN_W = (368 - 2 * BTN_MARGIN - 3 * BTN_GAP) / 4;
const int RBTN_X = BTN_MARGIN, CBTN_X = RBTN_X + BTN_W + BTN_GAP, FBTN_X = CBTN_X + BTN_W + BTN_GAP,
          BTN_X = FBTN_X + BTN_W + BTN_GAP;
const int RBTN_W = BTN_W;
// hit test: the button plus half the gap on each side, and a little below the bar
static bool inBtnAt(int bx, float x, float y) {
  return x >= bx - BTN_GAP / 2 && x < bx + BTN_W + BTN_GAP / 2 && y <= BTN_Y + BTN_H + 8;
}
static bool inBtn(float x, float y) { return inBtnAt(BTN_X, x, y) || (x >= BTN_X && y <= BTN_Y + BTN_H + 8); }
static bool inFollowBtn(float x, float y) { return inBtnAt(FBTN_X, x, y); }
static bool inColorBtn(float x, float y) { return inBtnAt(CBTN_X, x, y); }
static bool inResetBtn(float x, float y) { return inBtnAt(RBTN_X, x, y) || (x < RBTN_X && y <= BTN_Y + BTN_H + 8); }
uint32_t resetFlashUntil = 0;
bool followSensor = false;    // camera rides on the sensor, looking along the beam (perspective)
float followZoom = 1.0f;      // focal length multiplier in sensor view
const float FOLLOW_HFOV_DEG = 70.0f;
const float FOLLOW_NEAR_MM = 50.0f;
const int TOP = 46;     // status bar height
const int BOT = 22;     // hint bar height
float camAz = 0, camEl = 89;  // degrees; az 0 = looking along initial heading, from behind
float viewScale = 0.1f;       // px per mm (smoothed)
V3 pivot = {0, 0, 0};
V3 userPan = {0, 0, 0};       // world-mm offset of the view centre (two-finger drag)
float userZoom = 1.0f;        // multiplies the auto-fit scale (pinch)
const float VIEW_SPAN_MM = 3000.0f;  // default zoom: 3 m from screen edge to screen edge
const float CAM_AZ0 = 0, CAM_EL0 = 89;  // default view: top-down, initial heading = up on screen
// Point colour = distance from the LiDAR's current position: red (near) .. blue (the furthest
// surfaces, see fitScales). Indexed by distance squared, which saves a square root per point.
const int DLUT_N = 1024;
uint16_t dlut[DLUT_N];

static uint16_t hsv565(float h, float s, float v) {
  float c = v * s, x = c * (1 - fabsf(fmodf(h / 60.0f, 2) - 1)), m = v - c, r, g, b;
  if (h < 60) { r = c; g = x; b = 0; } else if (h < 120) { r = x; g = c; b = 0; }
  else if (h < 180) { r = 0; g = c; b = x; } else if (h < 240) { r = 0; g = x; b = c; }
  else if (h < 300) { r = x; g = 0; b = c; } else { r = c; g = 0; b = x; }
  return RGB565((uint8_t)((r + m) * 255), (uint8_t)((g + m) * 255), (uint8_t)((b + m) * 255));
}

// The viewer's palettes, see palette.gdshaderinc: Turbo for distance, Inferno for reflectivity.
static uint16_t rgb565f(float r, float g, float b) {
  return RGB565((uint8_t)(constrain(r, 0.0f, 1.0f) * 255), (uint8_t)(constrain(g, 0.0f, 1.0f) * 255),
                (uint8_t)(constrain(b, 0.0f, 1.0f) * 255));
}
static float poly(const float *c, int n, float x) {
  float y = 0;
  while (n--) y = y * x + c[n];
  return y;
}
static uint16_t turbo(float x) {
  static const float R[] = {0.13572138f, 4.61539260f, -42.66032258f, 132.13108234f, -152.94239396f, 59.28637943f};
  static const float G[] = {0.09140261f, 2.19418839f, 4.84296658f, -14.18503333f, 4.27729857f, 2.82956604f};
  static const float B[] = {0.10667330f, 12.64194608f, -60.58204836f, 110.36276771f, -89.90310912f, 27.34824973f};
  return rgb565f(poly(R, 6, x), poly(G, 6, x), poly(B, 6, x));
}
static uint16_t inferno(float x) {
  static const float R[] = {0.00021894f, 0.10651342f, 11.60249308f, -41.70399613f, 77.16293570f, -71.31942824f, 25.13112622f};
  static const float G[] = {0.00165100f, 0.56395644f, -3.97285397f, 17.43639888f, -33.40235894f, 32.62606426f, -12.24266895f};
  static const float B[] = {-0.01948090f, 3.93271239f, -15.94239411f, 44.35414520f, -81.80730926f, 73.20951986f, -23.07032500f};
  return rgb565f(poly(R, 7, x), poly(G, 7, x), poly(B, 7, x));
}
static uint16_t distColor(float t) { return turbo(0.95f - 0.87f * min<float>(t, 1.0f)); }
uint16_t rlut[256];  // the darkest end is left out: the background is black
static uint16_t reflColor(float t) { return inferno(0.22f + 0.78f * t); }

// log2 from the bits of the float, within 0.09. Once per point and frame, so it has to be cheap.
static inline float fastLog2(float v) {
  uint32_t b;
  memcpy(&b, &v, 4);
  return b * (1.0f / 8388608.0f) - 127.0f;
}

// Colour scales, stretched over what is in the cloud and leaving out its most extreme points.
float distSpan = 3000.0f;           // mm, the far end of the distance colours
float reflLo = 0, reflHi = 255;     // ends of the reflectivity colours
float reflPerOctave = 0;            // change of refl per doubling of the distance, taken out again

static void fitScales(V3 sp) {
  static uint32_t at = 0;
  if (millis() - at < SCALE_FIT_MS) return;
  at = millis();
  const uint32_t total = nPts, cnt = min<uint32_t>(total, MAXPTS);
  if (cnt < 100) return;
  const uint32_t step = cnt / 1000 + 1;
  static uint16_t dh[160], rh[256];  // 100 mm bins, and 4-unit bins from -256
  memset(dh, 0, sizeof(dh));
  memset(rh, 0, sizeof(rh));
  auto octave = [&](const Pt &q) {
    float dx = q.x - sp.x, dy = q.y - sp.y, dz = q.z - sp.z;
    return 0.5f * fastLog2(max<float>(dx * dx + dy * dy + dz * dz, 2500.0f));
  };
  // Far surfaces return less light. How much less is read off the cloud: the slope of refl over the
  // distance, if the distances differ enough to tell. It can only fall.
  float n = 0, mx = 0, my = 0, xx = 0, xy = 0;
  for (uint32_t i = 0; i < cnt; i += step) { n++; mx += octave(pts[i]); my += pts[i].refl; }
  mx /= n; my /= n;
  for (uint32_t i = 0; i < cnt; i += step) {
    float x = octave(pts[i]) - mx;
    xx += x * x; xy += x * (pts[i].refl - my);
  }
  const float slope = xx / n > 0.05f ? constrain(xy / xx, -40.0f, 0.0f) : 0.0f;
  for (uint32_t i = 0; i < cnt; i += step) {
    float o = octave(pts[i]);
    dh[min<int>((int)(exp2f(o) / 100.0f), 159)]++;
    rh[constrain((int)((pts[i].refl - slope * o + 256.0f) / 4.0f), 0, 255)]++;
  }
  auto below = [&](const uint16_t *h, int bins, float share) {
    float left = n * share;
    for (int b = 0; b < bins; b++) if ((left -= h[b]) <= 0) return b;
    return bins - 1;
  };
  distSpan += (max<float>((below(dh, 160, 0.98f) + 1) * 100.0f, 500.0f) - distSpan) * 0.5f;
  float lo = below(rh, 256, 0.02f) * 4.0f - 256.0f, hi = (below(rh, 256, 0.98f) + 1) * 4.0f - 256.0f;
  float more = max<float>(16.0f - (hi - lo), 0.0f) * 0.5f;
  reflPerOctave = slope;
  reflLo = lo - more; reflHi = hi + more;
}

// Colour modes (cycled by the colour button): distance from the LiDAR, surface orientation, reflectivity
enum ColorMode { CM_DIST, CM_SURF, CM_REFL };
ColorMode colorMode = CM_DIST;
// Surface orientation: floors (facing up) white, ceilings (facing down) grey, walls coloured by the
// compass direction they face, slanted surfaces in between.
uint16_t nlut[256];
static uint16_t surfColor(V3 n) {
  float horiz = sqrtf(n.x * n.x + n.y * n.y);
  float hue = atan2f(n.y, n.x) * RAD_TO_DEG;
  if (hue < 0) hue += 360;
  float val = n.z < 0 ? 1.0f + 0.5f * n.z : 1.0f;
  return hsv565(hue, constrain((horiz - 0.15f) * 1.5f, 0.0f, 1.0f), val);  // ~10 deg of encoding error -> still white
}

static void centerText(const char *s, int y, int size, uint16_t col) {
  gfx->setTextSize(size);
  gfx->setTextColor(col);
  gfx->setCursor((W - (int)strlen(s) * 6 * size) / 2, y);
  gfx->print(s);
}

static void renderCalScreen() {
  gfx->fillScreen(BLACK);
  centerText("NOVA20 3D", 40, 3, WHITE);
  uint16_t hi = RGB565(255, 200, 60), lo = RGB565(150, 150, 160);
  switch (state) {
    case NEED_CAL:
      centerText("Lay the board FLAT,", 170, 2, hi);
      centerText("screen up, then press", 196, 2, hi);
      centerText("the BOOT button", 222, 2, hi);
      break;
    case CAL_FLAT:
    case CAL_FLAT_AGAIN:
      centerText(state == CAL_FLAT ? "Calibrating..." : "Now lay it FLAT again", 180, 2, hi);
      centerText("keep it flat and still", 210, 2, lo);
      if (notFlat) centerText("NOT FLAT - lay it down", 250, 2, RED);
      break;
    case CAL_FORWARD:
      centerText("One-time setup:", 160, 2, hi);
      centerText("point the LiDAR at", 190, 2, hi);
      centerText("the CEILING, hold still", 216, 2, hi);
      break;
    default: break;
  }
  centerText("BOOT: press = calibrate", H - 40, 1, lo);
  centerText("hold 2s = recalibrate from scratch", H - 26, 1, lo);
  gfx->flush();
}

static void renderCloud() {
  uint16_t *fb = gfx->getFramebuffer();
  gfx->fillScreen(BLACK);

  // view basis: orthographic orbit camera, or perspective camera on the sensor
  V3 f, r, u;
  if (followSensor) {
    f = fwdWorld; r = rightWorld; u = upWorld;
  } else {
    float az = camAz * DEG_TO_RAD, el = camEl * DEG_TO_RAD;
    f = v3(sinf(az) * cosf(el), cosf(az) * cosf(el), -sinf(el));
    r = v3(cosf(az), -sinf(az), 0);
    u = cross(r, f);
  }

  // auto fit: bounding sphere of the cloud, smoothed
  V3 lo = v3(bbMin[0], bbMin[1], bbMin[2]), hi = v3(bbMax[0], bbMax[1], bbMax[2]);
  V3 c = mul(add(lo, hi), 0.5f);
  // fixed default scale: VIEW_SPAN_MM across the screen width, centred on the sensor
  float target = W / VIEW_SPAN_MM * userZoom;
  float rad = 0.5f * VIEW_SPAN_MM / userZoom;  // half the visible span (mm), for the pointer length
  viewScale += (target - viewScale) * 0.35f;
  V3 sp = lidarPos;
  V3 pivTarget = add(userPan, sp);  // the view follows the sensor as it moves
  pivot = add(pivot, mul(add(pivTarget, mul(pivot, -1)), 0.35f));
  const float cx = W / 2, cy = TOP + (H - TOP - BOT) / 2;
  fitScales(sp);
  const float d2k = (DLUT_N - 1) / (distSpan * distSpan);
  const float reflK = 255.0f / (reflHi - reflLo);

  // precompute projection coefficients: sx = ax*x + ay*y + az*z + a0
  float s = viewScale;
  float rx = r.x * s, ry = r.y * s, rz = r.z * s, r0 = cx - dot(pivot, r) * s;
  float ux = u.x * s, uy = u.y * s, uz = u.z * s, u0 = cy + dot(pivot, u) * s;

  // perspective (sensor view): camera at the sensor origin, focal length in px
  const float fp = (W * 0.5f) / tanf(FOLLOW_HFOV_DEG * 0.5f * DEG_TO_RAD) * followZoom;

  const ColorMode cm = colorMode;

  // splat sizing: world size = range * ray pitch, so the px size needs the point's depth either way
  const bool splat = splatMode && zbuf;
  const bool dd = dedup;
  const float rayPitch = RAY_PITCH_DEG * DEG_TO_RAD;
  const int YLO = TOP, YHI = H - BOT - 1;
  if (splat) {
    for (int py = YLO; py <= YHI; py++) memset(zbuf + py * W, 0xFF, W * sizeof(uint16_t));
  }
  // orthographic view-axis depth: dot(p - pivot, f)
  const float f0 = -dot(pivot, f);

  uint32_t n = nPts, cnt = min<uint32_t>(n, MAXPTS);
  for (uint32_t i = 0; i < cnt; i++) {
    const Pt &q = pts[i];
    float x = q.x, y = q.y, z = q.z;
    float dx = x - sp.x, dy = y - sp.y, dz = z - sp.z;
    float d2 = dx * dx + dy * dy + dz * dz;
    int sx, sy;
    float pxScale, depth;  // px per mm at this point, and mm along the view axis
    if (followSensor) {
      x = dx; y = dy; z = dz;
      float zc = f.x * x + f.y * y + f.z * z;
      if (zc < FOLLOW_NEAR_MM) continue;
      float k = fp / zc;
      sx = (int)(cx + (r.x * x + r.y * y + r.z * z) * k);
      sy = (int)(cy - (u.x * x + u.y * y + u.z * z) * k);
      pxScale = k; depth = zc;
    } else {
      sx = (int)(rx * x + ry * y + rz * z + r0);
      sy = (int)(u0 - (ux * x + uy * y + uz * z));
      pxScale = s; depth = f.x * x + f.y * y + f.z * z + f0;
    }
    uint16_t col;
    if (cm == CM_SURF) col = nlut[q.nrm];
    else if (cm == CM_REFL) {
      float v = q.refl - reflPerOctave * 0.5f * fastLog2(max<float>(d2, 2500.0f));
      col = rlut[(int)constrain((v - reflLo) * reflK, 0.0f, 255.0f)];
    }
    else {
      int li = (int)(d2 * d2k);
      col = dlut[li < DLUT_N ? li : DLUT_N - 1];
    }
    if (!splat) {
      if (sx < 0 || sx >= W - 1 || sy < YLO || sy >= YHI) continue;
      uint16_t *p = fb + sy * W + sx;
      p[0] = col; p[1] = col; p[W] = col; p[W + 1] = col;
      continue;
    }
    // ray spacing sets the gap to close, but dedup puts the samples on a voxel grid, so close in
    // the splat must still cover a whole cell or near surfaces break up into a lattice
    const float range = sqrtf(d2);
    float wsz = range * rayPitch;
    if (dd) wsz = max(wsz, voxelSize(range));
    int half = (int)(SPLAT_GAIN * 0.5f * wsz * pxScale);
    half = constrain(half, 1, SPLAT_MAX_PX);
    // cull on the splat's extent, not its centre, so edge points still cover the border
    if (sx + half < 0 || sx - half >= W || sy + half < YLO || sy - half > YHI) continue;
    int x0 = max(sx - half, 0), x1 = min(sx + half, W - 1);
    int y0 = max(sy - half, YLO), y1 = min(sy + half, YHI);
    uint16_t zq = (uint16_t)constrain(depth * 0.5f + 32768.0f, 0.0f, 65535.0f);
    for (int py = y0; py <= y1; py++) {
      uint16_t *row = fb + py * W, *zr = zbuf + py * W;
      for (int px = x0; px <= x1; px++)
        if (zq < zr[px]) { zr[px] = zq; row[px] = col; }
    }
  }

  // returns false if the point is behind the camera (sensor view)
  auto proj = [&](V3 p, int &sx, int &sy) -> bool {
    if (followSensor) {
      p = add(p, mul(sp, -1));
      float zc = dot(p, f);
      if (zc < FOLLOW_NEAR_MM) return false;
      sx = (int)(cx + dot(p, r) * fp / zc);
      sy = (int)(cy - dot(p, u) * fp / zc);
      return true;
    }
    sx = (int)(rx * p.x + ry * p.y + rz * p.z + r0);
    sy = (int)(u0 - (ux * p.x + uy * p.y + uz * p.z));
    return true;
  };

  // sensor origin + pointing direction (orbit view), or a crosshair on the beam axis (sensor view)
  if (followSensor) {
    gfx->drawFastHLine((int)cx - 10, (int)cy, 21, YELLOW);
    gfx->drawFastVLine((int)cx, (int)cy - 10, 21, YELLOW);
  } else {
    int ox, oy, px, py;
    proj(sp, ox, oy);
    proj(add(sp, mul(fwdWorld, rad * 0.35f)), px, py);
    gfx->drawLine(ox, oy, px, py, YELLOW);
    gfx->fillCircle(ox, oy, 4, WHITE);
  }
  for (int ch = 0; ch < NCH; ch++) {
    if (!recording || !liveValid[ch]) continue;  // no live points while paused
    int lx, ly;
    if (!proj(livePt[ch], lx, ly)) continue;
    if (ly > TOP && ly < H - BOT) gfx->fillRect(lx - 1, ly - 1, 4, 4, WHITE);
  }

  // axis gizmo (X red, Y green = initial heading, Z blue = up)
  const int gx0 = 30, gy0 = H - BOT - 26;
  V3 ax[3] = {v3(1, 0, 0), v3(0, 1, 0), v3(0, 0, 1)};
  uint16_t ac[3] = {RED, GREEN, RGB565(80, 140, 255)};
  for (int k = 0; k < 3; k++)
    gfx->drawLine(gx0, gy0, gx0 + (int)(dot(ax[k], r) * 20), gy0 - (int)(dot(ax[k], u) * 20), ac[k]);

  // colour legend for the current mode
  char line[64];
  {
    const int lx = 62, lw = 96, ly = H - BOT - 10;
    auto label = [&](int x, const char *s) { gfx->setCursor(x, ly - 11); gfx->print(s); };
    gfx->setTextSize(1);
    gfx->setTextColor(WHITE);
    if (cm == CM_DIST) {
      for (int i = 0; i < lw; i++) gfx->drawFastVLine(lx + i, ly, 5, dlut[(int)((float)i * i / ((lw - 1) * (lw - 1)) * (DLUT_N - 1))]);
      label(lx, "0");
      snprintf(line, sizeof(line), "%.1f m", distSpan / 1000);
      label(lx + lw - (int)strlen(line) * 6, line);
    } else if (cm == CM_SURF) {
      gfx->fillRect(lx, ly, 14, 5, surfColor(v3(0, 0, 1)));
      gfx->fillRect(lx + 18, ly, 14, 5, surfColor(v3(0, 0, -1)));
      for (int i = 0; i < 60; i++) gfx->drawFastVLine(lx + 36 + i, ly, 5, hsv565(i * 6.0f, 1.0f, 1.0f));
      label(lx + 1, "up");
      label(lx + 19, "dn");
      label(lx + 51, "walls");
    } else {
      for (int i = 0; i < lw; i++) gfx->drawFastVLine(lx + i, ly, 5, rlut[i * 255 / (lw - 1)]);
      label(lx, "low");
      label(lx + lw - 24, "high");
    }
  }

  gfx->fillRect(0, 0, W, TOP, BLACK);
  if (millis() < calMsgUntil) centerText("calibrated - cloud cleared", TOP + 6, 1, GREEN);
  // 1 m scale bar (bottom-right); perspective has no fixed scale, so show the field of view instead
  if (followSensor) {
    float hfov = 2.0f * atanf(W * 0.5f / fp) * RAD_TO_DEG;
    snprintf(line, sizeof(line), "FOV %.0f deg", hfov);
    gfx->setTextSize(1);
    gfx->setTextColor(WHITE);
    gfx->setCursor(W - 12 - (int)strlen(line) * 6, H - BOT - 14);
    gfx->print(line);
  } else {
    int bl = (int)(1000.0f * viewScale);
    const char *bt = "1 m";
    if (bl > W / 2) { bl = (int)(100.0f * viewScale); bt = "10 cm"; }
    else if (bl < 20) { bl = (int)(10000.0f * viewScale); bt = "10 m"; }
    int bx = W - 12 - bl, by = H - BOT - 10;
    gfx->drawFastHLine(bx, by, bl, WHITE);
    gfx->drawFastVLine(bx, by - 4, 9, WHITE);
    gfx->drawFastVLine(bx + bl, by - 4, 9, WHITE);
    gfx->setTextSize(1);
    gfx->setTextColor(WHITE);
    gfx->setCursor(bx + bl / 2 - (int)strlen(bt) * 3, by - 14);
    gfx->print(bt);
  }

  // mode button
  uint16_t bc = dragMode == DM_MOVE ? RGB565(255, 170, 0) : dragMode == DM_ZOOM ? RGB565(80, 220, 120) : RGB565(0, 170, 255);
  gfx->fillRoundRect(BTN_X, BTN_Y, BTN_W, BTN_H, 8, RGB565(25, 25, 32));
  gfx->drawRoundRect(BTN_X, BTN_Y, BTN_W, BTN_H, 8, bc);
  gfx->setTextSize(3);
  gfx->setTextColor(bc);
  const char *lbl = dragMode == DM_MOVE ? "M" : dragMode == DM_ZOOM ? "Z" : "R";
  gfx->setCursor(BTN_X + (BTN_W - 18) / 2, BTN_Y + (BTN_H - 21) / 2);
  gfx->print(lbl);

  // sensor-view button: two crossed double-headed arrows
  {
    uint16_t fc = followSensor ? RGB565(255, 220, 0) : RGB565(120, 120, 130);
    gfx->fillRoundRect(FBTN_X, BTN_Y, BTN_W, BTN_H, 8, followSensor ? RGB565(60, 50, 0) : RGB565(25, 25, 32));
    gfx->drawRoundRect(FBTN_X, BTN_Y, BTN_W, BTN_H, 8, fc);
    const int mx = FBTN_X + BTN_W / 2, my = BTN_Y + BTN_H / 2, a = 15, t = 5;
    gfx->fillRect(mx - a + t, my - 1, 2 * (a - t) + 1, 3, fc);
    gfx->fillRect(mx - 1, my - a + t, 3, 2 * (a - t) + 1, fc);
    gfx->fillTriangle(mx - a, my, mx - a + t + 1, my - t, mx - a + t + 1, my + t, fc);
    gfx->fillTriangle(mx + a, my, mx + a - t - 1, my - t, mx + a - t - 1, my + t, fc);
    gfx->fillTriangle(mx, my - a, mx - t, my - a + t + 1, mx + t, my - a + t + 1, fc);
    gfx->fillTriangle(mx, my + a, mx - t, my + a - t - 1, mx + t, my + a - t - 1, fc);
  }

  // colour-mode button
  {
    const char *cl = cm == CM_SURF ? "SURF" : cm == CM_REFL ? "REFL" : "DIST";
    uint16_t cc = cm == CM_SURF ? RGB565(60, 220, 255) : cm == CM_REFL ? RGB565(230, 230, 230) : RGB565(255, 150, 40);
    gfx->fillRoundRect(CBTN_X, BTN_Y, BTN_W, BTN_H, 8, RGB565(25, 25, 32));
    gfx->drawRoundRect(CBTN_X, BTN_Y, BTN_W, BTN_H, 8, cc);
    gfx->setTextSize(2);
    gfx->setTextColor(cc);
    gfx->setCursor(CBTN_X + (BTN_W - 48) / 2, BTN_Y + (BTN_H - 14) / 2);
    gfx->print(cl);
  }

  // clear + reset button: circular arrow
  {
    bool lit = millis() < resetFlashUntil;
    uint16_t rc = lit ? RGB565(255, 255, 255) : RGB565(120, 120, 130), bg = lit ? RGB565(60, 60, 70) : RGB565(25, 25, 32);
    gfx->fillRoundRect(RBTN_X, BTN_Y, RBTN_W, BTN_H, 8, bg);
    gfx->drawRoundRect(RBTN_X, BTN_Y, RBTN_W, BTN_H, 8, rc);
    const int mx = RBTN_X + RBTN_W / 2, my = BTN_Y + BTN_H / 2;
    gfx->fillCircle(mx, my, 10, rc);
    gfx->fillCircle(mx, my, 7, bg);
    gfx->fillTriangle(mx, my, mx + 12, my - 12, mx + 12, my, bg);  // gap in the ring, top-right
    gfx->fillTriangle(mx + 5, my - 3, mx + 13, my - 3, mx + 9, my + 3, rc);  // arrowhead on the open end
  }

  if (!recording) {
    centerText("Pause", TOP + 8, 2, RGB565(255, 80, 80));
  }
  if (trackPos) {
    V3 bp = sensorPos;
    snprintf(line, sizeof(line), "%s pos %+.2f %+.2f %+.2f m", posStill ? "still" : "MOVING", bp.x / 1000,
             bp.y / 1000, bp.z / 1000);
    centerText(line, H - 15, 1, posStill ? RGB565(110, 110, 120) : RGB565(255, 90, 220));
  } else if (followSensor)
    centerText(recording ? "sensor view  Z: drag = FOV  2x tap: pause" : "sensor view  Z: drag = FOV  2x tap: resume",
               H - 15, 1, RGB565(110, 110, 120));
  else
    centerText(recording ? "R/M/Z: drag mode    2x tap: pause" : "R/M/Z: drag mode    2x tap: resume",
               H - 15, 1, RGB565(110, 110, 120));

  gfx->flush();
}

// ------------------------------------------------------------------ setup / loop
void setup() {
  Serial.setTxBufferSize(STREAM_TX_BUF);
  Serial.begin(115200);
  Serial.setTxTimeoutMs(10);  // streaming must never stall rendering if the viewer stops reading
  pinMode(BOOT_BTN, INPUT_PULLUP);

  Serial1.setRxBufferSize(4096);
  Serial1.begin(921600, SERIAL_8N1, LIDAR_RX, LIDAR_TX);
  gpio_pullup_en((gpio_num_t)LIDAR_RX);

  pts = (Pt *)ps_malloc(MAXPTS * sizeof(Pt));
  zbuf = (uint16_t *)ps_malloc((size_t)W * H * sizeof(uint16_t));  // splats fall back to dots without it
  vhash = (uint64_t *)ps_calloc((size_t)1u << VHASH_BITS, sizeof(uint64_t));  // no dedup without it
  for (int i = 0; i < 256; i++) nlut[i] = surfColor(decNormal(i));
  for (int i = 0; i < DLUT_N; i++) dlut[i] = distColor(sqrtf((float)i / (DLUT_N - 1)));
  for (int i = 0; i < 256; i++) rlut[i] = reflColor(i / 255.0f);

  Wire.begin(IIC_SDA, IIC_SCL);
  tcaWrite(0x01, 0x00);
  tcaWrite(0x03, 0xF8);
  delay(20);
  tcaWrite(0x01, 0x07);
  delay(50);

  if (!gfx->begin(80000000) || !pts) {
    Serial.println("display/PSRAM init failed");
    while (true) delay(1000);
  }
  panel->Display_Brightness(200);

  if (!qmi.begin(Wire, QMI8658_L_SLAVE_ADDRESS, IIC_SDA, IIC_SCL)) Serial.println("QMI8658 not found");
  qmi.configAccelerometer(SensorQMI8658::ACC_RANGE_4G, SensorQMI8658::ACC_ODR_250Hz, SensorQMI8658::LPF_MODE_0);
  qmi.configGyroscope(SensorQMI8658::GYR_RANGE_512DPS, SensorQMI8658::GYR_ODR_224_2Hz, SensorQMI8658::LPF_MODE_0);
  qmi.enableAccelerometer();
  qmi.enableGyroscope();
  Wire.setClock(400000);

  if (!touch->begin()) Serial.println("FT3168 touch init failed");
  touch->IIC_Write_Device_State(touch->Arduino_IIC_Touch::Device::TOUCH_POWER_MODE,
                                touch->Arduino_IIC_Touch::Device_Mode::TOUCH_POWER_MONITOR);

  prefs.begin("nova3d", false);
  loadCal();
  clearCloud();
  if (calValid && fwdValid) {
    // Resume with stored calibration: pose from current gravity, heading = current LiDAR direction
    computeFanAxes();
    V3 a = {0, 0, 0};
    int n = 0;
    uint32_t t0 = millis();
    while (millis() - t0 < 300) {
      if (qmi.getDataReady()) { V3 s; qmi.getAccelerometer(s.x, s.y, s.z); a = add(a, s); n++; }
      delay(4);
    }
    initPose(n ? a : axisUp, axisFwd);
    if (n) gravWorld = v3(0, 0, len(a) / n);
    stillWin.reset();
    state = RUNNING;
  }

  xTaskCreatePinnedToCore(sensorTask, "sensors", 8192, nullptr, 3, nullptr, 0);
  Serial.printf("psram: pts=%d zbuf=%d vhash=%d (dedup %s), free=%u\n", pts != nullptr, zbuf != nullptr,
                vhash != nullptr, vhash ? "on" : "UNAVAILABLE", (unsigned)ESP.getFreePsram());
  Serial.printf("NOVA20 3D start. cal=%d fwd=%d up=(%.0f,%.0f,%.0f) fwd=(%.2f,%.2f,%.2f)\n", calValid, fwdValid,
                axisUp.x, axisUp.y, axisUp.z, axisFwd.x, axisFwd.y, axisFwd.z);
}

// Touch: drag = rotate / move / zoom (per mode), tap a button = its action, double-tap = pause / resume
static void panBy(float dxPx, float dyPx) {
  float az = camAz * DEG_TO_RAD, el = camEl * DEG_TO_RAD;
  V3 f = v3(sinf(az) * cosf(el), cosf(az) * cosf(el), -sinf(el));
  V3 r = v3(cosf(az), -sinf(az), 0);
  V3 u = cross(r, f);
  float s = max(1e-6f, viewScale);
  userPan = add(userPan, mul(r, -dxPx / s));  // scene follows the finger
  userPan = add(userPan, mul(u, dyPx / s));
}

static void handleGestures() {
  static bool prevDown = false, onBtn = false, onFollowBtn = false, onColorBtn = false, onResetBtn = false, moved = false;
  static float lastX, lastY, startX, startY;
  static uint32_t downAt = 0, lastTapAt = 0;

  bool down = touchDown;
  float x = touchX, y = touchY;

  if (down && !prevDown) {
    downAt = millis(); startX = lastX = x; startY = lastY = y; moved = false;
    onBtn = inBtn(x, y);
    onFollowBtn = inFollowBtn(x, y);
    onColorBtn = inColorBtn(x, y);
    onResetBtn = inResetBtn(x, y);
  }
  if (down && prevDown && !onBtn && !onFollowBtn && !onColorBtn && !onResetBtn) {
    float dx = x - lastX, dy = y - lastY;
    if (hypotf(x - startX, y - startY) > 8) moved = true;
    if (followSensor) {  // the IMU drives the camera: only zoom (focal length) is manual
      if (dragMode == DM_ZOOM) followZoom = constrain(followZoom * expf(-dy * 0.01f), 0.5f, 8.0f);
    } else if (dragMode == DM_MOVE) panBy(dx, dy);
    else if (dragMode == DM_ZOOM) userZoom = constrain(userZoom * expf(-dy * 0.01f), 0.2f, 30.0f);  // up = in
    else {
      camAz += dx * 0.4f;
      camEl = constrain(camEl + dy * 0.4f, -89.0f, 89.0f);
    }
  }
  if (down) { lastX = x; lastY = y; }

  if (!down && prevDown) {  // released
    if (onBtn) {
      dragMode = (DragMode)((dragMode + 1) % 3);
    } else if (onFollowBtn) {
      followSensor = !followSensor;
    } else if (onColorBtn) {
      colorMode = (ColorMode)((colorMode + 1) % 3);
    } else if (onResetBtn) {
      resetReq = true;  // handled by the sensor task (calibration untouched)
      camAz = CAM_AZ0; camEl = CAM_EL0; userPan = v3(0, 0, 0); userZoom = 1.0f; followZoom = 1.0f;
      recording = true;
      resetFlashUntil = millis() + 250;
    } else if (!moved && millis() - downAt < 300) {
      if (millis() - lastTapAt < 400) {  // double-tap: pause / resume
        recording = !recording;
        lastTapAt = 0;
      } else lastTapAt = millis();
    }
  }
  prevDown = down;
}

// Serial commands: t = toggle position tracking, z = zero position, l = toggle "I" log, c = clear cloud,
// m = cycle colour mode, v = toggle range-sized splats, s = toggle the binary stream to the viewer,
// S / X = start / stop that stream
static void handleSerial() {
  while (Serial.available()) {
    char c = Serial.read();
    if (c == 't') trackPos = TRACK_POS ? !trackPos : false;
    else if (c == 'z') zeroPosReq = true;
    else if (c == 'l') imuLog = !imuLog;
    else if (c == 'c') clearReq = true;
    else if (c == 'm') colorMode = (ColorMode)((colorMode + 1) % 3);
    else if (c == 'v') splatMode = !splatMode;
    else if (c == 'd') { dedup = !dedup; clearReq = true; }  // comparable only from a fresh cloud
    else if (c == 's') streamMode = !streamMode;
    else if (c == 'S') { streamStartReq = true; streamMode = true; }
    else if (c == 'X') streamMode = false;
    else continue;
    if (streamMode) continue;  // the viewer is reading frames: no prose on the wire
    Serial.printf("CMD %c track=%d log=%d splat=%d dedup=%d stream=%d\n", c, (int)trackPos, (int)imuLog,
                  (int)splatMode, (int)dedup, (int)streamMode);
  }
}

void loop() {
  handleGestures();
  handleSerial();

  uint32_t t0 = millis();
  if (state == RUNNING) renderCloud();
  else { renderCalScreen(); delay(50); }

  streamService();

  static uint32_t dbg = 0;
  if (!streamMode && millis() - dbg > 2000) {
    dbg = millis();
    char nearBuf[128] = "";
    for (int c = 0; c < NCH; c++)
      if (rawDist[c] != 0xFFFF && rawDist[c] > 0 && rawDist[c] < 400)
        snprintf(nearBuf + strlen(nearBuf), sizeof(nearBuf) - strlen(nearBuf), " ch%d=%u", c, rawDist[c]);
    Serial.printf("near(<40cm):%s\n", nearBuf[0] ? nearBuf : " none");
    Serial.printf("touch irq=%u reads=%u n=%d p1=(%d,%d) p2=(%d,%d) az=%.0f el=%.0f zoom=%.2f pan=(%.0f,%.0f,%.0f)\n",
                  (unsigned)touchIrqs, (unsigned)touchReads, (int)touchN, (int)touchX, (int)touchY, (int)touch2X,
                  (int)touch2Y, camAz, camEl, userZoom, userPan.x, userPan.y, userPan.z);
    {
      uint32_t kept = nPts, dup = nDup, seen = kept + dup, live = min<uint32_t>(kept, MAXPTS);
      Serial.printf("dedup=%d voxel=%.0f-%.0fmm live=%u/%u kept=%u dropped=%u of %u (%.0f%% dropped)\n", (int)dedup,
                    VOXEL_MIN_MM, VOXEL_MIN_MM * (1 << (VOXEL_LEVELS - 1)), (unsigned)live, (unsigned)MAXPTS, (unsigned)kept, (unsigned)dup, (unsigned)seen,
                    seen ? 100.0f * dup / seen : 0.0f);
    }
    Serial.printf("state=%d pts=%u yaw=%.1f pitch=%.1f hz=%.1f bad=%u frame=%ums up=(%.0f,%.0f,%.0f) fwd=(%.2f,%.2f,%.2f)\n",
                  (int)state, (unsigned)nPts, (float)yawDeg, (float)pitchDeg, (float)scanHz, (unsigned)badFrames,
                  (unsigned)(millis() - t0), axisUp.x, axisUp.y, axisUp.z, axisFwd.x, axisFwd.y, axisFwd.z);
  }
}
