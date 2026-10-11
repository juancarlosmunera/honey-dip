#!/usr/bin/env python3
"""charts-activity.py: render the two PNG charts for the honeynet activity report.

Input is the aggregate file produced during analysis (no IPs in it, counts only):
    samples/report-work/chartdata.json
Output (beside the report's index.md):
    reports/honeynet-activity-2026-10/services-unique-ips.png
    reports/honeynet-activity-2026-10/ssh-sessions-by-day.png

Usage: python3 reports/tools/charts-activity.py [chartdata.json] [outdir]
"""
import json
import os
import sys

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
from matplotlib.patches import PathPatch, Rectangle  # noqa: E402
from matplotlib.path import Path  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
OUT = sys.argv[2] if len(sys.argv) > 2 else os.path.join(REPO, "reports/honeynet-activity-2026-10")
# chartdata.json (counts only, no IPs) lives in the report bundle so charts rebuild
# from a clean checkout; the gitignored analysis work-dir copy is the fallback.
if len(sys.argv) > 1:
    SRC = sys.argv[1]
elif os.path.exists(os.path.join(OUT, "chartdata.json")):
    SRC = os.path.join(OUT, "chartdata.json")
else:
    SRC = os.path.join(REPO, "samples/report-work/chartdata.json")

# Light-surface tokens (validated: accent vs de-emphasis gray passes CVD + normal-vision separation)
SURFACE, INK, INK2, MUTED, GRID, BASE = "#fcfcfb", "#0b0b0b", "#52514e", "#898781", "#e1e0d9", "#c3c2b7"
ACCENT, DEEMPH = "#2a78d6", "#a8a79f"
plt.rcParams.update({"font.family": "Liberation Sans", "font.size": 11, "text.color": INK,
                     "axes.edgecolor": BASE, "axes.labelcolor": INK2, "xtick.color": MUTED, "ytick.color": INK2,
                     "figure.facecolor": SURFACE, "axes.facecolor": SURFACE, "savefig.facecolor": SURFACE})
DPI = 200

# Exposure windows (UTC) from the deployment log; "short" = sensor01's default profile, 2 Oct ~08:57-20:24
SHORT = {"Any other TCP port (Honeytrap)", "Telnet (23)", "RDP (3389)", "Redis (6379)", "SIP/VoIP (5060)", "MSSQL (1433)",
         "MySQL (3306)", "SMTP (25/587)", "Dionaea HTTP (81)", "Kamstrup meter (1025)", "MS-RPC (135)",
         "IEC 60870-5-104 (2404)", "MongoDB (27017)", "PPTP (1723)", "Tank gauge ATG (10001)", "MQTT (1883)",
         "IPP printing (631)", "DICOM (11112)", "Printer (9100)", "IPMI (623/udp)", "SOCKS5 (1080)"}
# HTTP(S)/ASA/ADB had a short sensor01 window too, but their bulk came from sensor02 (6.5-8 days)


SCALE = DPI / 100  # PNGs are rendered at 2x; a "4 px" radius at 1x is 8 device px here


def _px_to_data(ax, px):
    """Data-unit length of `px` device pixels along x and along y (limits must already be set)."""
    inv = ax.transData.inverted()
    (x0, y0), (x1, y1) = inv.transform((0, 0)), inv.transform((px, px))
    return abs(x1 - x0), abs(y1 - y0)


K = 0.5523  # cubic-Bezier quarter-circle constant


def _end_rounded_path(x0, y0, x1, y1, rx, ry, end):
    """One closed path: rectangle (x0,y0)-(x1,y1) with only the data-end corners rounded."""
    M, L, C = Path.MOVETO, Path.LINETO, Path.CURVE4
    if end == "right":
        rx, ry = min(rx, (x1 - x0) / 2), min(ry, (y1 - y0) / 2)
        v = [(x0, y0), (x1 - rx, y0), (x1 - rx + K * rx, y0), (x1, y0 + ry - K * ry), (x1, y0 + ry),
             (x1, y1 - ry), (x1, y1 - ry + K * ry), (x1 - rx + K * rx, y1), (x1 - rx, y1), (x0, y1), (x0, y0)]
    else:  # top
        rx, ry = min(rx, (x1 - x0) / 2), min(ry, (y1 - y0) / 2)
        v = [(x0, y0), (x1, y0), (x1, y1 - ry), (x1, y1 - ry + K * ry), (x1 - rx + K * rx, y1), (x1 - rx, y1),
             (x0 + rx, y1), (x0 + rx - K * rx, y1), (x0, y1 - ry + K * ry), (x0, y1 - ry), (x0, y0)]
    codes = [M, L, C, C, C, L, C, C, C, L, L]
    return Path(v, codes)


def hbar_rounded(ax, y, width, height, color, r=4):
    """Horizontal bar 0..width: 4 px rounded data-end, square at the baseline."""
    if width <= 0:
        return
    rx, ry = _px_to_data(ax, r * SCALE)
    ax.add_patch(PathPatch(_end_rounded_path(0, y - height / 2, width, y + height / 2, rx, ry, "right"),
                           facecolor=color, linewidth=0))


def vbar_segment(ax, x, bottom, height, width, color, round_top, r=4):
    """Column segment; only the top (data-end) segment of a stack gets the rounded end."""
    if height <= 0:
        return
    if not round_top:
        ax.add_patch(Rectangle((x - width / 2, bottom), width, height, linewidth=0, facecolor=color))
        return
    rx, ry = _px_to_data(ax, r * SCALE)
    ax.add_patch(PathPatch(_end_rounded_path(x - width / 2, bottom, x + width / 2, bottom + height, rx, ry, "top"),
                           facecolor=color, linewidth=0))


def kfmt(v, _):
    return f"{v / 1000:g}K" if v >= 1000 else f"{v:.0f}"


def chart_services(data):
    fams = [f for f in data["families"] if f[1] >= 5][:20]
    fams = list(reversed(fams))
    n = len(fams)
    fig, ax = plt.subplots(figsize=(8.6, 0.33 * n + 1.9), dpi=DPI)
    fig.subplots_adjust(left=0.36, right=0.93, top=1 - 1.05 / (0.33 * n + 1.9), bottom=0.55 / (0.33 * n + 1.9))
    vmax = max(f[1] for f in fams)
    ax.set_xlim(0, vmax * 1.12)
    ax.set_ylim(-0.6, n - 0.4)
    for i, (name, ips, _ev) in enumerate(fams):
        hbar_rounded(ax, i, ips, 0.5, DEEMPH if name in SHORT else ACCENT)
        ax.text(ips + vmax * 0.012, i, f"{ips:,}", va="center", ha="left", fontsize=9.5, color=INK2)
    ax.set_yticks(range(n))
    ax.set_yticklabels([f[0] for f in fams], fontsize=9.5)
    ax.tick_params(axis="y", length=0)
    ax.tick_params(axis="x", colors=MUTED, labelsize=9)
    ax.xaxis.set_major_formatter(matplotlib.ticker.FuncFormatter(kfmt))
    ax.grid(axis="x", color=GRID, linewidth=0.8)
    ax.set_axisbelow(True)
    for side in ("top", "right", "left"):
        ax.spines[side].set_visible(False)
    ax.spines["bottom"].set_color(BASE)
    fig.text(0.02, 1 - 0.32 / (0.33 * n + 1.9), "Unique attacker IPs per exposed service", fontsize=14, fontweight="bold", color=INK)
    fig.text(0.02, 1 - 0.62 / (0.33 * n + 1.9),
             "honey-dip T-Pot honeynet, 2-10 Oct 2026 (UTC); own/admin traffic excluded; services with 5+ source IPs",
             fontsize=9.5, color=INK2)
    # legend (two series) - swatches beside text, text in ink tokens
    lx, ly = 0.36, 1 - 0.88 / (0.33 * n + 1.9)
    for j, (col, lab) in enumerate([(ACCENT, "Open 6.5-8 days"), (DEEMPH, "Open ~11.5 h on 2 Oct only (sensor01 default profile)")]):
        x = lx + j * 0.2
        fig.patches.append(Rectangle((x, ly - 0.004), 0.014, 0.012, transform=fig.transFigure, facecolor=col, linewidth=0))
        fig.text(x + 0.019, ly - 0.004, lab, fontsize=9, color=INK2, va="bottom")
    fig.savefig(os.path.join(OUT, "services-unique-ips.png"))
    plt.close(fig)


def chart_ssh(data):
    days = sorted({d for d, _, _ in data["ssh_day"]})
    farm = {d: n for d, k, n in data["ssh_day"] if k == "farm"}
    other = {d: n for d, k, n in data["ssh_day"] if k == "other"}
    fig, ax = plt.subplots(figsize=(8.6, 4.4), dpi=DPI)
    fig.subplots_adjust(left=0.09, right=0.98, top=0.78, bottom=0.15)
    x = list(range(len(days)))
    w = 0.26  # ~24 px at 1x: columns never fill the slot
    tops = [farm.get(d, 0) + other.get(d, 0) for d in days]
    ax.set_xlim(-0.6, len(days) - 0.4)
    ax.set_ylim(0, max(tops) * 1.12)
    gap_y = _px_to_data(ax, 2 * SCALE)[1]  # 2 px surface gap between stacked segments
    for i, d in enumerate(days):
        f, o = farm.get(d, 0), other.get(d, 0)
        vbar_segment(ax, i, 0, f, w, ACCENT, round_top=(o == 0))
        vbar_segment(ax, i, f + (gap_y if f else 0), o - (gap_y if f else 0), w, DEEMPH, round_top=True)
        ax.text(i, f + o + max(tops) * 0.015, f"{f + o:,}", ha="center", va="bottom", fontsize=9, color=INK2)
    ax.set_xticks(x)
    lab = []
    for i, d in enumerate(days):
        t = f"{int(d[8:10])} Oct"
        if i in (0, len(days) - 1):
            t += "\n(partial)"
        lab.append(t)
    ax.set_xticklabels(lab, fontsize=9.5, color=INK2)
    ax.tick_params(axis="x", length=0)
    ax.tick_params(axis="y", colors=MUTED, labelsize=9)
    ax.yaxis.set_major_formatter(matplotlib.ticker.FuncFormatter(kfmt))
    ax.grid(axis="y", color=GRID, linewidth=0.8)
    ax.set_axisbelow(True)
    for side in ("top", "right", "left"):
        ax.spines[side].set_visible(False)
    ax.spines["bottom"].set_color(BASE)
    tf = sum(farm.values())
    tt = tf + sum(other.values())
    fig.text(0.02, 0.93, "SSH sessions per day: one brute-force farm vs. everyone else", fontsize=14, fontweight="bold")
    fig.text(0.02, 0.875, f"AS198364 (77 IPs in two /24s) opened {tf:,} of {tt:,} Cowrie sessions ({tf / tt:.0%}); "
             "sensor01 + sensor02, UTC days", fontsize=9.5, color=INK2)
    ssh_ips = next(f[1] for f in data["families"] if f[0] == "SSH (22)")
    others = ssh_ips - data["farm_ips"]
    for j, (col, labl) in enumerate([(ACCENT, "AS198364 brute-force farm"), (DEEMPH, f"All other sources ({others:,} IPs)")]):
        xx = 0.09 + j * 0.3
        fig.patches.append(Rectangle((xx, 0.815), 0.014, 0.025, transform=fig.transFigure, facecolor=col, linewidth=0))
        fig.text(xx + 0.019, 0.815, labl, fontsize=9, color=INK2, va="bottom")
    fig.savefig(os.path.join(OUT, "ssh-sessions-by-day.png"))
    plt.close(fig)


if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    with open(SRC) as fh:
        d = json.load(fh)
    chart_services(d)
    chart_ssh(d)
    print("charts written to", OUT)
