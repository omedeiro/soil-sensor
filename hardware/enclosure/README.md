# Climate Sensor Housing

Two-part snap-lid housing for the ambient climate nodes: a NodeMCU ESP-12E dev
board plus a DHT22/AM2302 breakout module. Not for soil probes.

Outside size 68.0 × 54.6 × 35.0 mm. Both parts print flat with no supports.

**Status: Rev A, not yet test-printed.** Measure your boards first (see below).

## Files

| File | What it is |
| ---- | ---------- |
| `climate_housing.py` | Parametric CadQuery model; exports STEP/STL and runs an interference check |
| `drawings.py` | Renders the drawing sheets and runs the overhang (support-free) check |
| `out/housing_base.stl`, `out/housing_lid.stl` | Meshes in print orientation |
| `out/housing_base.step`, `out/housing_lid.step` | Solids in assembled position |
| `out/housing_assembly.step` | Both parts plus board and sensor reference envelopes |
| `out/drawing_base.png`, `drawing_lid.png`, `drawing_assembly.png` | Dimensioned drawings |
| `out/view_*.png` | Isometric views (assembled, open, exploded, lid as printed) |

Rebuild:

```bash
pip install cadquery matplotlib
python climate_housing.py
python drawings.py
```

## Parts it is sized around

| Part | Source | Envelope used |
| ---- | ------ | ------------- |
| HiLetgo NodeMCU ESP-12E CP2102 (micro-USB and USB-C) | Amazon orders, Apr–May 2026 | 49 × 26 × 1.6 mm PCB |
| DHT22 / AM2302 sensor body | Standard package size | 25.1 × 15.1 × 7.7 mm |
| HiLetgo DHT22/AM2302 breakout | Amazon order, May 2026 | PCB up to 40 × 20 mm |

Neither HiLetgo listing publishes a mechanical drawing and third-party figures
disagree (board 48–49 × 25.4–26; sensor PCB 37–40 × 15–21). **Measure before
printing** and edit the constants at the top of `climate_housing.py`:

| Constant | Default | Measure |
| -------- | ------- | ------- |
| `BOARD_L`, `BOARD_W` | 49.0, 26.0 | NodeMCU PCB outline |
| `DHT_PCB_L`, `DHT_PCB_W` | 40.0, 20.0 | Sensor breakout PCB outline (bay is 22 wide) |
| `DHT_PCB_T + DHT_BODY_H` | 9.3 | PCB underside to top of the sensor grille |
| `SNAP`, `FIT` | 0.55, 0.2 | Lid snap bump and lip gap — tune to your printer |

## Design

- **ESP bay** — board sits pins-up on four corner ledges, 6 mm off the floor, so
  jumper plugs go on from above. USB socket faces the chamfered window in the
  end wall. 14 mm beyond the board end is slack room for wires.
- **Sensor bay** — separated by a divider so ESP heat stays off the DHT22;
  15 comb slots in the walls and 7 lid slots give it airflow. The module rests
  on two 3 mm rails, grille up.
- **Lid** — two Ø6 posts and a T-blade stop 0.4 mm above the boards. Four lip
  strips locate it; bumps on the two end strips click into 45° V-grooves.
- **Mounting** — keyhole (Ø8 / 4 mm slot) in the floor; hang USB-end down.

## Printing

| Setting | Value |
| ------- | ----- |
| Material | PLA or PETG |
| Layer / nozzle | 0.2 mm / 0.4 mm |
| Walls / infill | 3 perimeters / 15% |
| Supports | None |
| Base | Floor on the bed |
| Lid | Outer face on the bed (the STL is already flipped) |

`drawings.py` checks every mesh face: the lid has none overhanging more than
45°; the base has one, a 7.5 mm bridge over the USB window.

## Assembly

1. Flash the board over USB, or confirm OTA works — the RST/FLASH buttons face
   the floor once it is installed.
2. Plug three F-F jumpers onto the sensor header.
3. Lay the sensor on the rails, grille up, body toward the far end wall.
4. Drop the board in pins-up, USB socket at the window.
5. Route the jumpers through the divider notch and press the lid on until both
   ends click.

| DHT22 module | NodeMCU |
| ------------ | ------- |
| + (VCC) | 3V3 |
| out (data) | D2 (GPIO4) — `DHT_PIN` in `firmware/src/config.h` |
| − (GND) | GND |
