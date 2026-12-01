#!/usr/bin/env python3
"""
drawings.py — hidden-line drawings and a support-free printability check for
the climate housing. Needs cadquery, numpy, matplotlib.

Run:  python drawings.py      → out/drawing_*.png, out/view_*.png, printability report
"""
import numpy as np
import cadquery as cq
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.collections import LineCollection, PolyCollection
from OCP.BRepLib import BRepLib
from OCP.gp import gp_Ax2, gp_Dir, gp_Pnt
from OCP.HLRAlgo import HLRAlgo_Projector
from OCP.HLRBRep import HLRBRep_Algo, HLRBRep_HLRToShape

import climate_housing as m

INK, DIM, HID = "#16212B", "#1F5F8B", "#9AA3AB"
FILL = {"housing": "#E9B58F", "board": "#8FB4CF", "sensor": "#CFCFC6"}
FS = 12.5
OUT = m.OUT


# ───────────────────────────── projection ──────────────────────────────────
def frame(n, vx=None):
    n = np.array(n, float) / np.linalg.norm(n)
    if vx is None:
        vx = np.cross([0, 0, 1], n)
    vx = np.array(vx, float) / np.linalg.norm(vx)
    return n, vx, np.cross(n, vx)


def hlr(shapes, n, vx):
    algo = HLRBRep_Algo()
    for s in shapes:
        algo.Add(s.val().wrapped)
    algo.Projector(HLRAlgo_Projector(gp_Ax2(gp_Pnt(0, 0, 0), gp_Dir(*n), gp_Dir(*vx))))
    algo.Update()
    algo.Hide()
    h = HLRBRep_HLRToShape(algo)

    def lines(getters):
        out = []
        for g in getters:
            c = g()
            if c is None or c.IsNull():
                continue
            BRepLib.BuildCurves3d_s(c)
            for e in cq.Shape(c).Edges():
                k = 2 if e.geomType() == "LINE" else 28
                out.append(np.array([[p.x, p.y] for p in
                                     (e.positionAt(t) for t in np.linspace(0, 1, k))]))
        return out

    return (lines([h.VCompound, h.OutLineVCompound, h.Rg1LineVCompound]),
            lines([h.HCompound, h.OutLineHCompound]))


def draw_view(ax, shapes, n, vx=None, at=(0, 0), hidden=False, lw=1.1, fills=()):
    """Draw shapes projected along n. Returns T(world xyz) -> plot xy and bbox."""
    n, vx, vy = frame(n, vx)
    vis, hid = hlr(shapes, n, vx)
    pts = np.vstack(vis)
    off = np.array(at) - pts.min(axis=0)
    for shp, colour in fills:
        for f in shp:
            v, tri = f.tessellate(0.05)
            p = np.array([[np.dot(q.toTuple(), vx), np.dot(q.toTuple(), vy)] for q in v]) + off
            ax.add_collection(PolyCollection([p[list(t)] for t in tri], facecolors=colour,
                                             edgecolors=colour, linewidths=0.2, zorder=1))
    if hidden and hid:
        ax.add_collection(LineCollection([h + off for h in hid], colors=HID,
                                         linewidths=0.6, linestyles=(0, (4, 3)), zorder=2))
    ax.add_collection(LineCollection([v + off for v in vis], colors=INK,
                                     linewidths=lw, capstyle="round", zorder=3))

    def T(x, y, z):
        return np.array([np.dot((x, y, z), vx), np.dot((x, y, z), vy)]) + off

    lo, hi = pts.min(axis=0) + off, pts.max(axis=0) + off
    return T, (lo[0], lo[1], hi[0], hi[1])


def cut_keep(wp, axis, value, keep="+"):
    """Remove the half of wp on one side of axis=value."""
    big = 500
    lo = [-big] * 3
    hi = [big] * 3
    i = "xyz".index(axis)
    if keep == "+":
        hi[i] = value
    else:
        lo[i] = value
    return wp.cut(m.box(lo[0], hi[0], lo[1], hi[1], lo[2], hi[2]))


def cut_faces(wp, axis, value):
    i = "xyz".index(axis)
    out = []
    for f in wp.faces().vals():
        if f.geomType() != "PLANE":
            continue
        if abs(abs(f.normalAt().toTuple()[i]) - 1) < 1e-6 and abs(f.Center().toTuple()[i] - value) < 1e-5:
            out.append(f)
    return out


# ───────────────────────────── annotation ──────────────────────────────────
ARROW = dict(arrowstyle="<|-|>", color=DIM, lw=0.9, shrinkA=0, shrinkB=0, mutation_scale=9)


def hdim(ax, p1, p2, y, text=None, fs=FS):
    x1, x2 = p1[0], p2[0]
    for p in (p1, p2):
        ax.plot([p[0], p[0]], [p[1] + np.sign(y - p[1]) * 0.8, y + np.sign(y - p[1]) * 1.2],
                color=DIM, lw=0.6, zorder=4)
    ax.annotate("", (x1, y), (x2, y), arrowprops=ARROW, zorder=4)
    ax.text((x1 + x2) / 2, y + 0.8, text or f"{abs(x2 - x1):.1f}", ha="center", va="bottom",
            color=DIM, fontsize=fs, zorder=5)


def vdim(ax, p1, p2, x, text=None, fs=FS, side="left"):
    y1, y2 = p1[1], p2[1]
    for p in (p1, p2):
        ax.plot([p[0] + np.sign(x - p[0]) * 0.8, x + np.sign(x - p[0]) * 1.2], [p[1], p[1]],
                color=DIM, lw=0.6, zorder=4)
    ax.annotate("", (x, y1), (x, y2), arrowprops=ARROW, zorder=4)
    dx, ha = (-0.9, "right") if side == "left" else (0.9, "left")
    ax.text(x + dx, (y1 + y2) / 2, text or f"{abs(y2 - y1):.1f}", ha=ha, va="center",
            color=DIM, fontsize=fs, zorder=5)


def label(ax, bbox, text, dy=-4.5, fs=FS + 1):
    ax.text((bbox[0] + bbox[2]) / 2, bbox[1] + dy, text, ha="center", va="top",
            color=INK, fontsize=fs, fontweight="bold")


def note(ax, xy, xytext, text, fs=FS - 0.5):
    ax.annotate(text, xy, xytext, color=INK, fontsize=fs, ha="left", va="center", zorder=6,
                arrowprops=dict(arrowstyle="-|>", color=INK, lw=0.7, mutation_scale=8))


def sheet(w, h, xlim, ylim):
    fig, ax = plt.subplots(figsize=(w, h), dpi=220)
    ax.set_aspect("equal")
    ax.set_xlim(*xlim)
    ax.set_ylim(*ylim)
    ax.axis("off")
    fig.subplots_adjust(0, 0, 1, 1)
    return fig, ax


def save(fig, name):
    fig.savefig(OUT / name, transparent=True)
    plt.close(fig)
    print("wrote", name)


def section_line(ax, p1, p2, tag):
    ax.plot([p1[0], p2[0]], [p1[1], p2[1]], color="#C2491D", lw=0.9,
            linestyle=(0, (10, 3, 2, 3)), zorder=6)
    for p in (p1, p2):
        ax.text(p[0], p[1], tag, color="#C2491D", fontsize=FS, fontweight="bold",
                ha="center", va="center", zorder=7,
                bbox=dict(boxstyle="circle,pad=0.15", fc="white", ec="#C2491D", lw=0.8))


# ───────────────────────────── sheets ──────────────────────────────────────
def sheet_base(base):
    fig, ax = sheet(10, 7.4, (-24, 182), (-12, 140.5))
    t, wl, fl = m.WALL, m.W, m.FLOOR

    # top view
    T, b = draw_view(ax, [base], (0, 0, 1), (1, 0, 0), at=(0, 62))
    label(ax, b, "TOP VIEW", dy=-13)
    hdim(ax, T(-t, -t, 0), T(m.L + t, -t, 0), b[1] - 7)
    hdim(ax, T(0, wl, 0), T(m.L, wl, 0), b[3] + 6, f"{m.L:.1f} inside")
    vdim(ax, T(-t, -t, 0), T(-t, wl + t, 0), b[0] - 7)
    vdim(ax, T(m.L, 0, 0), T(m.L, m.BAY_W, 0), b[2] + 7, f"{m.BAY_W:.1f}\nESP bay", side="right")
    vdim(ax, T(m.L, m.SEN_Y0, 0), T(m.L, wl, 0), b[2] + 7, f"{m.SEN_W:.1f}\nsensor bay", side="right")
    section_line(ax, T(-t - 5, m.BAY_YC, 0), T(m.L + t + 5, m.BAY_YC, 0), "A")
    far = m.BOARD_X0 + m.BOARD_L + 0.5
    hdim(ax, T(0, 9, 0), T(far, 9, 0), T(0, 9, 0)[1], f"{far:.1f} board pocket", fs=FS - 1.5)

    # section A-A
    cut = cut_keep(base, "y", m.BAY_YC)
    T, b = draw_view(ax, [cut], (0, -1, 0), (1, 0, 0), at=(0, 6),
                     fills=[(cut_faces(cut, "y", m.BAY_YC), FILL["housing"])])
    label(ax, b, "SECTION A–A  (ESP bay centreline)", dy=-10)
    vdim(ax, T(-t, 0, -fl), T(-t, 0, m.H), b[0] - 7)
    vdim(ax, T(m.L + t, 0, 0), T(m.L + t, 0, m.H), b[2] + 6, f"{m.H:.1f} inside", side="right")
    vdim(ax, T(14, 0, 0), T(14, 0, m.LEDGE_H), T(14, 0, 0)[0], f"{m.LEDGE_H:.1f} ledge", side="right")
    vdim(ax, T(58, 0, 0), T(58, 0, m.STOP_H), T(58, 0, 0)[0], f"{m.STOP_H:.0f}", side="right", fs=FS - 1.5)
    note(ax, T(54, 0, -1), T(8, 0, -6.5), "keyhole Ø8 / 4 slot")

    # USB end
    T, b = draw_view(ax, [base], (-1, 0, 0), (0, -1, 0), at=(104, 76), hidden=True)
    label(ax, b, "USB END  (–X)")
    y0, y1 = m.BAY_YC - m.USB_W / 2, m.BAY_YC + m.USB_W / 2
    hdim(ax, T(-t, y0, m.USB_Z0 + m.USB_H), T(-t, y1, m.USB_Z0 + m.USB_H), b[3] + 5, f"{m.USB_W:.1f}")
    vdim(ax, T(-t, y0, m.USB_Z0), T(-t, y0, m.USB_Z0 + m.USB_H), b[2] + 6, f"{m.USB_H:.1f}", side="right")
    vdim(ax, T(-t, wl + t, -fl), T(-t, wl + t, m.H), b[0] - 6)

    # comb side
    T, b = draw_view(ax, [base], (0, 1, 0), (-1, 0, 0), at=(100, 6), hidden=False)
    label(ax, b, "VENT SIDE  (+Y)")
    xs = m.comb_x_centres()
    hdim(ax, T(xs[1], wl + t, m.H), T(xs[0], wl + t, m.H), b[3] + 5, "9 × 2.5 slots @ 6.0")
    vdim(ax, T(m.L + t, wl + t, 0), T(m.L + t, wl + t, m.SLOT_Z0), b[0] - 6, f"{m.SLOT_Z0:.1f}")
    save(fig, "drawing_base.png")


def sheet_lid(base, lid):
    fig, ax = sheet(10, 7.4, (-24, 182), (-12, 140.5))
    t, wl = m.WALL, m.W

    T, b = draw_view(ax, [lid], (0, 0, -1), (1, 0, 0), at=(0, 62))
    label(ax, b, "INSIDE VIEW  (faces up when printing)", dy=-13)
    hdim(ax, T(-t, wl + t, 0), T(m.L + t, wl + t, 0), b[1] - 7)
    vdim(ax, T(-t, -t, 0), T(-t, wl + t, 0), b[0] - 7)
    hdim(ax, T(-t, 0, 0), T(m.POST_X[0], 0, 0), b[3] + 5, f"{m.POST_X[0] + t:.1f}")
    hdim(ax, T(m.POST_X[0], 0, 0), T(m.POST_X[1], 0, 0), b[3] + 5, f"{m.POST_X[1] - m.POST_X[0]:.1f}")
    note(ax, T(m.POST_X[1] + 2.2, m.BAY_YC + 2.2, 0), T(m.L + t + 3, m.BAY_YC + 9, 0), "2 × Ø6 post")
    note(ax, T(52, m.SEN_YC, 0), T(m.L + t + 3, m.SEN_YC - 9, 0), "sensor blade")
    section_line(ax, T(-t - 5, m.BAY_YC, 0), T(m.L + t + 5, m.BAY_YC, 0), "A")
    section_line(ax, T(-t - 5, m.SEN_YC, 0), T(m.L + t + 5, m.SEN_YC, 0), "B")

    cut = cut_keep(lid, "y", m.BAY_YC)
    T, b = draw_view(ax, [cut], (0, -1, 0), (1, 0, 0), at=(0, 6),
                     fills=[(cut_faces(cut, "y", m.BAY_YC), FILL["housing"])])
    label(ax, b, "SECTION A–A  (posts)")
    zb = m.BOARD_Z + m.BOARD_T + m.POST_GAP
    vdim(ax, T(m.POST_X[0], 0, zb), T(m.POST_X[0], 0, m.H), T(m.POST_X[0] - 9, 0, 0)[0], f"{m.H - zb:.1f}")
    vdim(ax, T(m.L + t, 0, m.H), T(m.L + t, 0, m.H + m.LID_T), b[2] + 6, f"{m.LID_T:.1f}", side="right")
    vdim(ax, T(-t, 0, m.H - m.LIP_H), T(-t, 0, m.H), b[0] - 6, f"{m.LIP_H:.1f} lip")

    cut = cut_keep(lid, "y", m.SEN_YC)
    T, b = draw_view(ax, [cut], (0, -1, 0), (1, 0, 0), at=(100, 6),
                     fills=[(cut_faces(cut, "y", m.SEN_YC), FILL["housing"])])
    label(ax, b, "SECTION B–B  (sensor blade)")
    zs = m.SENSOR_TOP + m.POST_GAP
    vdim(ax, T(48, 0, zs), T(48, 0, m.H), T(38, 0, 0)[0], f"{m.H - zs:.1f}")

    # snap detail, 6:1
    s = 6.0
    parts = []
    for wp, col in ((base, "#D9D4C7"), (lid, FILL["housing"])):
        c = cut_keep(wp, "y", m.BAY_YC).intersect(m.box(-3, 3.2, m.BAY_YC, m.BAY_YC + 2, 26.4, 34))
        parts.append((c, col))
    scaled = [(cq.Workplane(obj=c.val().scale(s)), col) for c, col in parts]
    T, b = draw_view(ax, [c for c, _ in scaled], (0, -1, 0), (1, 0, 0), at=(112, 76),
                     fills=[(cut_faces(c, "y", m.BAY_YC * s), col) for c, col in scaled])
    label(ax, b, "SNAP DETAIL  6 : 1")
    note(ax, T(-0.25 * s, 0, m.SNAP_Z * s), (b[2] + 4, b[1] + 16), f"{m.SNAP:.2f} bump in\n45° V-groove")
    note(ax, T(1.0 * s, 0, 28.6 * s), (b[2] + 4, b[1] + 5), f"lip, {m.FIT:.1f} fit gap")
    ax.text(b[0] - 2, b[1] + 8, "base\nwall", ha="right", va="center", fontsize=FS - 1, color=INK)
    ax.text(b[0] - 2, b[3] - 4, "lid", ha="right", va="center", fontsize=FS - 1, color=INK)
    save(fig, "drawing_lid.png")


def sheet_assembly(base, lid, board, sensor):
    fig, ax = sheet(10, 7.4, (-24, 182), (-12, 140.5))
    t, wl, fl = m.WALL, m.W, m.FLOOR
    parts = [(base, FILL["housing"]), (lid, FILL["housing"]),
             (board, FILL["board"]), (sensor, FILL["sensor"])]

    def section(axis, val, n, vx, at):
        cuts = [(cut_keep(p, axis, val, "+"), c) for p, c in parts]
        cuts = [(c, col) for c, col in cuts if c.val() is not None and c.solids().size() > 0]
        return draw_view(ax, [c for c, _ in cuts], n, vx, at=at,
                         fills=[(cut_faces(c, axis, val), col) for c, col in cuts])

    T, b = section("y", m.BAY_YC, (0, -1, 0), (1, 0, 0), (0, 74))
    label(ax, b, "SECTION A–A  ESP bay — board sits pins-up")
    vdim(ax, T(-t, 0, -fl), T(-t, 0, m.H + m.LID_T), b[0] - 7)
    ztop = m.BOARD_Z + m.BOARD_T
    vdim(ax, T(57, 0, ztop), T(57, 0, m.H), T(57, 0, 0)[0], f"{m.H - ztop:.1f}", side="right")
    vdim(ax, T(m.L + t, 0, 0), T(m.L + t, 0, m.BOARD_Z), b[2] + 6, f"{m.BOARD_Z:.1f}", side="right")
    note(ax, T(3, 0, 4.4), (b[0] - 21, b[1] - 5), "USB")
    note(ax, T(55, 0, 4), (b[2] + 3, b[1] + 22), "14 mm\nwire room")

    T, b = section("y", m.SEN_YC, (0, -1, 0), (1, 0, 0), (0, 8))
    label(ax, b, "SECTION B–B  sensor bay")
    vdim(ax, T(m.L + t, 0, 0), T(m.L + t, 0, m.SENSOR_TOP), b[2] + 6, f"{m.SENSOR_TOP:.1f}", side="right")
    vdim(ax, T(-t, 0, 0), T(-t, 0, m.RAIL_H), b[0] - 6, f"{m.RAIL_H:.1f} rail")

    T, b = section("x", 42.0, (-1, 0, 0), (0, -1, 0), (104, 74))
    label(ax, b, "SECTION C–C  across both bays (x = 42)")
    note(ax, T(42, m.BAY_W + 0.8, 24), (b[0] + 2, b[3] + 9), "divider keeps ESP heat off the sensor")

    for i, (k, c) in enumerate((("printed", FILL["housing"]), ("NodeMCU", FILL["board"]),
                                ("DHT22", FILL["sensor"]))):
        ax.add_patch(plt.Rectangle((104 + i * 24, 50), 4, 4, fc=c, ec=INK, lw=0.6))
        ax.text(109.5 + i * 24, 52, k, fontsize=FS - 1.5, color=INK, va="center")
    ax.text(104, 40, "Stack-up (from inside floor)", fontsize=FS + 1, fontweight="bold",
            color=INK, va="top")
    rows = [("Board underside", f"{m.BOARD_Z:.1f}"), ("Board top (pin side)", f"{ztop:.1f}"),
            ("Lid posts stop at", f"{ztop + m.POST_GAP:.1f}"),
            ("Sensor top", f"{m.SENSOR_TOP:.1f}"),
            ("Sensor blade stops at", f"{m.SENSOR_TOP + m.POST_GAP:.1f}"),
            ("Room above board for plugs", f"{m.H - ztop:.1f}"),
            ("Lid underside", f"{m.H:.1f}")]
    for i, (k, v) in enumerate(rows):
        y = 33 - i * 5.3
        ax.text(104, y, k, fontsize=FS, color=INK, va="top")
        ax.text(172, y, v, fontsize=FS, color=DIM, va="top", ha="right")
    save(fig, "drawing_assembly.png")


def iso_views(base, lid, board, sensor):
    n = (-1.0, 1.0, 0.85)
    for name, shapes, size in (
        ("view_assembled.png", [base, lid], (8, 6)),
        ("view_open.png", [base, board, sensor], (8, 6)),
        ("view_exploded.png", [base, board.translate((0, 0, 36)), sensor.translate((0, 0, 36)),
                               lid.translate((0, 0, 62))], (7, 9)),
        ("view_lid_print.png", [m.lid_print_orientation(lid)], (8, 6)),
    ):
        fig, ax = plt.subplots(figsize=size, dpi=220)
        ax.set_aspect("equal")
        ax.axis("off")
        fig.subplots_adjust(0, 0, 1, 1)
        _, b = draw_view(ax, shapes, n, lw=1.2)
        pad = 3
        ax.set_xlim(b[0] - pad, b[2] + pad)
        ax.set_ylim(b[1] - pad, b[3] + pad)
        save(fig, name)


# ───────────────────────── printability check ──────────────────────────────
def overhang_report(name, wp, limit_deg=46.0):
    """List faces overhanging more than limit_deg from vertical, off the bed."""
    v, tri = wp.val().tessellate(0.02, 0.1)
    p = np.array([q.toTuple() for q in v])
    t = np.array(tri)
    a, b, c = p[t[:, 0]], p[t[:, 1]], p[t[:, 2]]
    nrm = np.cross(b - a, c - a)
    area = np.linalg.norm(nrm, axis=1) / 2
    ok = area > 1e-9
    nz = np.zeros(len(t))
    nz[ok] = nrm[ok, 2] / (2 * area[ok])
    zc = (a[:, 2] + b[:, 2] + c[:, 2]) / 3
    z0 = p[:, 2].min()
    bad = (nz < -np.sin(np.radians(limit_deg))) & (zc > z0 + 0.05)
    print(f"\n{name}: bed z={z0:.2f}, footprint {np.ptp(p[:, 0]):.1f} x {np.ptp(p[:, 1]):.1f}, "
          f"height {np.ptp(p[:, 2]):.1f}")
    if not bad.any():
        print("  no downward faces steeper than 45 deg off the bed -> no supports")
        return
    for z in np.unique(np.round(zc[bad], 2)):
        sel = bad & (np.abs(zc - z) < 0.02)
        pts = np.vstack([a[sel], b[sel], c[sel]])
        dx, dy = np.ptp(pts[:, 0]), np.ptp(pts[:, 1])
        print(f"  flat overhang at z={z - z0:.2f}: {area[sel].sum():.1f} mm2, "
              f"extent {dx:.1f} x {dy:.1f} mm (bridge)")


def main():
    base, lid, board, sensor = m.make_base(), m.make_lid(), m.make_board(), m.make_sensor()
    overhang_report("BASE (floor down)", base)
    overhang_report("LID (outer face down)", m.lid_print_orientation(lid))
    sheet_base(base)
    sheet_lid(base, lid)
    sheet_assembly(base, lid, board, sensor)
    iso_views(base, lid, board, sensor)


if __name__ == "__main__":
    main()
