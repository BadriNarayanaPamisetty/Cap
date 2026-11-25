#!/usr/bin/env bash
# perf.sh <base bin> <head bin> <out>: builder CD's accessibility perf A/B on Linux. Each run is the
# real app pinned to 2 CPUs (taskset -c 0,1) with a scratch profile and the notes window open:
#   idle     40 seeded notes, the notes window on its home, 120 s measured after a 30 s settle
#   meeting  a recorded meeting (cloud engine against stub_server.py, the fixture looping into the
#            microphone), the notes window on the live note, 600 s measured after a 30 s settle
# each with no screen reader, then with Orca running (and the a11y bus's screen reader flag on).
# Base and head alternate. One JSON line per run in <out>/perf.jsonl: CPU seconds and percent of one
# core over the window, RSS at the end and peak RSS, and (with Orca) how many nodes AT-SPI reports.
set -u
BASE=$1; HEAD=$2; OUT=$3
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
CI=$ROOT/scripts/ci/meetings
FIX=$ROOT/apps/desktop-gpui/tests/fixtures/meetings
IDLE_S=${CD_IDLE_S:-120}; MEET_S=${CD_MEET_S:-600}; SETTLE=30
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

ticks() { awk '{print $14 + $15}' "/proc/$1/stat" 2>/dev/null || echo 0; }
kb() { awk -v k="$2:" '$1 == k {print $2}' "/proc/$1/status" 2>/dev/null || echo 0; }
wait_line() { local i=0; while [ $i -lt $(( $3 * 4 )) ]; do grep -qaE "$2" "$1" 2>/dev/null && return 0; sleep 0.25; i=$((i + 1)); done; return 1; }

run_one() { # <arm> <bin> <mode> <sr>
  local ARM=$1 BIN=$2 MODE=$3 SR=$4 D P LOG WIN extra=()
  D=$(mktemp -d); LOG="$OUT/$ARM-$MODE-$SR.log"
  mkdir -p "$D/meetings" "$D/home" "$D/rec"
  printf '%s' '{"enabled": true, "setupCompleted": true, "notifications": {"scheduled": false, "detected": false}, "transcription": {"engine": "cloud", "live": true}}' > "$D/meetings/settings.json"
  echo "{\"general_settings\":{\"hasCompletedOnboarding\":true,\"hasCompletedStartup\":true,\"enableNotifications\":false,\"enableTelemetry\":false,\"recordingCountdown\":0,\"serverUrl\":\"http://127.0.0.1:8899\"},\"auth\":{\"secret\":{\"api_key\":\"ci-test-key\"},\"user_id\":\"citestuser0001\",\"plan\":{\"upgraded\":true,\"manual\":false,\"last_checked\":$(date +%s)},\"organizations\":[]}}" > "$D/store"
  if [ "$MODE" = idle ]; then
    extra=(CAP_GPUI_DOCS_SEED=40 CAP_GPUI_DOCS_OPEN=1); WIN=$IDLE_S
  else
    extra=(CAP_GPUI_AUTO_MEETING=$((MEET_S + SETTLE + 60)) CAP_GPUI_DOCS_OPEN=live); WIN=$MEET_S
  fi
  env HOME="$D/home" CAP_GPUI_APP_DATA_DIR="$D" CAP_GPUI_RECORDINGS_DIR="$D/rec" CAP_GPUI_NO_TRAY=1 \
    RUST_LOG=warn,cap_gpui=info "${extra[@]}" taskset -c 0,1 "$BIN" < /dev/null > "$LOG" 2>&1 &
  P=$!
  if [ "$MODE" = idle ]; then wait_line "$LOG" "DOCS READY" 120; else wait_line "$LOG" "CAP_GPUI_AUTO_MEETING: recording" 120; fi
  local ready=$?
  sleep $SETTLE
  local t0 c0 t1 c1 nodes=""
  t0=$(date +%s.%N); c0=$(ticks $P)
  sleep "$WIN"
  t1=$(date +%s.%N); c1=$(ticks $P)
  local rss hwm
  rss=$(kb $P VmRSS); hwm=$(kb $P VmHWM)
  if [ "$SR" = on ]; then
    python3 "$HERE/atspi.py" tree "$P" > "$OUT/$ARM-$MODE-tree.txt" 2>&1
    nodes=$(grep -o 'nodes=[0-9]*' "$OUT/$ARM-$MODE-tree.txt" | tail -1 | cut -d= -f2)
  fi
  kill $P 2>/dev/null; sleep 3; kill -9 $P 2>/dev/null; wait $P 2>/dev/null
  python3 - "$ARM" "$MODE" "$SR" "$ready" "$t0" "$t1" "$c0" "$c1" "$HZ" "$rss" "$hwm" "${nodes:-0}" >> "$OUT/perf.jsonl" << 'PY'
import json, sys
arm, mode, sr, ready, t0, t1, c0, c1, hz, rss, hwm, nodes = sys.argv[1:]
wall = float(t1) - float(t0); cpu = (float(c1) - float(c0)) / float(hz)
print(json.dumps({"arm": arm, "mode": mode, "sr": sr, "ready": ready == "0", "wall_s": round(wall, 1),
                  "cpu_s": round(cpu, 2), "cpu_pct": round(100 * cpu / wall, 2),
                  "rss_mb": round(int(rss or 0) / 1024, 1), "peak_mb": round(int(hwm or 0) / 1024, 1),
                  "a11y_nodes": int(nodes or 0)}))
PY
  tail -1 "$OUT/perf.jsonl"
  find "$D" -delete 2>/dev/null
}

ORCA=""
for SR in off $([ -n "${CD_NO_ORCA:-}" ] || echo on); do
  if [ "$SR" = on ]; then
    gdbus call --session --dest org.a11y.Bus --object-path /org/a11y/bus --method org.freedesktop.DBus.Properties.Set \
      org.a11y.Status ScreenReaderEnabled "<true>" > /dev/null 2>&1
    orca --replace > "$OUT/orca.log" 2>&1 &
    ORCA=$!
    sleep 8
    kill -0 $ORCA 2>/dev/null && echo "orca running" || echo "orca did not stay up (see orca.log)"
  fi
  for MODE in idle meeting; do
    run_one base "$BASE" $MODE $SR
    run_one head "$HEAD" $MODE $SR
  done
done
[ -n "$ORCA" ] && kill $ORCA 2>/dev/null
kill $MIC $STUB 2>/dev/null; pkill -f "pacat --playback" 2>/dev/null
pulseaudio --kill 2>/dev/null
cat "$OUT/perf.jsonl"
