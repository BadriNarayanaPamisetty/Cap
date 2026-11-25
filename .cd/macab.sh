#!/bin/bash
# macab.sh <unused> <out>: the accessibility walk (AX tree = what VoiceOver reads, 14 real Tab presses
# while Cap is frontmost) for the base and head builds staged in /Volumes/CapGPUIBuild/cd/a11y-{base,head}.
# First answers a leftover macOS "Your computer was restarted" dialog with Ignore (test machine only,
# logged in QUEUE.md). No locales pass. Scratch profiles only.
set -u
OUT=$2
R=/Volumes/CapGPUIBuild/cd
mkdir -p "$OUT"
for proc in "Diagnostics Reporter" "Problem Reporter" "CrashReporter"; do
  osascript -e "tell application \"System Events\" to if exists process \"$proc\" then click button \"Ignore\" of window 1 of process \"$proc\"" >> "$OUT/dismiss.log" 2>&1 \
    && echo "$(date +%T) ignored a dialog of $proc" >> "$OUT/dismiss.log"
done
for arm in base head; do
  CD_LOCALES="" bash "$R/tools/macwalk.sh" "$R/a11y-$arm" "$OUT/$arm"
done
