"""wingate_row.py: one JSON line for wingate.sh (Windows samples + render-count lines + UIA events)."""
import json
import os
import re
import sys

ph, arm, mode, sr, t0, t1, s0, s1, r0, r1, uia = sys.argv[1:12]


def parse(line):
    m = re.search(r"t=(\d+) (.*)", line or "")
    if not m:
        return None, {}
    return int(m.group(1)), {k: int(v) for k, v in (kv.split("=") for kv in m.group(2).split())}


row = {"phase": ph, "arm": arm, "mode": mode, "sr": sr}
if "dead" in (s0, s1) or not s0.strip() or not s1.strip():
    row["error"] = f"process gone: start={s0!r} end={s1!r}"
else:
    c0 = float(s0.split()[0])
    c1, ws, peak, priv = map(float, s1.split())
    wall = float(t1) - float(t0)
    ta, ca = parse(r0)
    tb, cb = parse(r1)
    rates = {}
    if ta is not None and tb is not None and tb > ta:
        rates = {k: round((cb.get(k, 0) - ca.get(k, 0)) / (tb - ta), 2) for k in cb}
    roots = {"main": "MainWindow", "notes": "DocumentsWindow", "meeting": "DocumentsWindow",
             "editor": "EditorWindow", "play": "EditorWindow"}
    row.update(wall_s=round(wall, 1), cpu_pct=round(100 * (c1 - c0) / wall, 2),
               fps=rates.get(roots.get(mode, "")), ws_mb=round(ws / 2**20, 1),
               peak_mb=round(peak / 2**20, 1), private_mb=round(priv / 2**20, 1), renders_per_s=rates)
    if sr == "on" and os.path.exists(uia):
        text = open(uia, encoding="utf-8-sig", errors="replace").read()
        events = dict(kv.split("=") for kv in text.split() if "=" in kv)
        total = int(events.get("total", 0))
        row["uia_structure_events_per_s"] = round(total / wall, 2)
        row["uia_events"] = {k: v for k, v in events.items() if k not in ("windows", "seconds")}
print(json.dumps(row))
