#!/usr/bin/env bash
# gate.sh <out> <base bin> <head bin> <editor fixture .cap>: builder CD's Linux gate for the GPUI
# cached-view a11y fix (scratch, never shipped). Real app, 2 CPUs (taskset -c 0,1), scratch profiles,
# instrumented builds (render_count: per-view renders every 10 s), run under Xvfb + dbus + a11y bus.
# Phases (CD_PHASES, default "a c d e"), one JSON line per run in <out>/gate.jsonl:
#   a  no screen reader, base/head/head/base: main idle, notes idle, notes meeting (600 s), editor
#      idle, editor playback; CPU, frames (root renders) per s, RSS end/peak
#   c  Orca on, base and head: a11y bus ChildrenChanged add/remove + all signals per s during notes
#      idle, notes meeting and editor idle; then a real AT-SPI press on a control inside a cached
#      view during a meeting (the pane's "My notes" tab), proven by the tab's selected state, with
#      render counts around it showing the pane was reused while the window drew
#   d  Orca on, head, a 60 min meeting with the notes window open: RSS every 60 s
#   e  head, a meeting where Orca is started, stopped and started again; tree after vs a fresh tree
set -u
OUT=$1; BASE=$2; HEAD=$3; FIXTURE=$4
PHASES=${CD_PHASES:-a c d e}
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
CI=$ROOT/scripts/ci/meetings
FIX=$ROOT/apps/desktop-gpui/tests/fixtures/meetings
IDLE_S=${CD_IDLE_S:-120}; MEET_S=${CD_MEET_S:-600}; PLAY_S=${CD_PLAY_S:-60}; LONG_S=${CD_LONG_S:-3600}
SETTLE=30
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
A11Y=$(gdbus call --session --dest org.a11y.Bus --object-path /org/a11y/bus --method org.a11y.Bus.GetAddress 2>/dev/null | sed "s/^('//; s/',)$//")

ORCA=""
orca_on() {
  gdbus call --session --dest org.a11y.Bus --object-path /org/a11y/bus --method org.freedesktop.DBus.Properties.Set \
    org.a11y.Status ScreenReaderEnabled "<true>" > /dev/null 2>&1
  orca --replace >> "$OUT/orca.log" 2>&1 & ORCA=$!; sleep 8
}
orca_off() {
  [ -n "$ORCA" ] && kill $ORCA 2>/dev/null; pkill -f "orca --replace" 2>/dev/null; ORCA=""
  gdbus call --session --dest org.a11y.Bus --object-path /org/a11y/bus --method org.freedesktop.DBus.Properties.Set \
    org.a11y.Status ScreenReaderEnabled "<false>" > /dev/null 2>&1
  sleep 3
}
ticks() { awk '{print $14 + $15}' "/proc/$1/stat" 2>/dev/null || echo 0; }
kb() { awk -v k="$2:" '$1 == k {print $2}' "/proc/$1/status" 2>/dev/null || echo 0; }
wait_line() { local i=0; while [ $i -lt $(( $3 * 4 )) ]; do grep -qaE "$2" "$1" 2>/dev/null && return 0; sleep 0.25; i=$((i + 1)); done; return 1; }
counts() { grep -a "RENDER COUNTS" "$1" | tail -1; }

P=""; D=""; LOG=""
launch() { # <bin> <mode> <log>: main|notes|meeting|editor|play|long
  local BIN=$1 MODE=$2 extra=()
  LOG=$3; D=$(mktemp -d)
  mkdir -p "$D/meetings" "$D/home" "$D/rec"
  printf '%s' '{"enabled": true, "setupCompleted": true, "notifications": {"scheduled": false, "detected": false}, "transcription": {"engine": "cloud", "live": true}}' > "$D/meetings/settings.json"
  echo "{\"general_settings\":{\"hasCompletedOnboarding\":true,\"hasCompletedStartup\":true,\"enableNotifications\":false,\"enableTelemetry\":false,\"recordingCountdown\":0,\"serverUrl\":\"http://127.0.0.1:8899\"},\"auth\":{\"secret\":{\"api_key\":\"ci-test-key\"},\"user_id\":\"citestuser0001\",\"plan\":{\"upgraded\":true,\"manual\":false,\"last_checked\":$(date +%s)},\"organizations\":[]}}" > "$D/store"
  case "$MODE" in
    main) ;;
    notes) extra=(CAP_GPUI_DOCS_SEED=40 CAP_GPUI_DOCS_OPEN=1) ;;
    meeting) extra=(CAP_GPUI_AUTO_MEETING=$((MEET_S + SETTLE + 120)) CAP_GPUI_DOCS_OPEN=live) ;;
    long) extra=(CAP_GPUI_AUTO_MEETING=$((LONG_S + SETTLE + 120)) CAP_GPUI_DOCS_OPEN=live) ;;
    editor|play) cp -R "$FIXTURE" "$D/rec/fixture.cap"
      extra=(CAP_GPUI_AUTO_EDITOR="$D/rec/fixture.cap"); [ "$MODE" = play ] && extra+=(CAP_GPUI_AUTO_PLAY=1) ;;
  esac
  env HOME="$D/home" CAP_GPUI_APP_DATA_DIR="$D" CAP_GPUI_RECORDINGS_DIR="$D/rec" CAP_GPUI_NO_TRAY=1 \
    CAP_GPUI_RENDER_COUNTS=1 RUST_LOG=warn,cap_gpui=info "${extra[@]}" \
    taskset -c 0,1 "$BIN" < /dev/null > "$LOG" 2>&1 &
  P=$!
  case "$MODE" in
    notes) wait_line "$LOG" "DOCS READY" 120 ;;
    meeting|long) wait_line "$LOG" "CAP_GPUI_AUTO_MEETING: recording" 120 ;;
    editor|play) wait_line "$LOG" "RENDER COUNTS.*EditorWindow" 120 ;;
    *) wait_line "$LOG" "RENDER COUNTS.*MainWindow" 60 ;;
  esac
}
stop_app() { kill $P 2>/dev/null; sleep 3; kill -9 $P 2>/dev/null; wait $P 2>/dev/null; find "$D" -delete 2>/dev/null; P=""; }

measure() { # <phase> <arm> <mode> <seconds> [sr]: CPU, root renders/s, RSS, a11y bus traffic
  local PH=$1 ARM=$2 MODE=$3 WIN=$4 SR=${5:-off} MON="" r0 r1 c0 c1 t0 t1
  sleep $SETTLE
  if [ "$SR" = on ]; then dbus-monitor --address "$A11Y" > "$OUT/$PH-$ARM-$MODE.dbus" 2>/dev/null & MON=$!; fi
  r0=$(counts "$LOG"); t0=$(date +%s.%N); c0=$(ticks $P)
  sleep "$WIN"
  r1=$(counts "$LOG"); t1=$(date +%s.%N); c1=$(ticks $P)
  local rss hwm add=0 rem=0 sig=0 calls=0
  rss=$(kb $P VmRSS); hwm=$(kb $P VmHWM)
  if [ -n "$MON" ]; then
    kill $MON 2>/dev/null; sleep 1
    add=$(grep -A1 "member=ChildrenChanged" "$OUT/$PH-$ARM-$MODE.dbus" | grep -c '"add"')
    rem=$(grep -A1 "member=ChildrenChanged" "$OUT/$PH-$ARM-$MODE.dbus" | grep -c '"remove"')
    sig=$(grep -c "^signal" "$OUT/$PH-$ARM-$MODE.dbus"); calls=$(grep -c "^method call" "$OUT/$PH-$ARM-$MODE.dbus")
    gzip -f "$OUT/$PH-$ARM-$MODE.dbus"
  fi
  python3 "$HERE/gate_row.py" "$PH" "$ARM" "$MODE" "$SR" "$t0" "$t1" "$c0" "$c1" "$HZ" "$rss" "$hwm" "$add" "$rem" "$sig" "$calls" "$r0" "$r1" >> "$OUT/gate.jsonl"
  tail -1 "$OUT/gate.jsonl"
}

phase_a() {
  for order in base head head base; do
    local BIN=$BASE; [ $order = head ] && BIN=$HEAD
    for MODE in main notes meeting editor play; do
      local WIN=$IDLE_S; [ $MODE = meeting ] && WIN=$MEET_S; [ $MODE = play ] && WIN=$PLAY_S
      launch "$BIN" $MODE "$OUT/a-$order-$MODE-$RANDOM.log"
      measure a $order $MODE $WIN off
      stop_app
    done
  done
}

press_test() { # <arm> <bin>: a real AT-SPI press on "Add to a folder" (in the cached page header)
  launch "$2" meeting "$OUT/c-$1-press.log"
  sleep 40
  python3 "$HERE/atspi.py" tree "$P" > "$OUT/c-$1-before-press.txt" 2>&1
  local r0 r1; r0=$(counts "$LOG")
  sleep 11; r1=$(counts "$LOG")
  python3 "$HERE/atspi_press.py" "$P" "^Add to a folder$" > "$OUT/c-$1-press.txt" 2>&1
  sleep 3
  python3 "$HERE/atspi.py" tree "$P" > "$OUT/c-$1-after-press.txt" 2>&1
  import -window root "$OUT/c-$1-after-press.png" 2>/dev/null
  {
    echo "== arm=$1"
    echo "renders 10 s before the press (window draws, header reused if HeaderView stays put):"
    echo "  $r0"; echo "  $r1"
    cat "$OUT/c-$1-press.txt"
    echo "menu nodes before: $(grep -cE '^ *menu \|' "$OUT/c-$1-before-press.txt")  after: $(grep -cE '^ *menu \|' "$OUT/c-$1-after-press.txt")"
    grep -E '^ *(menu|menu item) \|' "$OUT/c-$1-after-press.txt" | head -8
  } >> "$OUT/press.txt"
  stop_app
}

phase_c() {
  orca_on
  for ARM in base head; do
    local BIN=$BASE; [ $ARM = head ] && BIN=$HEAD
    for MODE in notes meeting editor; do
      local WIN=$IDLE_S; [ $MODE = meeting ] && WIN=180
      launch "$BIN" $MODE "$OUT/c-$ARM-$MODE.log"
      measure c $ARM $MODE $WIN on
      stop_app
    done
    press_test $ARM "$BIN"
  done
  orca_off
}

phase_d() {
  orca_on
  launch "$HEAD" long "$OUT/d-head-long.log"
  sleep $SETTLE
  local i end=$(( LONG_S / 60 ))
  for i in $(seq 0 $end); do
    echo "{\"minute\": $i, \"rss_mb\": $(( $(kb $P VmRSS) / 1024 )), \"peak_mb\": $(( $(kb $P VmHWM) / 1024 )), \"alive\": $(kill -0 $P 2>/dev/null && echo true || echo false)}" >> "$OUT/long.jsonl"
    [ $i -lt $end ] && sleep 60
  done
  stop_app
  orca_off
}

phase_e() {
  launch "$HEAD" meeting "$OUT/e-head-toggle.log"
  sleep 40
  { echo "== start (no reader)"; date +%T; } >> "$OUT/toggle.txt"
  orca_on; sleep 60
  python3 "$HERE/atspi.py" tree "$P" > "$OUT/e-tree-on1.txt" 2>&1
  orca_off; sleep 60
  orca_on; sleep 60
  python3 "$HERE/atspi.py" tree "$P" > "$OUT/e-tree-on2.txt" 2>&1
  local alive; alive=$(kill -0 $P 2>/dev/null && echo yes || echo no)
  orca_off
  stop_app
  # A fresh app with the reader on from the start, the same meeting state, for comparison.
  orca_on
  launch "$HEAD" meeting "$OUT/e-head-fresh.log"
  sleep 100
  python3 "$HERE/atspi.py" tree "$P" > "$OUT/e-tree-fresh.txt" 2>&1
  stop_app
  orca_off
  norm() { grep -vE "dbind|^#|^$" "$1" | sed 's/ | [^|]*$//' | sort; }
  {
    echo "app alive after on/off/on: $alive"
    echo "panics: $(grep -ac panicked "$OUT/e-head-toggle.log")"
    echo "nodes on1: $(grep '^#' "$OUT/e-tree-on1.txt")"
    echo "nodes on2: $(grep '^#' "$OUT/e-tree-on2.txt")"
    echo "nodes fresh: $(grep '^#' "$OUT/e-tree-fresh.txt")"
    echo "on2 vs fresh (role|name), lines only in one of them:"
    diff <(norm "$OUT/e-tree-on2.txt") <(norm "$OUT/e-tree-fresh.txt") | grep '^[<>]' | head -40
  } >> "$OUT/toggle.txt"
}

for ph in $PHASES; do "phase_$ph"; done
kill $MIC $STUB 2>/dev/null; pkill -f "pacat --playback" 2>/dev/null; pulseaudio --kill 2>/dev/null
cat "$OUT/gate.jsonl" 2>/dev/null
