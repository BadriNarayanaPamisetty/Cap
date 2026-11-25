#!/usr/bin/env bash
# pix.sh <base bin> <head bin> <out>: are the windows pixel-identical for a mouse user, base vs head?
# One seeded library for every launch; per surface and theme: base, head, base again (screenshots of
# the whole Xvfb screen, no key presses). Prints the differing pixel count head-vs-base and the
# base-vs-base noise (caret blink, animations) to <out>/pix.txt. Run under Xvfb + openbox.
set -u
BASE=$1; HEAD=$2; OUT=$3
HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$OUT/shots" "$OUT/work"
grab() { import -window root "$1" 2>/dev/null; }
P=""
base_data() {
  mkdir -p "$1/meetings" "$1/rec" "$1/logs" "$1/home"
  printf '%s' "{\"general_settings\":{\"hasCompletedOnboarding\":true,\"hasCompletedStartup\":true,\"enableNotifications\":false,\"enableTelemetry\":false,\"theme\":\"$2\"}}" > "$1/store"
  printf '%s' '{"enabled": true, "setupCompleted": true}' > "$1/meetings/settings.json"
}
launch() { # <bin> <dir> <log> [env...]
  local BIN=$1 D=$2 LOG=$3; shift 3
  env HOME="$D/home" CAP_GPUI_APP_DATA_DIR="$D" CAP_GPUI_RECORDINGS_DIR="$D/rec" CAP_GPUI_LOG_DIR="$D/logs" \
    CAP_GPUI_TAURI_STORE="$D/store" CAP_GPUI_NO_TRAY=1 CAP_GPUI_LOCALE=en RUST_LOG=warn,cap_gpui=info \
    HTTPS_PROXY=http://127.0.0.1:9 HTTP_PROXY=http://127.0.0.1:9 "$@" "$BIN" < /dev/null > "$LOG" 2>&1 &
  P=$!
}
stop() { [ -n "$P" ] && { kill "$P" 2>/dev/null; sleep 1.2; kill -9 "$P" 2>/dev/null; wait "$P" 2>/dev/null; }; P=""; }
wait_line() { local i=0; while [ $i -lt $(( $3 * 5 )) ]; do grep -qaE "$2" "$1" 2>/dev/null && return 0; sleep 0.2; i=$((i + 1)); done; return 1; }

SEEDED="$OUT/work/seeded"
base_data "$SEEDED" light
launch "$BASE" "$SEEDED" "$OUT/work/seed.log" CAP_GPUI_DOCS_SEED=40 CAP_GPUI_DOCS_OPEN=1 \
  CAP_GPUI_DOCS_CORPUS="$HERE/m17-hinglish.txt|$HERE/m17-hinglish.md"
wait_line "$OUT/work/seed.log" "DOCS READY" 120
stop

SURFACES="main|main
docs-home|docs:home
docs-meeting|docs:kind:meeting
docs-mixed|docs:select:Payments
docs-transcript|docs:kind:meeting,page_transcript
docs-ask|docs:kind:meeting,ask
docs-search|docs:search:budget
docs-empty|empty
setup-welcome|setup:welcome
setup-permissions|setup:permissions
setup-calendar|setup:calendar
settings|settings
prompt|live:prompt-scheduled
editor|editor"

shoot() { # <bin> <how> <theme> <png>
  local BIN=$1 how=$2 T=$3 PNG=$4 D LOG
  D=$(mktemp -d "$OUT/work/run.XXXX"); LOG="$D/app.log"
  case "$how" in
    docs:*) mkdir -p "$D"; cp -R "$SEEDED/." "$D/"; base_data "$D" "$T"
      launch "$BIN" "$D" "$LOG" CAP_GPUI_DOCS_OPEN=1 CAP_GPUI_DOCS_STATE="${how#docs:}"
      wait_line "$LOG" "DOCS READY" 60; sleep 3 ;;
    empty) base_data "$D" "$T"; launch "$BIN" "$D" "$LOG" CAP_GPUI_DOCS_OPEN=1
      wait_line "$LOG" "DOCS READY" 60; sleep 3 ;;
    setup:*) base_data "$D" "$T"
      printf '%s' '{"enabled": false, "setupCompleted": false}' > "$D/meetings/settings.json"
      launch "$BIN" "$D" "$LOG" CAP_GPUI_AUTO_MEETING_SETUP="${how#setup:}"; sleep 8 ;;
    settings) base_data "$D" "$T"
      printf '%s' '{"sources":[{"id":"ics-cd","name":"Team","config":{"kind":"ics","url":"https://calendar.example.com/team.ics"},"status":{}}]}' > "$D/meetings/calendars.json"
      launch "$BIN" "$D" "$LOG" CAP_GPUI_AUTO_SETTINGS=meetings; sleep 8 ;;
    live:*) base_data "$D" "$T"; launch "$BIN" "$D" "$LOG" CAP_GPUI_MEETING_UI="${how#live:}"; sleep 8 ;;
    main) base_data "$D" "$T"; launch "$BIN" "$D" "$LOG"; sleep 8 ;;
    editor) base_data "$D" "$T"; mkdir -p "$D/rec"; cp -R "$CD_FIXTURE" "$D/rec/fixture.cap"
      launch "$BIN" "$D" "$LOG" CAP_GPUI_AUTO_EDITOR="$D/rec/fixture.cap"; sleep 15 ;;
  esac
  grab "$PNG"
  stop
  find "$D" -delete 2>/dev/null
}

ae() { compare -metric AE "$1" "$2" null: 2>&1 | awk '{print $1}'; }
# Sanity: a notes or setup surface that looks exactly like the main window never opened.
check_open() { # <name> <png> <main png>
  [ "$1" = main ] && return
  [ "$(ae "$2" "$3")" = 0 ] && echo "INVALID $1: identical to the main window (surface did not open)" | tee -a "$OUT/pix.txt"
}
: > "$OUT/pix.txt"
for T in light dark; do
  while IFS= read -r line; do
    name=${line%%|*}; how=${line#*|}
    S="$OUT/shots/$name-$T"
    shoot "$BASE" "$how" $T "$S-base.png"
    shoot "$HEAD" "$how" $T "$S-head.png"
    shoot "$BASE" "$how" $T "$S-base2.png"
    check_open "$name" "$S-base.png" "$OUT/shots/main-$T-base.png"
    hb=$(ae "$S-head.png" "$S-base.png"); bb=$(ae "$S-base2.png" "$S-base.png"); hb2=$(ae "$S-head.png" "$S-base2.png")
    printf '%-22s %-5s head-vs-base=%-8s head-vs-base2=%-8s base-vs-base=%s\n' "$name" $T "$hb" "$hb2" "$bb" | tee -a "$OUT/pix.txt"
    if [ "$hb" = 0 ] || [ "$hb2" = 0 ]; then rm -f "$S-base2.png" "$S-head.png"; fi
  done <<< "$SURFACES"
done
