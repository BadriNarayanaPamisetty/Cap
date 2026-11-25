#!/bin/bash
# macb2b.sh <unused> <out>: back-to-back calendar through the real app on the Mac mini's console
# session, for each staged build in /Volumes/CapGPUIBuild/cd/b2b-{base,head} (bin/, Frameworks/).
# Meeting A (now+30 s .. now+270 s) is recorded automatically (autoRecord scheduled, 1 s countdown);
# meeting B starts at now+270 s. No clicks or key presses. The fixture plays on the default output
# for computer audio. Cloud engine against stub_server.py on localhost. Scratch profiles only.
set -u
OUT=$2
ROOT=/Volumes/CapGPUIBuild/cd
HERE=$ROOT/tools
mkdir -p "$OUT"
afconvert -f WAVE -d LEI16@48000 "$HERE/you.opus" "$OUT/you.wav" 2>/dev/null \
  || ffmpeg -v error -y -i "$HERE/you.opus" -ar 48000 "$OUT/you.wav"
run() { # <arm> <variant>
  local ARM=$1 VAR=$2
  local BIN=$ROOT/b2b-$ARM/bin/cap-gpui
  local R="$OUT/$ARM-$VAR" D="$OUT/$ARM-$VAR/data" F="$OUT/$ARM-$VAR/facts.txt"
  mkdir -p "$D/meetings" "$D/feed" "$D/home" "$D/logs" "$D/rec" "$R/shots"
  log() { echo "$(date +%T) $*" | tee -a "$F"; }
  python3 - "$D/feed/feed.ics" << 'PY'
import datetime, sys
now = datetime.datetime.now(datetime.timezone.utc)
f = lambda s: (now + datetime.timedelta(seconds=s)).strftime("%Y%m%dT%H%M%SZ")
ev = lambda uid, a, b, t, who: (f"BEGIN:VEVENT\r\nUID:{uid}\r\nDTSTART:{f(a)}\r\nDTEND:{f(b)}\r\nSUMMARY:{t}\r\n"
    f"ATTENDEE;CN={who}:mailto:x@example.com\r\nEND:VEVENT\r\n")
open(sys.argv[1], "w", newline="").write("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nX-WR-CALNAME:Work\r\n"
    + ev("cd-a", 30, 270, "Discovery call with Northwind", "Ana Ruiz")
    + ev("cd-b", 270, 1900, "Demo with Contoso", "Kofi Mensah") + "END:VCALENDAR\r\n")
PY
  (cd "$D/feed" && exec python3 -m http.server 8787 --bind 127.0.0.1 > /dev/null 2>&1) &
  local FEED=$!
  python3 "$HERE/stub_server.py" 8899 "$R/stub.jsonl" > /dev/null 2>&1 &
  local STUB=$!
  local SCHED=true; [ "$VAR" = autooff ] && SCHED=false
  printf '%s' "{\"enabled\": true, \"setupCompleted\": true, \"notifications\": {\"scheduled\": $SCHED, \"detected\": false, \"leadSecs\": 60}, \"automation\": {\"autoRecord\": \"scheduled\", \"countdownSecs\": 1}, \"transcription\": {\"engine\": \"cloud\", \"live\": true}}" > "$D/meetings/settings.json"
  printf '%s' '{"sources":[{"id":"ics-cd","name":"Work","config":{"kind":"ics","url":"http://127.0.0.1:8787/feed.ics"},"status":{}}]}' > "$D/meetings/calendars.json"
  echo "{\"general_settings\":{\"hasCompletedOnboarding\":true,\"hasCompletedStartup\":true,\"enableNotifications\":false,\"enableTelemetry\":false,\"recordingCountdown\":0,\"serverUrl\":\"http://127.0.0.1:8899\"},\"auth\":{\"secret\":{\"api_key\":\"ci-test-key\"},\"user_id\":\"citestuser0001\",\"plan\":{\"upgraded\":true,\"manual\":false,\"last_checked\":$(date +%s)},\"organizations\":[]}}" > "$D/store"
  sleep 1
  local T0; T0=$(date +%s)
  env HOME="$D/home" CAP_GPUI_APP_DATA_DIR="$D" CAP_GPUI_RECORDINGS_DIR="$D/rec" CAP_GPUI_LOG_DIR="$D/logs" \
    CAP_GPUI_TAURI_STORE="$D/store" CAP_GPUI_NO_TRAY=1 RUST_LOG=warn,cap_gpui=info,cap_meetings=info \
    "$BIN" < /dev/null > "$R/app.log" 2>&1 &
  local P=$!
  ( while kill -0 $P 2>/dev/null; do afplay "$OUT/you.wav"; done ) &
  local PLAY=$!
  at() { while [ $(( $(date +%s) - T0 )) -lt "$1" ]; do sleep 0.5; done; }
  docs() { python3 "$HERE/b2bdocs.py" docs "$D/documents" | tr '\n' ';'; }
  at 40; screencapture -x "$R/shots/1-a-auto.png"; log "A auto-started? $(docs)"
  at 220; screencapture -x "$R/shots/1b-b-prompt.png"
  at 282; screencapture -x "$R/shots/2-b-start.png"; log "at B start +12 s: $(docs)"
  at 310; screencapture -x "$R/shots/3-b-start-30.png"; log "at B start +30 s: $(docs)"
  log "$(python3 "$HERE/b2bdocs.py" gap "$D/documents" | tr '\n' ';')"
  log "notes requests: $(grep -c '/api/desktop/meetings/notes' "$R/stub.jsonl")"
  kill $P 2>/dev/null; sleep 4; kill -9 $P 2>/dev/null
  kill $PLAY 2>/dev/null; pkill -f "afplay $OUT/you.wav" 2>/dev/null
  kill $FEED $STUB 2>/dev/null
  log "final: $(docs)"
  mkdir -p "$R/docs"
  for j in "$D"/documents/*/doc.json; do [ -f "$j" ] && cp "$j" "$R/docs/$(basename "$(dirname "$j")").json"; done
  cat "$D"/logs/*.log 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' | grep -aiE "prompt|recording (started|stopped)|replaced|panicked|permission" | head -40 > "$R/log-excerpt.txt"
  find "$D" -delete
}
run base auto
run head auto
run head autooff
