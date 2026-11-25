#!/usr/bin/env bash
# perfbis.sh <out> <arm=bin>...: which commit costs CPU with Orca during a meeting? For each arm, the
# perf.sh meeting run (2 CPUs, notes window on the live note, cloud stub, mic fixture) with Orca on,
# 180 s measured after a 30 s settle, plus per-thread CPU (top -H) at 90 s. Arms run in order, then
# again in reverse, so drift shows. JSON lines in <out>/bis.jsonl.
set -u
OUT=$1; shift
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
CI=$ROOT/scripts/ci/meetings
FIX=$ROOT/apps/desktop-gpui/tests/fixtures/meetings
WIN=${CD_WIN_S:-180}; SETTLE=30
mkdir -p "$OUT"
HZ=$(getconf CLK_TCK)
pulse_dir=$(mktemp -d)
pulseaudio -n --daemonize=yes --exit-idle-time=-1 \
  -L "module-native-protocol-unix socket=$pulse_dir/native auth-anonymous=1" \
  -L "module-null-sink sink_name=room sink_properties=device.description=Room" \
  -L "module-null-sink sink_name=micsink sink_properties=device.description=MicFeed" \
  -L "module-remap-source master=micsink.monitor source_name=mic source_properties=device.description=Mic"
export PULSE_SERVER=unix:$pulse_dir/native
for _ in $(seq 40); do pactl info > /dev/null 2>&1 && break; sleep 0.25; done
pactl set-default-sink room; pactl set-default-source mic
ffmpeg -v error -y -i "$FIX/you.opus" -f f32le -ac 1 -ar 48000 "$OUT/mic.f32"
( while true; do pacat --playback --device=micsink --raw --format=float32le --rate=48000 --channels=1 < "$OUT/mic.f32"; done ) &
MIC=$!
python3 "$CI/stub_server.py" 8899 "$OUT/stub.jsonl" > /dev/null 2>&1 &
STUB=$!
gdbus call --session --dest org.a11y.Bus --object-path /org/a11y/bus --method org.freedesktop.DBus.Properties.Set \
  org.a11y.Status ScreenReaderEnabled "<true>" > /dev/null 2>&1
start_orca() { orca --replace >> "$OUT/orca.log" 2>&1 & ORCA=$!; sleep 8; }
stop_orca() { kill $ORCA 2>/dev/null; sleep 1; pkill -f "orca --replace" 2>/dev/null; sleep 2; }
[ -z "${CD_FRESH_ORCA:-}" ] && start_orca

env_snapshot() { # what the long-lived session holds: registry events, bus names, busiest processes
  local A; A=$(gdbus call --session --dest org.a11y.Bus --object-path /org/a11y/bus --method org.a11y.Bus.GetAddress 2>/dev/null | sed "s/^('//; s/',)$//")
  {
    echo "== $1 $(date +%T)"
    echo "registered events: $(gdbus call --address "$A" --dest org.a11y.atspi.Registry --object-path /org/a11y/atspi/registry --method org.a11y.atspi.Registry.GetRegisteredEvents 2>/dev/null | grep -o "'" | wc -l | awk '{print $1/2}')"
    echo "a11y bus names: $(gdbus call --address "$A" --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus --method org.freedesktop.DBus.ListNames 2>/dev/null | tr ',' '\n' | wc -l)"
    echo "cap-gpui processes: $(pgrep -c -f cap-gpui)"
    ps -eo pcpu,rss,comm --sort=-pcpu | head -8
  } >> "$OUT/env.txt"
}
ticks() { awk '{print $14 + $15}' "/proc/$1/stat" 2>/dev/null || echo 0; }
wait_line() { local i=0; while [ $i -lt $(( $3 * 4 )) ]; do grep -qaE "$2" "$1" 2>/dev/null && return 0; sleep 0.25; i=$((i + 1)); done; return 1; }
run_one() { # <arm> <bin> <pass>
  local ARM=$1 BIN=$2 PASS=$3 D P LOG
  D=$(mktemp -d); LOG="$OUT/$ARM-$PASS.log"
  mkdir -p "$D/meetings" "$D/home" "$D/rec"
  printf '%s' '{"enabled": true, "setupCompleted": true, "notifications": {"scheduled": false, "detected": false}, "transcription": {"engine": "cloud", "live": true}}' > "$D/meetings/settings.json"
  echo "{\"general_settings\":{\"hasCompletedOnboarding\":true,\"hasCompletedStartup\":true,\"enableNotifications\":false,\"enableTelemetry\":false,\"recordingCountdown\":0,\"serverUrl\":\"http://127.0.0.1:8899\"},\"auth\":{\"secret\":{\"api_key\":\"ci-test-key\"},\"user_id\":\"citestuser0001\",\"plan\":{\"upgraded\":true,\"manual\":false,\"last_checked\":$(date +%s)},\"organizations\":[]}}" > "$D/store"
  [ -n "${CD_FRESH_ORCA:-}" ] && start_orca
  env_snapshot "$ARM-$PASS-before"
  local o0; o0=$(ticks $ORCA)
  env HOME="$D/home" CAP_GPUI_APP_DATA_DIR="$D" CAP_GPUI_RECORDINGS_DIR="$D/rec" CAP_GPUI_NO_TRAY=1 \
    CAP_GPUI_RENDER_COUNTS=1 RUST_LOG=warn,cap_gpui=info CAP_GPUI_AUTO_MEETING=$((WIN + SETTLE + 60)) CAP_GPUI_DOCS_OPEN=live \
    taskset -c 0,1 "$BIN" < /dev/null > "$LOG" 2>&1 &
  P=$!
  wait_line "$LOG" "CAP_GPUI_AUTO_MEETING: recording" 120; local ready=$?
  sleep $SETTLE
  local t0 c0 t1 c1 r0 r1 sd0 sd1 SD MON A11Y
  SD=$(pgrep -n speech-dispatch || echo 0); sd0=$(ticks $SD)
  A11Y=$(gdbus call --session --dest org.a11y.Bus --object-path /org/a11y/bus --method org.a11y.Bus.GetAddress 2>/dev/null | sed "s/^('//; s/',)$//")
  dbus-monitor --address "$A11Y" > "$OUT/$ARM-$PASS-dbus.txt" 2>/dev/null &
  MON=$!
  r0=$(grep -a "RENDER COUNTS" "$LOG" | tail -1)
  t0=$(date +%s.%N); c0=$(ticks $P)
  sleep $((WIN / 2))
  top -H -b -n 2 -d 5 -p $P | awk '/^top -/{n++} n==2' | head -25 > "$OUT/$ARM-$PASS-threads.txt"
  sleep $((WIN / 2 - 10))
  t1=$(date +%s.%N); c1=$(ticks $P)
  r1=$(grep -a "RENDER COUNTS" "$LOG" | tail -1)
  kill $MON 2>/dev/null; sd1=$(ticks $SD)
  local calls signals
  calls=$(grep -c "^method call" "$OUT/$ARM-$PASS-dbus.txt"); signals=$(grep -c "^signal" "$OUT/$ARM-$PASS-dbus.txt")
  grep -aoE "member=[A-Za-z]+" "$OUT/$ARM-$PASS-dbus.txt" | sort | uniq -c | sort -rn | head -12 > "$OUT/$ARM-$PASS-dbus-top.txt"
  gzip -f "$OUT/$ARM-$PASS-dbus.txt"
  local o1; o1=$(ticks $ORCA)
  kill $P 2>/dev/null; sleep 3; kill -9 $P 2>/dev/null; wait $P 2>/dev/null
  [ -n "${CD_FRESH_ORCA:-}" ] && stop_orca
  python3 - "$ARM" "$t0" "$t1" "$c0" "$c1" "$HZ" "$PASS" "$ready" "$o0" "$o1" "$sd0" "$sd1" "$calls" "$signals" "$r0" "$r1" >> "$OUT/bis.jsonl" << 'PY'
import json, re, sys
a = sys.argv[1:]
arm, t0, t1, c0, c1, hz, pas, ready, o0, o1, sd0, sd1, calls, signals, r0, r1 = a
w = float(t1) - float(t0); hz = float(hz)
def parse(line):
    m = re.search(r"t=(\d+) (.*)", line or "")
    if not m:
        return None, {}
    return int(m.group(1)), {k: int(v) for k, v in (kv.split("=") for kv in m.group(2).split())}
ta, ca = parse(r0); tb, cb = parse(r1)
rates = {}
if ta is not None and tb is not None and tb > ta:
    rates = {k: round((cb.get(k, 0) - ca.get(k, 0)) / (tb - ta), 1) for k in cb}
row = {"arm": arm, "pass": pas, "ready": ready == "0", "wall_s": round(w, 1),
       "cpu_pct": round(100 * (float(c1) - float(c0)) / hz / w, 2),
       "fps_notes_window": rates.get("DocumentsWindow"), "renders_per_s": rates,
       "orca_cpu_pct": round(100 * (float(o1) - float(o0)) / hz / w, 2),
       "speechd_cpu_pct": round(100 * (float(sd1) - float(sd0)) / hz / w, 2),
       "a11y_bus_calls_per_s": round(int(calls) / w, 1), "a11y_bus_signals_per_s": round(int(signals) / w, 1)}
print(json.dumps(row))
PY
  tail -1 "$OUT/bis.jsonl"
  find "$D" -delete 2>/dev/null
}
ARMS=("$@")
if [ -n "${CD_ONE_PASS:-}" ]; then
  for a in "${ARMS[@]}"; do run_one "${a%%=*}" "${a#*=}" "${CD_PASS:-1}"; done
else
  for a in "${ARMS[@]}"; do run_one "${a%%=*}" "${a#*=}" 1; done
  for ((i=${#ARMS[@]}-1; i>=0; i--)); do a=${ARMS[i]}; run_one "${a%%=*}" "${a#*=}" 2; done
fi
env_snapshot "end"
kill $ORCA $MIC $STUB 2>/dev/null; pkill -f "pacat --playback" 2>/dev/null; pulseaudio --kill 2>/dev/null
cat "$OUT/bis.jsonl"
