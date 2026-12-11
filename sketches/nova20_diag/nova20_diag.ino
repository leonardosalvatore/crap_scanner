// NOVA20 diagnostic: cycle baud rates, count bytes and 0x59 0x59 headers, hex-dump the start.
#define LIDAR_RX 17
#define LIDAR_TX 18

const uint32_t bauds[] = {921600, 460800, 230400, 115200, 256000, 57600, 9600};

void setup() {
  Serial.begin(115200);
  delay(1500);
  Serial.println("NOVA20 diag start");
}

void loop() {
  for (uint32_t baud : bauds) {
    Serial1.end();
    Serial1.setRxBufferSize(4096);
    Serial1.begin(baud, SERIAL_8N1, LIDAR_RX, LIDAR_TX);
    delay(50);
    while (Serial1.available()) Serial1.read();  // flush

    uint32_t n = 0, hdr = 0;
    uint8_t prev = 0, dump[32];
    uint32_t t0 = millis();
    while (millis() - t0 < 2000) {
      while (Serial1.available()) {
        uint8_t b = Serial1.read();
        if (n < 32) dump[n] = b;
        if (prev == 0x59 && b == 0x59) hdr++;
        prev = b;
        n++;
      }
    }
    Serial.printf("baud=%u bytes=%u hdr5959=%u :", baud, n, hdr);
    for (uint32_t i = 0; i < n && i < 32; i++) Serial.printf(" %02X", dump[i]);
    Serial.printf("\n  RX pin level now: %d\n", digitalRead(LIDAR_RX));
  }
  Serial.println("----");
}
