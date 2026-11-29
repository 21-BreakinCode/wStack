#!/usr/bin/env bash
# Usage: list-pause-notes.sh <abs folder>
# Prints the open pause records of that folder, newest first by the time in the name.
# A job is ~/.wstack/jobs/<folder name>-<YYYYMMDD-HHMMSS>/job.md (skipped when the name holds .continued-).
# An old note is ~/.wstack/pauses/<folder name>-<YYYYMMDD-HHMMSS>.md (skipped when the name holds .resumed-).
# Both hold the line "- folder: <abs folder>".
set -euo pipefail

[ "$#" -eq 1 ] && [[ "$1" = /* ]] || { echo "usage: list-pause-notes.sh <abs folder>" >&2; exit 2; }
folder="$1"
jobs_dir="$HOME/.wstack/jobs"
pauses_dir="$HOME/.wstack/pauses"

for note in "$jobs_dir"/*/job.md "$pauses_dir"/*.md; do
  [ -f "$note" ] || continue
  if [ "$(basename "$note")" = job.md ]; then name="$(basename "$(dirname "$note")")"
  else name="$(basename "$note" .md)"; fi
  [[ "$name" != *.resumed-* && "$name" != *.continued-* && "$name" =~ -[0-9]{8}-[0-9]{6}$ ]] || continue
  grep -qxF -- "- folder: $folder" "$note" || continue
  printf '%s\t%s\n' "${name: -15}" "$note"
done | sort -r | cut -f2
