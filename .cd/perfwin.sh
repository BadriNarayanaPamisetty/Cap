#!/usr/bin/env bash
# perfwin.sh <base exe> <head exe> <out>: perf.sh for Windows (Git Bash), launched the way winwalk.sh
# launches (proven to open the notes window). The real app, affinity 0x3 (2 CPUs), scratch profile,
# notes window open; idle (40 seeded notes, 120 s) and a recorded meeting (cloud engine against
# stub_server.py, the fixture looping on the VB-Audio cable, 600 s); each with no screen reader and
# with Narrator. Sampled by Windows PID (CPU seconds, working set, peak, private bytes). Logs kept.
set -u
BASE=$1; HEAD=$2; OUT=$3
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
W_HERE=$(cygpath -w "$HERE")
CI=$ROOT/scripts/ci/meetings
FIX=$ROOT/apps/desktop-gpui/tests/fixtures/meetings
IDLE_S=${CD_IDLE_S:-120}; MEET_S=${CD_MEET_S:-600}; SETTLE=30
mkdir -p "$OUT/logs"
ps1() { powershell -NoProfile -ExecutionPolicy Bypass -Command "$1"; }
sample() { # <winpid> -> "cpu_s ws_bytes peak_bytes private_bytes" or "dead"
  ps1 "\$p = Get-Process -Id $1 -ErrorAction SilentlyContinue; if (\$p) { '{0} {1} {2} {3}' -f \$p.TotalProcessorTime.TotalSeconds, \$p.WorkingSet64, \$p.PeakWorkingSet64, \$p.PrivateMemorySize64 } else { 'dead' }" | tr -d '\r'
}
wait_line() { local i=0; while [ $i -lt $(( $3 * 4 )) ]; do cat $1 2>/dev/null | grep -qaE "$2" && return 0; sleep 0.25; i=$((i + 1)); done; return 1; }

ffmpeg -v error -y -i "$FIX/you.opus" -ac 2 -ar 48000 "$OUT/mic.wav"
ps1 "Start-Process -WindowStyle Hidden powershell -ArgumentList '-NoProfile','-Command','\$s = New-Object System.Media.SoundPlayer ''$(cygpath -w "$OUT/mic.wav")''; while (\$true) { \$s.PlaySync() }'"
python "$CI/stub_server.py" 8899 "$OUT/stub.jsonl" > /dev/null 2>&1 &
STUB=$!

run_one() { # <arm> <exe> <mode> <sr>
  local ARM=$1 APP=$2 MODE=$3 SR=$4 D LOG P WPID WIN extra=()
  D=$(mktemp -d); LOG="$OUT/logs/$ARM-$MODE-$SR.out"
  mkdir -p "$D/meetings" "$D/logs" "$D/rec"
  printf '%s' '{"enabled": true, "setupCompleted": true, "notifications": {"scheduled": false, "detected": false}, "transcription": {"engine": "cloud", "live": true}}' > "$D/meetings/settings.json"
  echo "{\"general_settings\":{\"hasCompletedOnboarding\":true,\"hasCompletedStartup\":true,\"enableNotifications\":false,\"enableTelemetry\":false,\"recordingCountdown\":0,\"serverUrl\":\"http://127.0.0.1:8899\"},\"auth\":{\"secret\":{\"api_key\":\"ci-test-key\"},\"user_id\":\"citestuser0001\",\"plan\":{\"upgraded\":true,\"manual\":false,\"last_checked\":$(date +%s)},\"organizations\":[]}}" > "$D/store"
  if [ "$MODE" = idle ]; then extra=(CAP_GPUI_DOCS_SEED=40 CAP_GPUI_DOCS_OPEN=1); WIN=$IDLE_S
  else extra=(CAP_GPUI_AUTO_MEETING=$((MEET_S + SETTLE + 60)) CAP_GPUI_DOCS_OPEN=live); WIN=$MEET_S; fi
  env CAP_GPUI_APP_DATA_DIR="$(cygpath -w "$D")" CAP_GPUI_RECORDINGS_DIR="$(cygpath -w "$D/rec")" \
    CAP_GPUI_LOG_DIR="$(cygpath -w "$D/logs")" CAP_GPUI_TAURI_STORE="$(cygpath -w "$D/store")" \
    CAP_GPUI_NO_TRAY=1 RUST_LOG=warn,cap_gpui=info "${extra[@]}" "$APP" < /dev/null > "$LOG" 2>&1 &
  P=$!
  sleep 1
  WPID=$(cat /proc/$P/winpid 2>/dev/null)
  ps1 "(Get-Process -Id $WPID).ProcessorAffinity = 3" > /dev/null 2>&1
  local pattern="DOCS READY"; [ "$MODE" = meeting ] && pattern="CAP_GPUI_AUTO_MEETING: recording"
  wait_line "$LOG $D/logs/*" "$pattern" 120; local ready=$?
  sleep $SETTLE
  local s0 s1 t0 t1 nodes=0
  t0=$(date +%s.%N); s0=$(sample $WPID)
  sleep "$WIN"
  t1=$(date +%s.%N); s1=$(sample $WPID)
  if [ "$SR" = on ]; then
    powershell -NoProfile -ExecutionPolicy Bypass -File "$W_HERE\\uia.ps1" tree "$WPID" "$(cygpath -w "$OUT/$ARM-$MODE-tree.txt")" > /dev/null 2>&1
    nodes=$(grep -ao 'nodes=[0-9]*' "$OUT/$ARM-$MODE-tree.txt" | tail -1 | cut -d= -f2)
  fi
  taskkill //F //PID "$WPID" > /dev/null 2>&1; kill $P 2>/dev/null; wait $P 2>/dev/null
  cp "$D"/logs/* "$OUT/logs/" 2>/dev/null; for f in "$D"/logs/*; do [ -f "$f" ] && mv "$OUT/logs/$(basename "$f")" "$OUT/logs/$ARM-$MODE-$SR-$(basename "$f")"; done
  python - "$ARM" "$MODE" "$SR" "$ready" "$t0" "$t1" "$s0" "$s1" "${nodes:-0}" >> "$OUT/perf.jsonl" << 'PY'
import json, sys
arm, mode, sr, ready, t0, t1, s0, s1, nodes = sys.argv[1:]
row = {"arm": arm, "mode": mode, "sr": sr, "ready": ready == "0", "a11y_nodes": int(nodes or 0)}
if "dead" in (s0, s1) or not s0 or not s1:
    row["error"] = f"process gone: start={s0!r} end={s1!r}"
else:
    c0, *_ = map(float, s0.split()); c1, ws, peak, priv = map(float, s1.split())
    wall = float(t1) - float(t0)
    row.update(wall_s=round(wall, 1), cpu_s=round(c1 - c0, 2), cpu_pct=round(100 * (c1 - c0) / wall, 2),
               ws_mb=round(ws / 2**20, 1), peak_mb=round(peak / 2**20, 1), private_mb=round(priv / 2**20, 1))
print(json.dumps(row))
PY
  tail -1 "$OUT/perf.jsonl"
  rm -rf "$D"
}

for SR in off on; do
  if [ "$SR" = on ]; then
    ps1 "Start-Process \"\$env:WINDIR\\System32\\Narrator.exe\""; sleep 10
    ps1 "if (Get-Process Narrator -ErrorAction SilentlyContinue) { 'narrator running' } else { 'narrator did not start' }"
  fi
  for MODE in idle meeting; do
    run_one base "$BASE" $MODE $SR
    run_one head "$HEAD" $MODE $SR
  done
done
ps1 "Stop-Process -Name Narrator -Force -ErrorAction SilentlyContinue"
kill $STUB 2>/dev/null
cat "$OUT/perf.jsonl"
