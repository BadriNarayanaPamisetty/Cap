#!/usr/bin/env bash
# wingate.sh <out> <base exe> <head exe> <fixture .cap>: gate.sh for Windows (Git Bash, the winwalk.sh
# launch). Instrumented builds, affinity 0x3 (2 CPUs), scratch profiles. Phases (CD_PHASES, default
# "a c e"), one JSON line per run in <out>/gate.jsonl:
#   a  no screen reader, base/head/head/base: main, notes idle, meeting (600 s), editor idle, editor
#      playback; CPU, frames (root renders) per s, working set, peak, private bytes
#   c  Narrator on, base and head: UI Automation structure-changed events per s during notes idle,
#      meeting and editor idle; then a real UIA Invoke on "Add to a folder" (in the cached page
#      header) during a meeting, with the menu it opens listed
#   e  head, a meeting where Narrator is started, stopped and started again: tree after vs fresh
set -u
OUT=$1; BASE=$2; HEAD=$3; FIXTURE=$4
PHASES=${CD_PHASES:-a c e}
HERE=$(cd "$(dirname "$0")" && pwd)
W_HERE=$(cygpath -w "$HERE")
ROOT=$(cd "$HERE/.." && pwd)
CI=$ROOT/scripts/ci/meetings
FIX=$ROOT/apps/desktop-gpui/tests/fixtures/meetings
IDLE_S=${CD_IDLE_S:-120}; MEET_S=${CD_MEET_S:-600}; PLAY_S=${CD_PLAY_S:-60}; SETTLE=30
mkdir -p "$OUT/logs"
ps1() { powershell -NoProfile -ExecutionPolicy Bypass -Command "$1"; }
psf() { local f=$1; shift; powershell -NoProfile -ExecutionPolicy Bypass -File "$W_HERE\\$f" "$@"; }
sample() {
  ps1 "\$p = Get-Process -Id $1 -ErrorAction SilentlyContinue; if (\$p) { '{0} {1} {2} {3}' -f \$p.TotalProcessorTime.TotalSeconds, \$p.WorkingSet64, \$p.PeakWorkingSet64, \$p.PrivateMemorySize64 } else { 'dead' }" | tr -d '\r'
}
wait_line() { local i=0; while [ $i -lt $(( $3 * 4 )) ]; do grep -qaE "$2" $1 2>/dev/null && return 0; sleep 0.25; i=$((i + 1)); done; return 1; }
counts() { grep -a "RENDER COUNTS" "$1" | tail -1 | tr -d '\r'; }
narrator_on() { ps1 "Start-Process \"\$env:WINDIR\\System32\\Narrator.exe\""; sleep 10; }
narrator_off() { ps1 "Stop-Process -Name Narrator -Force -ErrorAction SilentlyContinue"; sleep 5; }

ffmpeg -v error -y -i "$FIX/you.opus" -ac 2 -ar 48000 "$OUT/mic.wav"
ps1 "Start-Process -WindowStyle Hidden powershell -ArgumentList '-NoProfile','-Command','\$s = New-Object System.Media.SoundPlayer ''$(cygpath -w "$OUT/mic.wav")''; while (\$true) { \$s.PlaySync() }'"
python "$CI/stub_server.py" 8899 "$OUT/stub.jsonl" > /dev/null 2>&1 &
STUB=$!

P=""; WPID=""; D=""; LOG=""
launch() { # <exe> <mode> <log>
  local APP=$1 MODE=$2 extra=()
  LOG=$3; D=$(mktemp -d)
  mkdir -p "$D/meetings" "$D/logs" "$D/rec"
  printf '%s' '{"enabled": true, "setupCompleted": true, "notifications": {"scheduled": false, "detected": false}, "transcription": {"engine": "cloud", "live": true}}' > "$D/meetings/settings.json"
  echo "{\"general_settings\":{\"hasCompletedOnboarding\":true,\"hasCompletedStartup\":true,\"enableNotifications\":false,\"enableTelemetry\":false,\"recordingCountdown\":0,\"serverUrl\":\"http://127.0.0.1:8899\"},\"auth\":{\"secret\":{\"api_key\":\"ci-test-key\"},\"user_id\":\"citestuser0001\",\"plan\":{\"upgraded\":true,\"manual\":false,\"last_checked\":$(date +%s)},\"organizations\":[]}}" > "$D/store"
  case "$MODE" in
    main) ;;
    notes) extra=(CAP_GPUI_DOCS_SEED=40 CAP_GPUI_DOCS_OPEN=1) ;;
    meeting) extra=(CAP_GPUI_AUTO_MEETING=$((MEET_S + SETTLE + 120)) CAP_GPUI_DOCS_OPEN=live) ;;
    editor|play) cp -R "$FIXTURE" "$D/rec/fixture.cap"
      extra=(CAP_GPUI_AUTO_EDITOR="$(cygpath -w "$D/rec/fixture.cap")"); [ "$MODE" = play ] && extra+=(CAP_GPUI_AUTO_PLAY=1) ;;
  esac
  env CAP_GPUI_APP_DATA_DIR="$(cygpath -w "$D")" CAP_GPUI_RECORDINGS_DIR="$(cygpath -w "$D/rec")" \
    CAP_GPUI_LOG_DIR="$(cygpath -w "$D/logs")" CAP_GPUI_TAURI_STORE="$(cygpath -w "$D/store")" \
    CAP_GPUI_NO_TRAY=1 CAP_GPUI_RENDER_COUNTS=1 RUST_LOG=warn,cap_gpui=info "${extra[@]}" \
    "$APP" < /dev/null > "$LOG" 2>&1 &
  P=$!
  sleep 1
  WPID=$(cat /proc/$P/winpid 2>/dev/null)
  ps1 "(Get-Process -Id $WPID).ProcessorAffinity = 3" > /dev/null 2>&1
  case "$MODE" in
    notes) wait_line "$LOG $D/logs/*" "DOCS READY" 120 ;;
    meeting) wait_line "$LOG $D/logs/*" "CAP_GPUI_AUTO_MEETING: recording" 120 ;;
    editor|play) wait_line "$LOG" "RENDER COUNTS.*EditorWindow" 120 ;;
    *) wait_line "$LOG" "RENDER COUNTS.*MainWindow" 60 ;;
  esac
}
stop_app() {
  taskkill //F //PID "$WPID" > /dev/null 2>&1; kill $P 2>/dev/null; wait $P 2>/dev/null
  cp "$D"/logs/* "$OUT/logs/" 2>/dev/null; rm -rf "$D"; P=""; WPID=""
}

measure() { # <phase> <arm> <mode> <seconds> [sr]
  local PH=$1 ARM=$2 MODE=$3 WIN=$4 SR=${5:-off} EV="" r0 r1 s0 s1 t0 t1
  sleep $SETTLE
  if [ "$SR" = on ]; then
    powershell -NoProfile -ExecutionPolicy Bypass -File "$W_HERE\\uiaevents.ps1" -TargetPid "$WPID" -Seconds "$WIN" \
      -Out "$(cygpath -w "$OUT/$PH-$ARM-$MODE-uia.txt")" > /dev/null 2>&1 &
    EV=$!
    sleep 3
  fi
  r0=$(counts "$LOG"); t0=$(date +%s.%N); s0=$(sample $WPID)
  sleep "$WIN"
  r1=$(counts "$LOG"); t1=$(date +%s.%N); s1=$(sample $WPID)
  [ -n "$EV" ] && wait $EV
  python "$HERE/wingate_row.py" "$PH" "$ARM" "$MODE" "$SR" "$t0" "$t1" "$s0" "$s1" "$r0" "$r1" "$OUT/$PH-$ARM-$MODE-uia.txt" >> "$OUT/gate.jsonl"
  tail -1 "$OUT/gate.jsonl"
}

phase_a() {
  for order in base head head base; do
    local APP=$BASE; [ $order = head ] && APP=$HEAD
    for MODE in main notes meeting editor play; do
      local WIN=$IDLE_S; [ $MODE = meeting ] && WIN=$MEET_S; [ $MODE = play ] && WIN=$PLAY_S
      launch "$APP" $MODE "$OUT/logs/a-$order-$MODE-$RANDOM.out"
      measure a $order $MODE $WIN off
      stop_app
    done
  done
}

phase_c() {
  narrator_on
  for ARM in base head; do
    local APP=$BASE; [ $ARM = head ] && APP=$HEAD
    for MODE in notes meeting editor; do
      local WIN=$IDLE_S; [ $MODE = meeting ] && WIN=180
      launch "$APP" $MODE "$OUT/logs/c-$ARM-$MODE.out"
      measure c $ARM $MODE $WIN on
      stop_app
    done
    launch "$APP" meeting "$OUT/logs/c-$ARM-press.out"
    sleep 40
    local r0 r1; r0=$(counts "$LOG"); sleep 11; r1=$(counts "$LOG")
    psf uiainvoke.ps1 -TargetPid "$WPID" -Name "Add to a folder" -Out "$(cygpath -w "$OUT/c-$ARM-press-uia.txt")" > /dev/null 2>&1
    powershell -NoProfile -File "$W_HERE\\grab.ps1" -Out "$(cygpath -w "$OUT/c-$ARM-after-press.png")" > /dev/null 2>&1
    { echo "== arm=$ARM"; echo "renders 10 s before the press:"; echo "  $r0"; echo "  $r1"; cat "$OUT/c-$ARM-press-uia.txt"; } >> "$OUT/press.txt"
    stop_app
  done
  narrator_off
}

phase_e() {
  launch "$HEAD" meeting "$OUT/logs/e-head-toggle.out"
  sleep 40
  narrator_on; sleep 60
  psf uia.ps1 tree "$WPID" "$(cygpath -w "$OUT/e-tree-on1.txt")" > /dev/null 2>&1
  narrator_off; sleep 60
  narrator_on; sleep 60
  psf uia.ps1 tree "$WPID" "$(cygpath -w "$OUT/e-tree-on2.txt")" > /dev/null 2>&1
  local alive; alive=$([ "$(sample $WPID)" != dead ] && echo yes || echo no)
  narrator_off
  stop_app
  narrator_on
  launch "$HEAD" meeting "$OUT/logs/e-head-fresh.out"
  sleep 100
  psf uia.ps1 tree "$WPID" "$(cygpath -w "$OUT/e-tree-fresh.txt")" > /dev/null 2>&1
  stop_app
  narrator_off
  norm() { sed 's/^\xef\xbb\xbf//' "$1" | grep -v '^#' | sed 's/ | [^|]*$//' | sort; }
  {
    echo "app alive after on/off/on: $alive"
    echo "panics: $(grep -ac panicked "$OUT/logs/e-head-toggle.out")"
    echo "nodes on1: $(grep -a '^#' "$OUT/e-tree-on1.txt")"
    echo "nodes on2: $(grep -a '^#' "$OUT/e-tree-on2.txt")"
    echo "nodes fresh: $(grep -a '^#' "$OUT/e-tree-fresh.txt")"
    echo "on2 vs fresh (type|name), lines only in one of them:"
    diff <(norm "$OUT/e-tree-on2.txt") <(norm "$OUT/e-tree-fresh.txt") | grep '^[<>]' | head -40
  } >> "$OUT/toggle.txt"
}

for ph in $PHASES; do "phase_$ph"; done
kill $STUB 2>/dev/null
cat "$OUT/gate.jsonl" 2>/dev/null
