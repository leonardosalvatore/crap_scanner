// NOVA20 20-channel LiDAR -> live distance fan on the Waveshare ESP32-S3-Touch-AMOLED-1.8.
// Landscape view: sensor at the left edge, ch0 (-20 deg) bottom, ch19 (+20 deg) top.
#include <Arduino.h>
#include <Wire.h>
#include "pin_config.h"
#include "Arduino_GFX_Library.h"

#define LIDAR_RX 17  // <- NOVA20 TX (green)
#define LIDAR_TX 18  // -> NOVA20 RX (white)
#define NCH 20

// ---------- display ----------
Arduino_DataBus *bus = new Arduino_ESP32QSPI(LCD_CS, LCD_SCLK, LCD_SDIO0, LCD_SDIO1, LCD_SDIO2, LCD_SDIO3);
Arduino_GFX *panel = new Arduino_SH8601(bus, -1, 0, false, LCD_WIDTH, LCD_HEIGHT);
// Panel has no hardware rotation: canvas rotates in software -> logical 448 x 368
Arduino_Canvas *gfx = new Arduino_Canvas(LCD_WIDTH, LCD_HEIGHT, panel, 0, 0, 1);

// TCA9554 IO expander (addr 0x20): pins 0-2 drive display/touch reset lines.
// Driven directly over Wire: the bundled ESP_IOExpander lib uses the legacy I2C driver,
// which aborts at boot alongside Wire on esp32 core 3.x.
#define TCA9554_ADDR 0x20
static void tcaWrite(uint8_t reg, uint8_t val) {
  Wire.beginTransmission(TCA9554_ADDR);
  Wire.write(reg);
  Wire.write(val);
  Wire.endTransmission();
}

const int W = LCD_HEIGHT;   // 448
const int H = LCD_WIDTH;    // 368
const int OX = 22;          // sensor origin
const int OY = H / 2 + 10;
const int RMAX = W - OX - 12;  // pixel radius of full scale

// ---------- sensor data ----------
uint16_t dist[NCH], peak[NCH];
int8_t tempC = 0;
uint32_t lastFrameMs = 0, scans = 0, badFrames = 0;
float scanHz = 0;
bool scanReady = false;
uint32_t flushStart = 0;

uint8_t buf[9];
int idx = 0;

// Auto range (mm), with hysteresis when shrinking
const uint32_t scales[] = {250, 500, 1000, 2000, 5000, 10000, 20000};
const int NSCALES = sizeof(scales) / sizeof(scales[0]);
int scaleIdx = 2;
uint32_t shrinkSince = 0;

static inline bool valid(uint16_t d) { return d != 0 && d != 0xFFFF; }

static float chAngleDeg(int ch) { return -20.0f + ch * 40.0f / 19.0f; }

static void polar(float rPx, float aDeg, int16_t &x, int16_t &y) {
  float a = aDeg * DEG_TO_RAD;
  x = OX + (int16_t)lroundf(rPx * cosf(a));
  y = OY - (int16_t)lroundf(rPx * sinf(a));
}

static uint16_t hsv565(float h, float s, float v) {  // h 0..360
  float c = v * s, x = c * (1 - fabsf(fmodf(h / 60.0f, 2) - 1)), m = v - c;
  float r, g, b;
  if (h < 60) { r = c; g = x; b = 0; }
  else if (h < 120) { r = x; g = c; b = 0; }
  else if (h < 180) { r = 0; g = c; b = x; }
  else if (h < 240) { r = 0; g = x; b = c; }
  else if (h < 300) { r = x; g = 0; b = c; }
  else { r = c; g = 0; b = x; }
  return RGB565((uint8_t)((r + m) * 255), (uint8_t)((g + m) * 255), (uint8_t)((b + m) * 255));
}

// near = red, far = cyan
static uint16_t distColor(float frac, float v) { return hsv565(constrain(frac, 0.f, 1.f) * 190.0f, 1.0f, v); }

static void readLidar() {
  while (Serial1.available()) {
    uint8_t b = Serial1.read();
    if (idx == 0 && b != 0x59) continue;
    if (idx == 1 && b != 0x59) { idx = 0; continue; }
    buf[idx++] = b;
    if (idx < 9) continue;
    idx = 0;
    uint8_t sum = 0;
    for (int i = 0; i < 8; i++) sum += buf[i];
    if (sum != buf[8]) { badFrames++; continue; }
    uint8_t ch = buf[7];
    if (ch >= NCH) continue;
    dist[ch] = buf[2] | (buf[3] << 8);
    peak[ch] = buf[4] | (buf[5] << 8);
    tempC = (int8_t)buf[6];
    lastFrameMs = millis();
    if (ch == NCH - 1) {  // full scan complete
      scans++;
      scanReady = true;
    }
  }
}

static void updateHz() {
  static uint32_t t0 = 0, s0 = 0;
  uint32_t now = millis();
  if (now - t0 >= 1000) {
    scanHz = (scans - s0) * 1000.0f / (now - t0);
    t0 = now; s0 = scans;
  }
}

static void updateScale() {
  uint32_t maxD = 0;
  for (int i = 0; i < NCH; i++) if (valid(dist[i]) && dist[i] > maxD) maxD = dist[i];
  int want = NSCALES - 1;
  for (int i = 0; i < NSCALES; i++) if (maxD * 11 / 10 <= scales[i]) { want = i; break; }
  if (want > scaleIdx) { scaleIdx = want; shrinkSince = 0; }
  else if (want < scaleIdx) {
    if (!shrinkSince) shrinkSince = millis();
    else if (millis() - shrinkSince > 1500) { scaleIdx = want; shrinkSince = 0; }
  } else shrinkSince = 0;
}

static void fmtDist(char *out, size_t n, uint32_t mm) {
  if (mm < 1000) snprintf(out, n, "%u mm", mm);
  else snprintf(out, n, "%.2f m", mm / 1000.0f);
}

static void drawArc(float rPx, float a0, float a1, uint16_t col) {
  int16_t px, py, x, y;
  polar(rPx, a0, px, py);
  for (float a = a0 + 1; a <= a1 + 0.01f; a += 1) {
    polar(rPx, a, x, y);
    gfx->drawLine(px, py, x, y, col);
    px = x; py = y;
  }
}

static void render() {
  const uint32_t scale = scales[scaleIdx];
  const uint16_t GRID = RGB565(40, 40, 48), GRIDTXT = RGB565(110, 110, 120);
  char s[48];

  gfx->fillScreen(BLACK);

  // range rings at 25/50/75/100 %
  gfx->setTextSize(1);
  for (int k = 1; k <= 4; k++) {
    float r = RMAX * k / 4.0f;
    drawArc(r, -22, 22, k == 4 ? RGB565(70, 70, 80) : GRID);
    int16_t x, y;
    polar(r, 22, x, y);
    fmtDist(s, sizeof(s), scale * k / 4);
    gfx->setTextColor(GRIDTXT);
    gfx->setCursor(x - 14, y - 12);
    gfx->print(s);
  }
  int16_t ex, ey;
  polar(RMAX, -22, ex, ey); gfx->drawLine(OX, OY, ex, ey, GRID);
  polar(RMAX, 22, ex, ey);  gfx->drawLine(OX, OY, ex, ey, GRID);

  // channels
  const float half = 40.0f / 19.0f / 2.0f * 0.85f;
  int nearest = -1;
  for (int ch = 0; ch < NCH; ch++) {
    float a = chAngleDeg(ch);
    int16_t x0, y0, x1, y1;
    if (!valid(dist[ch])) {  // no return: faint ray
      polar(RMAX, a, x1, y1);
      gfx->drawLine(OX, OY, x1, y1, RGB565(28, 28, 34));
      continue;
    }
    if (nearest < 0 || dist[ch] < dist[nearest]) nearest = ch;
    float frac = (float)dist[ch] / scale;
    float r = min(frac, 1.0f) * RMAX;
    polar(r, a - half, x0, y0);
    polar(r, a + half, x1, y1);
    gfx->fillTriangle(OX, OY, x0, y0, x1, y1, distColor(frac, 0.30f));
    // bright end cap
    uint16_t cap = distColor(frac, 1.0f);
    for (int k = -2; k <= 2; k++) {
      polar(r + k, a - half, x0, y0);
      polar(r + k, a + half, x1, y1);
      gfx->drawLine(x0, y0, x1, y1, cap);
    }
    if (frac > 1.0f) {  // beyond scale marker
      polar(RMAX + 6, a, x0, y0);
      gfx->fillCircle(x0, y0, 2, cap);
    }
  }
  gfx->fillCircle(OX, OY, 4, WHITE);

  // header
  gfx->setTextColor(WHITE);
  gfx->setTextSize(2);
  gfx->setCursor(8, 8);
  gfx->print("NOVA20");
  gfx->setTextSize(1);
  gfx->setTextColor(GRIDTXT);
  gfx->setCursor(8, 28);
  snprintf(s, sizeof(s), "%.1f Hz  %dC  bad %u", scanHz, tempC, badFrames);
  gfx->print(s);

  // nearest target, big
  gfx->setTextSize(3);
  if (nearest >= 0) {
    fmtDist(s, sizeof(s), dist[nearest]);
    gfx->setTextColor(distColor((float)dist[nearest] / scale, 1.0f));
    gfx->setCursor(W - 12 - (int)strlen(s) * 18, 8);
    gfx->print(s);
    gfx->setTextSize(1);
    gfx->setTextColor(GRIDTXT);
    snprintf(s, sizeof(s), "nearest  ch%d  %+.1f deg", nearest, chAngleDeg(nearest));
    gfx->setCursor(W - 12 - (int)strlen(s) * 6, 36);
    gfx->print(s);
  } else {
    gfx->setTextColor(GRIDTXT);
    gfx->setCursor(W - 12 - 9 * 18, 8);
    gfx->print("no target");
  }

  if (millis() - lastFrameMs > 1000) {
    gfx->setTextSize(3);
    gfx->setTextColor(RED);
    gfx->setCursor(W / 2 - 4 * 18, H - 40);
    gfx->print("NO DATA");
  }

  flushStart = millis();
  gfx->flush();
}

void setup() {
  Serial.begin(115200);
  for (int i = 0; i < NCH; i++) dist[i] = 0xFFFF;

  Serial1.setRxBufferSize(4096);
  Serial1.begin(921600, SERIAL_8N1, LIDAR_RX, LIDAR_TX);
  gpio_pullup_en((gpio_num_t)LIDAR_RX);

  // Display/touch reset lines live on the TCA9554 expander (as in the Waveshare examples)
  Wire.begin(IIC_SDA, IIC_SCL);
  tcaWrite(0x01, 0x00);  // output reg: P0-P2 low
  tcaWrite(0x03, 0xF8);  // config reg: P0-P2 outputs
  delay(20);
  tcaWrite(0x01, 0x07);  // P0-P2 high (release resets)
  delay(50);

  if (!gfx->begin(80000000)) {
    Serial.println("gfx begin failed (framebuffer alloc? enable PSRAM)");
    while (true) delay(1000);
  }
  panel->Display_Brightness(200);
  gfx->fillScreen(BLACK);
  gfx->flush();
  Serial.println("NOVA20 fan display started");
}

void loop() {
  readLidar();
  static uint32_t lastDraw = 0;
  // draw each completed scan, or at 2 Hz if data stops (to show NO DATA)
  if (scanReady || millis() - lastDraw > 500) {
    scanReady = false;
    updateHz();
    updateScale();
    uint32_t t0 = millis();
    render();
    lastDraw = millis();
    static uint32_t dbg = 0;
    if (millis() - dbg > 2000) {
      dbg = millis();
      Serial.printf("scans=%u hz=%.1f bad=%u draw=%ums flush=%ums scale=%umm\n", scans, scanHz, badFrames,
                    flushStart - t0, lastDraw - flushStart, scales[scaleIdx]);
    }
  }
}
