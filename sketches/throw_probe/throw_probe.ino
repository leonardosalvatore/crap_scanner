// Throw probe: measures what a throw really looks like to the IMU, to set the thresholds in
// IMU_THROW_PLAN.md. It only watches and prints; nothing here touches the LiDAR or the cloud.
//
//   ./flash.sh -m throw_probe     compile, upload and open the serial monitor
//
// Drop the board a few centimetres onto a cushion, or throw it up and catch it. Each flight prints
// a summary - airtime, the apex that airtime implies, the push and impact peaks, how fast it was
// spinning - and then the samples around it, for plotting. Lines starting with "D " are the dump:
// milliseconds from lift-off, then |a| and the three axes in mg, then the turn rate in dps.
//
// Serial: 'r' dumps every sample instead of a capped few hundred, 'q' prints summaries only,
//         'h' says this again.
//
// The ranges here are the widest the sensor has (16 g, 1024 dps) and both low-pass filters are off,
// so the peaks are the real ones. nova20_cloud runs 4 g / 512 dps through LPF_MODE_0, which clips a
// throw and smooths what is left: measuring that difference is the point of this sketch.
#include <Arduino.h>
#include <Wire.h>
#include "pin_config.h"
#include "SensorQMI8658.hpp"

#define PUSH_G 2.0f        // the hand's shove, looked for just before free fall starts
#define FALL_G 0.25f       // below this the device is falling...
#define FALL_MS 80         // ...and must stay there this long, so a wrist flick does not count
#define LAND_G 3.0f        // the spike that confirms a flight ended, rather than a wobble
#define CONTACT_HOLD_MS 20 // |a| back under FALL_G sooner than this was a wobble, not the landing
#define SOFT_MS 150        // held over FALL_G this long counts as landed even without the spike
#define CLIP_G 15.8f       // a sample this big means the 16 g range ran out and the peak is unknown
#define PUSH_LOOK_MS 500   // how far back from lift-off the push is looked for
#define PRE_MS 300         // the dump starts this long before lift-off...
#define POST_MS 200        // ...and ends this long after landing
#define DUMP_LINES 400     // at most, unless 'r'
#define REST_MS 2000       // how often it says it is still waiting
#define RING 2600          // samples kept: 2.6 s at the 1 kHz the accelerometer is set to
#define G_MS2 9.80665f

struct Sample {
  uint32_t us;
  int16_t a[3];  // mg
  int16_t g[3];  // 0.1 dps
};

static Sample ring[RING];
static int head = 0, filled = 0;

enum State { WAIT, MAYBE, FLIGHT, CONTACT, TAIL };
static State state = WAIT;
static uint32_t lowUs = 0, liftUs = 0, landUs = 0, contactUs = 0, peakUs = 0, tailUntil = 0;
static float minA = 0, maxA = 0, maxGyro = 0, impactPeak = 0, impactGyro = 0, sumA = 0, sumW2 = 0;
static int flightSamples = 0, clipped = 0;
static bool raw = false, quiet = false;
static SensorQMI8658 qmi;


static void help() {
  Serial.println("throw_probe: drop or throw the board. 'r' full dump, 'q' summaries only, 'h' help.");
  Serial.printf("thresholds: push %.1f g, free fall under %.2f g for %d ms, landing %.1f g\n",
                PUSH_G, FALL_G, FALL_MS, LAND_G);
}


void setup() {
  Serial.begin(115200);
  delay(1000);
  if (!qmi.begin(Wire, QMI8658_L_SLAVE_ADDRESS, IIC_SDA, IIC_SCL)) {
    while (1) { Serial.println("QMI8658 not found"); delay(1000); }
  }
  Wire.setClock(400000);
  qmi.configAccelerometer(SensorQMI8658::ACC_RANGE_16G, SensorQMI8658::ACC_ODR_1000Hz,
                          SensorQMI8658::LPF_OFF);
  qmi.configGyroscope(SensorQMI8658::GYR_RANGE_1024DPS, SensorQMI8658::GYR_ODR_896_8Hz,
                      SensorQMI8658::LPF_OFF);
  qmi.enableAccelerometer();
  qmi.enableGyroscope();
  Serial.printf("\nQMI8658 chip id 0x%02X, 16 g at 1000 Hz, 1024 dps at 896 Hz, no low-pass\n",
                qmi.getChipID());
  help();
}


// The k-th oldest sample still kept.
static Sample &at(int k) {
  return ring[(head - filled + k + 2 * RING) % RING];
}


static void handleSerial() {
  while (Serial.available()) {
    switch (Serial.read()) {
      case 'r': raw = !raw; Serial.printf("full dump %s\n", raw ? "on" : "off"); break;
      case 'q': quiet = !quiet; Serial.printf("quiet %s\n", quiet ? "on" : "off"); break;
      case 'h': help(); break;
      default: break;
    }
  }
}


// What the hand did in the half second before the device let go.
static void reportPush() {
  float peak = 0;
  uint32_t first = 0, last = 0;
  for (int k = 0; k < filled; k++) {
    Sample &s = at(k);
    if ((int32_t)(s.us - liftUs) > 0) break;
    if ((int32_t)(liftUs - s.us) > PUSH_LOOK_MS * 1000) continue;
    float m = sqrtf(float(s.a[0]) * s.a[0] + float(s.a[1]) * s.a[1] + float(s.a[2]) * s.a[2]) / 1000.0f;
    peak = max(peak, m);
    if (m > PUSH_G) {
      if (first == 0) first = s.us;
      last = s.us;
    }
  }
  if (first == 0) {
    Serial.printf("  push   none over %.1f g in the %d ms before, peak %.1f g\n", PUSH_G,
                  PUSH_LOOK_MS, peak);
    return;
  }
  Serial.printf("  push   peak %.1f g over %d ms, ending %d ms before free fall\n", peak,
                int((last - first) / 1000), int((liftUs - last) / 1000));
}


// Every sample from PRE_MS before lift-off to POST_MS after landing, thinned to DUMP_LINES.
static void dump() {
  int n = 0;
  for (int k = 0; k < filled; k++) {
    Sample &s = at(k);
    if ((int32_t)(s.us - (liftUs - PRE_MS * 1000)) >= 0 && (int32_t)((landUs + POST_MS * 1000) - s.us) >= 0)
      n++;
  }
  int stride = (raw || n <= DUMP_LINES) ? 1 : (n + DUMP_LINES - 1) / DUMP_LINES;
  Serial.printf("  dump   %d samples%s\n", n, stride > 1 ? ", thinned" : "");
  Serial.println("D      ms   |a|     ax     ay     az   dps");
  int i = 0;
  for (int k = 0; k < filled; k++) {
    Sample &s = at(k);
    if ((int32_t)(s.us - (liftUs - PRE_MS * 1000)) < 0) continue;
    if ((int32_t)((landUs + POST_MS * 1000) - s.us) < 0) break;
    if (i++ % stride) continue;
    float am = sqrtf(float(s.a[0]) * s.a[0] + float(s.a[1]) * s.a[1] + float(s.a[2]) * s.a[2]);
    float gm = sqrtf(float(s.g[0]) * s.g[0] + float(s.g[1]) * s.g[1] + float(s.g[2]) * s.g[2]) / 10.0f;
    Serial.printf("D %7.1f %5d %6d %6d %6d %5.0f\n", (int32_t)(s.us - liftUs) / 1000.0f, (int)am,
                  s.a[0], s.a[1], s.a[2], gm);
  }
}


static void report() {
  float T = (landUs - liftUs) * 1e-6f;
  Serial.printf("\nTHROW  airtime %.3f s\n", T);
  reportPush();
  // Which of these two the airtime means depends on the push line above: a throw caught at the
  // height it left is symmetric about its apex, a drop from rest is only the second half of one.
  Serial.printf("  height thrown and caught level: apex %.2f m, launch %.2f m/s\n",
                G_MS2 * T * T / 8.0f, G_MS2 * T / 2.0f);
  Serial.printf("         dropped from rest:       fell %.2f m\n", G_MS2 * T * T / 2.0f);
  Serial.printf("  flight |a| %.3f..%.3f g, gyro max %.0f dps (%.1f turns/s), %d samples at %.0f Hz\n",
                minA, maxA, maxGyro, maxGyro / 360.0f, flightSamples, flightSamples / max(T, 0.001f));
  // Free fall is not 0 g: the IMU sits off the centre of mass the board spins about, so it feels
  // w^2 r. Fitting that r says what the fall will read at a harder spin, which is what sets FALL_G.
  if (flightSamples > 0 && sumW2 > 0) {
    float r = (sumA / flightSamples) * G_MS2 / (sumW2 / flightSamples);  // metres
    float most = sq(1024.0f * DEG_TO_RAD) * r / G_MS2;
    Serial.printf("  spin   the residual fits the IMU %.0f mm off the spin axis, so at the gyro's\n"
                  "         1024 dps ceiling a free fall would read %.2f g (FALL_G is %.2f g)\n",
                  r * 1000, most, FALL_G);
  }
  Serial.printf("  impact peak %.1f g, %d ms after first contact, gyro %.0f dps%s\n", impactPeak,
                int((peakUs - contactUs) / 1000), impactGyro,
                clipped ? "  <- RANGE FULL, the real peak is higher" : "");
  if (!quiet) dump();
}


void loop() {
  handleSerial();
  if (!qmi.getDataReady()) return;
  float ax, ay, az, gx, gy, gz;
  qmi.getAccelerometer(ax, ay, az);
  qmi.getGyroscope(gx, gy, gz);
  uint32_t us = micros();
  float am = sqrtf(ax * ax + ay * ay + az * az);
  float gm = sqrtf(gx * gx + gy * gy + gz * gz);

  Sample &s = ring[head];
  s.us = us;
  s.a[0] = int16_t(ax * 1000); s.a[1] = int16_t(ay * 1000); s.a[2] = int16_t(az * 1000);
  s.g[0] = int16_t(gx * 10); s.g[1] = int16_t(gy * 10); s.g[2] = int16_t(gz * 10);
  head = (head + 1) % RING;
  if (filled < RING) filled++;

  switch (state) {
    case WAIT:
      if (am < FALL_G) { state = MAYBE; lowUs = us; }
      break;
    case MAYBE:
      // Back up: whatever this turns out to be, free fall began when |a| first fell away.
      if (am > FALL_G) {
        state = WAIT;
      } else if (us - lowUs >= FALL_MS * 1000) {
        state = FLIGHT;
        liftUs = lowUs;
        minA = maxA = am;
        maxGyro = gm;
        flightSamples = 0;
        clipped = 0;
        sumA = sumW2 = 0;
      }
      break;
    case FLIGHT:
      // The flight ends where it began: at the edge of the free-fall band. A catch takes tens of
      // milliseconds to build up to LAND_G, and counting those as flight would stretch the airtime
      // and with it the apex, as well as spoiling how quiet the fall itself looks.
      if (am > FALL_G) {
        state = CONTACT;
        contactUs = peakUs = us;
        impactPeak = am;
        impactGyro = gm;
        break;
      }
      minA = min(minA, am);
      maxA = max(maxA, am);
      maxGyro = max(maxGyro, gm);
      flightSamples++;
      sumA += am;
      sumW2 += sq(gm * DEG_TO_RAD);  // for the spin offset below
      break;
    case CONTACT:
      if (am > impactPeak) { impactPeak = am; peakUs = us; }
      impactGyro = max(impactGyro, gm);
      if (am > CLIP_G) clipped++;
      if (am < FALL_G && us - contactUs < CONTACT_HOLD_MS * 1000) {
        state = FLIGHT;  // a wobble, not the landing
      } else if (am > LAND_G || us - contactUs > SOFT_MS * 1000) {
        state = TAIL;
        landUs = contactUs;
        tailUntil = us + POST_MS * 1000;
      }
      break;
    case TAIL:
      if (am > impactPeak) { impactPeak = am; peakUs = us; }
      impactGyro = max(impactGyro, gm);
      if (am > CLIP_G) clipped++;
      if ((int32_t)(us - tailUntil) >= 0) {
        report();
        state = WAIT;
      }
      break;
  }

  // Still waiting: say so now and then, with what the board reads while it sits there.
  static uint32_t restAt = 0;
  if (state == WAIT && !quiet && millis() - restAt > REST_MS) {
    restAt = millis();
    Serial.printf("rest   |a| %.3f g, gyro %.1f dps\n", am, gm);
  }
}
