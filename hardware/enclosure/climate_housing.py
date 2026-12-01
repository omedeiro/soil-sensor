#!/usr/bin/env python3
"""
climate_housing.py — parametric two-part housing for the ambient climate node
(NodeMCU ESP-12E dev board + DHT22/AM2302 breakout module).

Both parts print flat-side-down with no supports:
  * base : open-top tray, floor on the bed
  * lid  : flipped, outer face on the bed (lip, posts and blade grow upward)

Run:  python climate_housing.py            (needs `pip install cadquery`)
Out:  out/*.step, out/*.stl

Coordinates (as assembled): origin = inner corner of the base at floor level.
  +X : away from the USB end      +Y : from ESP bay toward sensor bay     +Z : up
All dimensions in millimetres.
"""
from pathlib import Path

import cadquery as cq

# ───────────────────────── component envelopes ─────────────────────────────
# NodeMCU v2 "Amica" form factor (HiLetgo ESP-12E CP2102, micro-USB or USB-C).
# Published figures vary 48–49 x 25.4–26 mm: MEASURE YOUR BOARD and edit here.
BOARD_L = 49.0          # along X
BOARD_W = 26.0          # along Y
BOARD_T = 1.6           # PCB thickness
BOARD_CLEAR = 0.5       # per-side clearance in the bay

# DHT22 / AM2302 sensor body — Aosong datasheet values.
DHT_BODY_L = 25.1
DHT_BODY_W = 15.1
DHT_BODY_H = 7.7
# Breakout PCB under the sensor. Listings disagree (37–40 x 15–21 mm), so the
# bay is sized for the largest; the module is clamped by its body height.
DHT_PCB_L = 40.0
DHT_PCB_W = 20.0
DHT_PCB_T = 1.6

# ───────────────────────── housing parameters ──────────────────────────────
WALL = 2.0
FLOOR = 2.0
LID_T = 2.0
CORNER_R = 3.0

L = 64.0                                   # inner length (board + 14 mm wire room)
BAY_W = BOARD_W + 2 * BOARD_CLEAR          # 27.0  ESP bay inner width
DIV_T = 1.6                                # divider between ESP and sensor bays
SEN_W = 22.0                               # sensor bay inner width
W = BAY_W + DIV_T + SEN_W                  # 50.6  inner width
H = 31.0                                   # inner height (Dupont plugs stand on the pins)

LEDGE_H = 6.0            # board sits pins-up on corner ledges; parts hang below
LEDGE = 4.5              # ledge footprint (square) — board corners are bare PCB
STOP_H = 10.0            # end stop behind the board
DIV_H = 27.8             # divider height (clears the lid lip)

USB_W, USB_H, USB_Z0 = 13.5, 9.4, 0.2      # plug window in the -X wall
USB_CHAMFER = 3.0                          # 45 deg top corners: flat bridge is only 7.5 mm

SLOT = 2.5               # vent slot width
SLOT_Z0 = 8.0            # comb slots start this far above the floor
RAIL_H = 3.0             # sensor module rests on two rails

LIP_T, LIP_H, FIT = 1.6, 3.0, 0.2          # lid locating lip
SNAP = 0.55                                # detent bump height on the lid lip
SNAP_Z = H - 1.8                           # detent centre height
SNAP_Y0, SNAP_Y1 = 5.0, 22.0

POST_R = 3.0
POST_X = (14.0, 38.0)
POST_GAP = 0.4           # gap between lid posts and the PCB

BAY_YC = BAY_W / 2                         # 13.5  ESP bay centreline
SEN_Y0 = BAY_W + DIV_T                     # 28.6
SEN_YC = SEN_Y0 + SEN_W / 2                # 39.6

BOARD_X0 = 0.2
BOARD_Z = LEDGE_H                          # underside of PCB (component side, facing down)
SENSOR_TOP = RAIL_H + DHT_PCB_T + DHT_BODY_H   # 12.3

OUT = Path(__file__).parent / "out"


def box(x0, x1, y0, y1, z0, z1):
    return (cq.Workplane("XY")
            .box(x1 - x0, y1 - y0, z1 - z0, centered=False)
            .translate((x0, y0, z0)))


def prism_x(pts_xz, y0, y1):
    """Extrude an X-Z profile along +Y."""
    return (cq.Workplane("XZ").polyline(pts_xz).close()
            .extrude(-(y1 - y0)).translate((0, y0, 0)))


def comb_x_centres():
    n, pitch = 9, 6.0
    x0 = L / 2 - (n - 1) * pitch / 2
    return [x0 + i * pitch for i in range(n)]


def comb_y_centres():
    return [SEN_YC - 5.5, SEN_YC, SEN_YC + 5.5]


def make_base():
    shell = (box(-WALL, L + WALL, -WALL, W + WALL, -FLOOR, H)
             .edges("|Z").fillet(CORNER_R))
    base = shell.cut(box(0, L, 0, W, 0, H + 1))

    # divider with a wire notch
    div = box(0, L, BAY_W, BAY_W + DIV_T, 0, DIV_H).cut(
        box(26, 40, BAY_W - 1, BAY_W + DIV_T + 1, 14, DIV_H + 1))
    base = base.union(div)

    # board ledges (USB end) and ledges + end stops (far end)
    far = BOARD_X0 + BOARD_L + 0.5
    for y0 in (0, BAY_W - LEDGE):
        base = base.union(box(0, LEDGE, y0, y0 + LEDGE, 0, LEDGE_H))
        base = base.union(box(far - 4.7, far + 2.3, y0, y0 + LEDGE, 0, LEDGE_H))
        base = base.union(box(far, far + 2.3, y0, y0 + LEDGE, 0, STOP_H))

    # sensor rails
    for x0 in (34.0, 57.0):
        base = base.union(box(x0, x0 + 1.6, SEN_Y0, W, 0, RAIL_H))

    # USB plug window — chamfered top corners leave a 7.5 mm bridge
    y0, y1 = BAY_YC - USB_W / 2, BAY_YC + USB_W / 2
    z0, z1, c = USB_Z0, USB_Z0 + USB_H, USB_CHAMFER
    win = (cq.Workplane("YZ")
           .polyline([(y0, z0), (y1, z0), (y1, z1 - c), (y1 - c, z1), (y0 + c, z1), (y0, z1 - c)])
           .close().extrude(WALL + 2).translate((-WALL - 1, 0, 0)))
    base = base.cut(win)

    # comb vents round the sensor bay — open at the top, so nothing bridges
    for xc in comb_x_centres():
        base = base.cut(box(xc - SLOT / 2, xc + SLOT / 2, W - 1, W + WALL + 1,
                            SLOT_Z0, H + 1))
    for yc in comb_y_centres():
        for x0, x1 in ((-WALL - 1, 1), (L - 1, L + WALL + 1)):
            base = base.cut(box(x0, x1, yc - SLOT / 2, yc + SLOT / 2,
                                SLOT_Z0, H + 1))

    # snap detent grooves (45 deg V) in both end walls
    g = SNAP + 0.05
    base = base.cut(prism_x([(0.01, SNAP_Z - g), (-g, SNAP_Z), (0.01, SNAP_Z + g)],
                            SNAP_Y0, SNAP_Y1))
    base = base.cut(prism_x([(L - 0.01, SNAP_Z - g), (L + g, SNAP_Z),
                             (L - 0.01, SNAP_Z + g)], SNAP_Y0, SNAP_Y1))

    # keyhole for a wall screw (hang USB-end down)
    kx, ky = 54.0, BAY_YC
    key = (cq.Workplane("XY").circle(4.0).extrude(FLOOR + 2)
           .union(cq.Workplane("XY").center(6, 0).circle(2.0).extrude(FLOOR + 2))
           .union(cq.Workplane("XY").center(3, 0).rect(6, 4.0).extrude(FLOOR + 2))
           .translate((kx, ky, -FLOOR - 1)))
    return base.cut(key)


def lid_vents():
    """(x0, x1, y0, y1) of each through-slot in the lid."""
    v = [(x - SLOT / 2, x + SLOT / 2, SEN_Y0 + 3, W - 3)
         for x in (10, 16, 22, 28, 34, 40, 58)]
    for x in (20, 26, 32, 38, 44):
        v.append((x - SLOT / 2, x + SLOT / 2, 3.0, 9.5))
        v.append((x - SLOT / 2, x + SLOT / 2, 17.5, 24.0))
    return v


def make_lid():
    """Lid in its assembled position (plate from z=H to H+LID_T)."""
    lid = (box(-WALL, L + WALL, -WALL, W + WALL, H, H + LID_T)
           .edges("|Z").fillet(CORNER_R))
    z0 = H - LIP_H
    a, b = FIT, FIT + LIP_T
    lid = lid.union(box(a, b, 4, W - 4, z0, H))
    lid = lid.union(box(L - b, L - a, 4, W - 4, z0, H))
    lid = lid.union(box(4, L - 4, a, b, z0, H))
    lid = lid.union(box(4, L - 4, W - b, W - a, z0, H))

    # snap bumps on the two end lips
    lid = lid.union(prism_x([(a + 0.01, SNAP_Z - SNAP), (a - SNAP, SNAP_Z),
                             (a + 0.01, SNAP_Z + SNAP)], SNAP_Y0 + 0.5, SNAP_Y1 - 0.5))
    lid = lid.union(prism_x([(L - a - 0.01, SNAP_Z - SNAP), (L - a + SNAP, SNAP_Z),
                             (L - a - 0.01, SNAP_Z + SNAP)], SNAP_Y0 + 0.5, SNAP_Y1 - 0.5))

    # board hold-down posts
    zb = BOARD_Z + BOARD_T + POST_GAP
    for x in POST_X:
        lid = lid.union(cq.Workplane("XY").circle(POST_R).extrude(H - zb)
                        .translate((x, BAY_YC, zb)))

    # sensor hold-down blade (T section)
    zs = SENSOR_TOP + POST_GAP
    lid = lid.union(box(50.2, 51.8, SEN_YC - 6, SEN_YC + 6, zs, H))
    lid = lid.union(box(48.0, 54.0, SEN_YC - 0.8, SEN_YC + 0.8, zs, H))

    for x0, x1, y0, y1 in lid_vents():
        lid = lid.cut(box(x0, x1, y0, y1, H - 1, H + LID_T + 1))
    return lid


def make_board():
    """Reference envelope of the NodeMCU, mounted pins-up."""
    x0, y0, z = BOARD_X0, BOARD_CLEAR, BOARD_Z
    b = box(x0, x0 + BOARD_L, y0, y0 + BOARD_W, z, z + BOARD_T)
    b = b.union(box(x0 + 24.5, x0 + BOARD_L, BAY_YC - 8, BAY_YC + 8, z - 3.2, z))  # ESP-12E
    b = b.union(box(x0, x0 + 7.4, BAY_YC - 4.5, BAY_YC + 4.5, z - 3.3, z))        # USB
    for yr in (BAY_YC - 11.43, BAY_YC + 11.43):                                    # headers
        b = b.union(box(x0 + 5.5, x0 + 43.6, yr - 1.25, yr + 1.25,
                        z + BOARD_T, z + BOARD_T + 2.5))
        b = b.union(box(x0 + 6.4, x0 + 42.7, yr - 0.32, yr + 0.32,
                        z + BOARD_T + 2.5, z + BOARD_T + 8.5))
    return b


def make_sensor():
    """Reference envelope of the DHT22 breakout, sensor grille up."""
    x1 = L - 0.5
    z = RAIL_H
    s = box(x1 - DHT_PCB_L, x1, SEN_YC - DHT_PCB_W / 2, SEN_YC + DHT_PCB_W / 2,
            z, z + DHT_PCB_T)
    s = s.union(box(x1 - 0.4 - DHT_BODY_L, x1 - 0.4, SEN_YC - DHT_BODY_W / 2,
                    SEN_YC + DHT_BODY_W / 2, z + DHT_PCB_T, SENSOR_TOP))
    s = s.union(box(x1 - DHT_PCB_L - 6, x1 - DHT_PCB_L + 2.5, SEN_YC - 3.8,
                    SEN_YC + 3.8, z + DHT_PCB_T, z + DHT_PCB_T + 2.5))
    return s


def lid_print_orientation(lid):
    """Flip so the outer face is on the bed at z=0."""
    return (lid.rotate((0, 0, 0), (1, 0, 0), 180)
            .translate((0, W, H + LID_T)))


def volume(wp):
    return wp.val().Volume()


def main():
    OUT.mkdir(exist_ok=True)
    base, lid, board, sensor = make_base(), make_lid(), make_board(), make_sensor()

    cq.exporters.export(base, str(OUT / "housing_base.step"))
    cq.exporters.export(lid, str(OUT / "housing_lid.step"))
    cq.exporters.export(base.translate((0, 0, FLOOR)), str(OUT / "housing_base.stl"),
                        tolerance=0.02, angularTolerance=0.1)
    cq.exporters.export(lid_print_orientation(lid), str(OUT / "housing_lid.stl"),
                        tolerance=0.02, angularTolerance=0.1)

    asm = cq.Assembly(name="climate_housing")
    asm.add(base, name="base", color=cq.Color(0.85, 0.85, 0.82))
    asm.add(lid, name="lid", color=cq.Color(0.85, 0.85, 0.82))
    asm.add(board, name="nodemcu_ref", color=cq.Color(0.1, 0.25, 0.45))
    asm.add(sensor, name="dht22_ref", color=cq.Color(0.95, 0.95, 0.95))
    asm.save(str(OUT / "housing_assembly.step"))

    print(f"outer size  : {L + 2 * WALL:.1f} x {W + 2 * WALL:.1f} x {H + FLOOR + LID_T:.1f} mm")
    print(f"base volume : {volume(base) / 1000:.1f} cm3   lid volume: {volume(lid) / 1000:.1f} cm3")
    pairs = {"base/lid": (base, lid), "base/board": (base, board),
             "base/sensor": (base, sensor), "lid/board": (lid, board),
             "lid/sensor": (lid, sensor), "board/sensor": (board, sensor)}
    for name, (p, q) in pairs.items():
        shp = p.intersect(q).val()
        v = shp.Volume() if shp is not None and shp.isValid() else 0.0
        print(f"interference {name:13s}: {v:.3f} mm3")


if __name__ == "__main__":
    main()
