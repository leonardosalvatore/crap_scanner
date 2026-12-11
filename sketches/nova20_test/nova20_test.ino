// NOVA20 bring-up test: parse 9-byte frames on UART1 and print them over USB.
#define LIDAR_RX 17  // <- NOVA20 TX (green)
#define LIDAR_TX 18  // -> NOVA20 RX (white)

uint8_t buf[9];
int idx = 0;

uint32_t bytesRx = 0, framesOk = 0, framesBad = 0;
uint32_t lastStat = 0;

void setup() {
  Serial.begin(115200);  // USB debug
  Serial1.setRxBufferSize(4096);
  Serial1.begin(921600, SERIAL_8N1, LIDAR_RX, LIDAR_TX);
  gpio_pullup_en((gpio_num_t)LIDAR_RX);  // idle-high when sensor is unplugged (no noise bytes)
  delay(500);
  Serial.println("NOVA20 test start (UART1 921600, RX=IO17 TX=IO18)");
}

void loop() {
  while (Serial1.available()) {
    uint8_t b = Serial1.read();
    bytesRx++;
    if (idx == 0 && b != 0x59) continue;
    if (idx == 1 && b != 0x59) { idx = 0; continue; }
    buf[idx++] = b;
    if (idx == 9) {
      idx = 0;
      uint8_t sum = 0;
      for (int i = 0; i < 8; i++) sum += buf[i];
      if (sum != buf[8]) { framesBad++; continue; }
      framesOk++;
      uint16_t dist = buf[2] | (buf[3] << 8);
      uint16_t peak = buf[4] | (buf[5] << 8);
      uint8_t zone = buf[7];
      Serial.printf("ch%u dist=%u mm peak=%u temp=%d\n", zone, dist, peak, (int8_t)buf[6]);
    }
  }

  // Once per second: link statistics (shows whether any bytes arrive at all)
  if (millis() - lastStat >= 1000) {
    lastStat = millis();
    Serial.printf("[stat] bytes=%u ok=%u bad=%u\n", bytesRx, framesOk, framesBad);
  }
}
