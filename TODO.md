# TODO

Open tasks that are recorded but not yet started.

## Hardware

- [ ] **Keep the onboard LED visible through the sensor housing.**
  The ESP8266's built-in LED (D4 / GPIO2, see `hardware/SCHEMATIC.md`) is the
  only at-a-glance sign that a board is being flashed, booting, or otherwise
  alive. Inside the housing it can't be seen, so there is no way to tell that
  an upload (USB or OTA) is in progress without opening the case or watching
  the serial monitor.
  - Options to evaluate: a small window or hole over the LED, a light pipe,
    a translucent lid/section, or an external indicator LED wired to a spare
    GPIO and mounted in the housing wall.
  - Must stay compatible with the optional waterproof enclosure in
    `hardware/BOM.md` (a bare hole defeats the seal; a light pipe or clear
    window does not).
  - Possible firmware follow-up: `firmware/src` does not currently drive the
    LED at all, so the only blinking is the bootloader/upload activity on
    GPIO2. Once the LED is visible, consider explicit status patterns (OTA in
    progress, WiFi connecting, post failed).
  - Recorded 2026-11-29. Not started.
