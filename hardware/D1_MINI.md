# D1 mini build (USB-C, CH340C)

A smaller board for the same soil probe: the WEMOS D1 mini layout with a USB-C
socket, a CH340C USB bridge and an ESP-12F. It is 25.6 x 34.2 mm against the
NodeMCU's 26 x 48 mm, and it has **no mounting holes**.

![D1 mini wiring](d1-mini-wiring.svg)

## Wiring

| Sensor (v1.2) | D1 mini | Wire   |
|---------------|---------|--------|
| VCC           | 3V3     | red    |
| GND           | GND     | black  |
| AOUT          | A0      | yellow |

Power comes in on the USB-C. Nothing else is connected.

1. Cut the Dupont ends off the sensor's cable, leaving about 45 mm from the
   JST plug. The JST end stays, so the sensor still unplugs.
2. Strip about 2 mm, tin, and solder the three leads into the 3V3, GND and A0
   holes **from the ESP-12F side**. No headers are fitted.
3. Lay the leads flat over the ESP-12F's shield can, toward the antenna end.
   That is the path the housing leaves for them.

Go by the VCC / GND / AOUT silkscreen beside the sensor's connector rather than
by colour: cable colours vary between batches.

## Notes

- **Sensor on 3V3, not 5V.** The D1 mini's A0 pin goes through an on-board
  220k / 100k divider to the ESP8266's 1.0 V ADC, so A0 reads 0 to 3.2 V full
  scale (the NodeMCU has the same divider). Powered from 3V3, the sensor's
  output stays inside that range.
- **Firmware is unchanged.** The pins are the same as on the NodeMCU (A0 for
  the probe, the on-board LED on D4 / GPIO2), and both boards carry a 4 MB
  ESP-12F, so the `esp8266` (`nodemcuv2`) build runs as it is. The USB port is
  a CH340C, which macOS and Linux drive out of the box.
- **Calibrate the new probe.** Read the air and water values as described in
  [SCHEMATIC.md](SCHEMATIC.md#calibration-procedure); they differ from board to
  board as well as from sensor to sensor.

## Housing

The housing is `parts/soil_sensor_mini_pod.py` in the
[mech-design](https://github.com/omedeiro/mech-design) repository: a flat
tray and a snap-in lid, 29.2 x 14.1 x 70 mm, printed with no support. The board
drops into a pocket shaped to its outline and the lid's ribs hold it down; the
blade lies in a channel below it with a rigid tooth in each notch.
