// QMI8658 probe: print accel (g) and gyro (dps) at 5 Hz.
#include <Wire.h>
#include "pin_config.h"
#include "SensorQMI8658.hpp"
SensorQMI8658 qmi;
void setup() {
  Serial.begin(115200);
  delay(1000);
  if (!qmi.begin(Wire, QMI8658_L_SLAVE_ADDRESS, IIC_SDA, IIC_SCL)) {
    while (1) { Serial.println("QMI8658 not found"); delay(1000); }
  }
  Serial.printf("QMI8658 chip id 0x%02X\n", qmi.getChipID());
  qmi.configAccelerometer(SensorQMI8658::ACC_RANGE_4G, SensorQMI8658::ACC_ODR_250Hz, SensorQMI8658::LPF_MODE_0);
  qmi.configGyroscope(SensorQMI8658::GYR_RANGE_512DPS, SensorQMI8658::GYR_ODR_224_2Hz, SensorQMI8658::LPF_MODE_0);
  qmi.enableAccelerometer();
  qmi.enableGyroscope();
}
void loop() {
  float ax, ay, az, gx, gy, gz;
  if (qmi.getDataReady()) {
    qmi.getAccelerometer(ax, ay, az);
    qmi.getGyroscope(gx, gy, gz);
    Serial.printf("acc %+.3f %+.3f %+.3f g   gyr %+7.2f %+7.2f %+7.2f dps\n", ax, ay, az, gx, gy, gz);
  }
  delay(200);
}
