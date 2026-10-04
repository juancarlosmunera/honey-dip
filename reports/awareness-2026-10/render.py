import json, datetime as dt
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import matplotlib.dates as mdates
from matplotlib.patches import FancyBboxPatch

d = json.load(open("data.json"))
BG, PANEL, FG, MUTED, GRID = "#0B1320", "#121C2E", "#E6EDF3", "#8B98A9", "#1F2A3D"
PAL = ["#2DD4BF", "#F59E0B", "#60A5FA", "#F87171", "#A78BFA", "#A3E635", "#94A3B8"]
plt.rcParams.update({"font.family": "Liberation Sans", "text.color": FG, "axes.labelcolor": FG,
                     "xtick.color": MUTED, "ytick.color": FG, "axes.edgecolor": GRID,
                     "figure.facecolor": BG, "axes.facecolor": BG, "savefig.facecolor": BG})
FOOT = "CybersecPros Honeynet Lab  ·  Cybersecurity Awareness Month 2026  ·  Oct 2–4, 2026 (first 58 hours)"
NAMES = {"Dionaea": "SMB / FTP malware traps", "Cowrie": "SSH & Telnet", "Honeytrap": "Any-port catch-all",
         "RDPHoneypot": "Remote Desktop (RDP)", "Redishoneypot": "Redis database", "Sentrypeer": "VoIP / SIP",
         "Ciscoasa": "Cisco ASA firewall", "Tanner": "Web application", "Adbhoney": "Android Debug Bridge",
         "ConPot": "Industrial control (PLC)", "H0neytr4p": "Vendor CVE traps", "CitrixHoneypot": "Citrix gateway",
         "Mailoney": "Email (SMTP)", "Miniprint": "Network printer", "Honeyaml": "API server",
         "Dicompot": "Medical imaging (DICOM)", "Ipphoney": "Internet printing (IPP)", "Wordpot": "WordPress",
         "Heralding": "Credential catcher"}

def frame(title, sub):
    fig = plt.figure(figsize=(16, 9), dpi=100)
    fig.text(0.05, 0.895, title, fontsize=34, fontweight="bold", color=FG, va="bottom")
    fig.text(0.05, 0.85, sub, fontsize=17, color=MUTED, va="bottom")
    fig.text(0.05, 0.03, FOOT, fontsize=12, color=MUTED)
    fig.text(0.95, 0.03, "No attacker or sensor IP addresses shown", fontsize=12, color=MUTED, ha="right")
    return fig

def hbar(ax, labels, vals, color, fmt="{:,}"):
    y = range(len(labels))[::-1]
    ax.barh(list(y), vals, color=color, height=0.68)
    ax.set_yticks(list(y)); ax.set_yticklabels(labels, fontsize=16)
    ax.tick_params(axis="y", length=0); ax.set_xticks([])
    for s in ax.spines.values(): s.set_visible(False)
    m = max(vals) if vals else 1
    for yi, v in zip(y, vals):
        ax.text(v + m * 0.01, yi, fmt.format(v), va="center", fontsize=15, color=FG)
    ax.set_xlim(0, m * 1.15)

def save(fig, name):
    fig.savefig(f"out/{name}.png"); plt.close(fig); print("wrote", name)

import os; os.makedirs("out", exist_ok=True)

# 01 overview tiles
fig = frame("58 hours on the open internet", "Three decoy servers, no announcement, no links — just public IP addresses")
tiles = [(f"{d['total']:,}", "attack events logged"), (f"{d['unique_sources']:,}", "unique source IPs (incl. research scanners)"),
         (f"{d['countries_total']}", "countries of origin"), (f"{d['logins']:,}", "password guesses (SSH/Telnet)"),
         (f"{sum(c for _, c in d['ics'])}", "probes of a fake industrial PLC"), (f"{d['commands_total']}", "commands typed by intruders")]
for i, (big, small) in enumerate(tiles):
    cx, cy = 0.05 + (i % 3) * 0.305, 0.48 - (i // 3) * 0.34
    fig.patches.append(FancyBboxPatch((cx, cy), 0.285, 0.29, boxstyle="round,pad=0,rounding_size=0.015",
                                      transform=fig.transFigure, facecolor=PANEL, edgecolor=GRID))
    fig.text(cx + 0.02, cy + 0.14, big, fontsize=54, fontweight="bold", color=PAL[i % len(PAL)])
    fig.text(cx + 0.02, cy + 0.06, small, fontsize=19, color=FG)
save(fig, "01-overview")

# 02 timeline
tl = [b for b in d["timeline"] if b[0] < "2026-10-04T18:00"]; tot = {}
for _, _, by in tl:
    for k, v in by.items(): tot[k] = tot.get(k, 0) + v
top = [k for k, _ in sorted(tot.items(), key=lambda x: -x[1])[:5]]
x = [dt.datetime.fromisoformat(t.replace("Z", "+00:00")) for t, _, _ in tl]
series = [[by.get(k, 0) for _, _, by in tl] for k in top]
other = [n - sum(by.get(k, 0) for k in top) for _, n, by in tl]
fig = frame("Attacks come in waves", "Honeypot events per hour, by service targeted (UTC) — automated campaigns spike into the thousands")
ax = fig.add_axes([0.07, 0.13, 0.9, 0.68])
ax.stackplot(x, *series, other, labels=[NAMES.get(k, k) for k in top] + ["Everything else"], colors=PAL[:len(top)] + [PAL[-1]], alpha=0.92)
ax.xaxis.set_major_formatter(mdates.DateFormatter("%b %d\n%H:%M")); ax.tick_params(labelsize=13)
ax.yaxis.set_major_formatter(matplotlib.ticker.FuncFormatter(lambda v, _: f"{int(v):,}"))
ax.tick_params(axis="y", colors=MUTED); ax.grid(axis="y", color=GRID); ax.set_axisbelow(True)
for s in ("top", "right"): ax.spines[s].set_visible(False)
ax.legend(loc="upper left", fontsize=14, frameon=False, ncol=3, labelcolor=FG)
save(fig, "02-timeline")

# 03 services
types = [(NAMES.get(k, k), v) for k, v in d["types"] if k in NAMES][:12]
fig = frame("What attackers knock on", "Honeypot events by service — file sharing and remote login lead")
ax = fig.add_axes([0.3, 0.1, 0.65, 0.73]); hbar(ax, [t for t, _ in types], [v for _, v in types], PAL[0])
save(fig, "03-services")

# 04 countries
c = d["countries"][:10]
fig = frame("Where the traffic came from", f"Top 10 of {d['countries_total']} countries — the location of the attacking machine, often a hijacked server, not the attacker")
ax = fig.add_axes([0.25, 0.1, 0.7, 0.73]); hbar(ax, [k for k, _ in c], [v for _, v in c], PAL[2])
save(fig, "04-countries")

# 05 credentials
fig = frame("The passwords bots try first", f"{d['logins']:,} login attempts on fake SSH/Telnet servers — {d['login_success']} 'succeeded' into a decoy shell")
ax = fig.add_axes([0.13, 0.1, 0.33, 0.68]); u = d["usernames"][:12]
hbar(ax, [k for k, _ in u], [v for _, v in u], PAL[1]); ax.set_title("Top usernames", fontsize=20, color=FG, loc="left", pad=12)
ax = fig.add_axes([0.62, 0.1, 0.33, 0.68]); p = d["passwords"][:12]
hbar(ax, [k if k else "(blank)" for k, _ in p], [v for _, v in p], PAL[3]); ax.set_title("Top passwords", fontsize=20, color=FG, loc="left", pad=12)
save(fig, "05-credentials")

# 06 time to first attack
fig = frame("How fast you get found", "Time from a service going online to its first hostile connection")
cards = [("2 sec", "New York", "SSH login attempt — the address was\nalready being scanned before the\nservices finished starting"),
         ("24 min", "San Francisco", "First probe of a fake Citrix gateway\n(HTTPS only — no SSH exposed)"),
         ("32 min", "Frankfurt", "First SSH password guess after\nport 22 was opened")]
for i, (big, where, desc) in enumerate(cards):
    cx = 0.05 + i * 0.305
    fig.patches.append(FancyBboxPatch((cx, 0.27), 0.285, 0.5, boxstyle="round,pad=0,rounding_size=0.015",
                                      transform=fig.transFigure, facecolor=PANEL, edgecolor=GRID))
    fig.text(cx + 0.02, 0.60, big, fontsize=72, fontweight="bold", color=PAL[[3, 1, 0][i]])
    fig.text(cx + 0.02, 0.52, where, fontsize=24, fontweight="bold", color=FG)
    fig.text(cx + 0.02, 0.47, desc, fontsize=17, color=MUTED, linespacing=1.5, va="top")
save(fig, "06-time-to-first-attack")

# 07 ICS
ics_names = {"snmp": "SNMP (device inventory)", "s7comm": "Siemens S7 (PLC control)", "IEC104": "IEC 60870-5-104 (power grid)",
             "kamstrup_protocol": "Kamstrup (smart meters)", "kamstrup_management_protocol": "Kamstrup (smart meters)",
             "guardian_ast": "Guardian AST (fuel tank gauges)", "ipmi": "IPMI (server management)"}
agg = {}
for k, v in d["ics"]: agg[ics_names.get(k, k)] = agg.get(ics_names.get(k, k), 0) + v
ics = sorted(agg.items(), key=lambda x: -x[1])
fig = frame("Industrial systems are a target", "Probes of decoy PLCs, grid controllers, meters and fuel-tank gauges")
ax = fig.add_axes([0.33, 0.1, 0.62, 0.73]); hbar(ax, [k for k, _ in ics], [v for _, v in ics], PAL[1])
save(fig, "07-industrial")

# 08 web
w = sorted([x for x in d["web_categories"] if x[1] > 0], key=lambda x: -x[1])
fig = frame("What web scanners hunt for", "Leaked secrets beat every exploit — and AI agent endpoints are already on the list")
ax = fig.add_axes([0.36, 0.1, 0.59, 0.73]); hbar(ax, [k for k, _ in w], [v for _, v in w], PAL[4])
save(fig, "08-web")

# 09 playbook
st = d["command_stages"]
fig = frame("What intruders do once inside", f"{d['commands_total']} commands across {d['command_sessions']} sessions in a decoy shell, grouped by intent")
ax = fig.add_axes([0.3, 0.1, 0.65, 0.73]); hbar(ax, [k for k, _ in st], [v for _, v in st], PAL[0])
save(fig, "09-intruder-playbook")
