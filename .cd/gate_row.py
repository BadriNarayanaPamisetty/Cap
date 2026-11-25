"""gate_row.py: one JSON line for gate.sh from its raw samples (render-count lines included)."""
import json
import re
import sys

(ph, arm, mode, sr, t0, t1, c0, c1, hz, rss, hwm, add, rem, sig, calls, r0, r1) = sys.argv[1:18]


def parse(line):
    m = re.search(r"t=(\d+) (.*)", line or "")
    if not m:
        return None, {}
    return int(m.group(1)), {k: int(v) for k, v in (kv.split("=") for kv in m.group(2).split())}


wall = float(t1) - float(t0)
ta, ca = parse(r0)
tb, cb = parse(r1)
rates = {}
if ta is not None and tb is not None and tb > ta:
    rates = {k: round((cb.get(k, 0) - ca.get(k, 0)) / (tb - ta), 2) for k in cb}
roots = {"main": "MainWindow", "notes": "DocumentsWindow", "meeting": "DocumentsWindow",
         "editor": "EditorWindow", "play": "EditorWindow"}
print(json.dumps({
    "phase": ph, "arm": arm, "mode": mode, "sr": sr, "wall_s": round(wall, 1),
    "cpu_pct": round(100 * (float(c1) - float(c0)) / float(hz) / wall, 2),
    "fps": rates.get(roots.get(mode, ""), None),
    "rss_mb": round(int(rss or 0) / 1024, 1), "peak_mb": round(int(hwm or 0) / 1024, 1),
    "children_add_per_s": round(int(add) / wall, 2), "children_remove_per_s": round(int(rem) / wall, 2),
    "signals_per_s": round(int(sig) / wall, 2), "calls_per_s": round(int(calls) / wall, 2),
    "renders_per_s": rates,
}))
