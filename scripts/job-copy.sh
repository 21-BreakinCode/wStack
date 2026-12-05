#!/usr/bin/env bash
# Copy text files into <job folder>/files/ through the redactor.
# Usage: job-copy.sh <job folder> <file>...
# Prints "copied<TAB><source><TAB>files/<name>" or "not copied<TAB><source><TAB><reason>".
# Exit: 0 done, 1 redaction failed (no partial file stays), 2 bad argument.
set -euo pipefail

[ $# -ge 2 ] || { echo "usage: job-copy.sh <job folder> <file>..." >&2; exit 2; }
job_folder="$1"; shift
[ -d "$job_folder" ] || { echo "job folder not found: $job_folder" >&2; exit 2; }
redactor="${WSTACK_REDACT:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/redact-log.sh}"
files_folder="$job_folder/files"
mkdir -p "$files_folder"

for source_file in "$@"; do
  base_name="$(basename "$source_file")"
  lower_name="$(printf '%s' "$base_name" | tr '[:upper:]' '[:lower:]')"
  case "$lower_name" in
    .env|.env.*|*.pem|*.key|*token*|*secret*)
      printf 'not copied\t%s\tsecret name\n' "$source_file"; continue ;;
  esac
  if [ ! -f "$source_file" ]; then
    printf 'not copied\t%s\tmissing\n' "$source_file"; continue
  fi
  if [ -s "$source_file" ] && ! LC_ALL=C grep -qI '' "$source_file"; then
    printf 'not copied\t%s\tbinary\n' "$source_file"; continue
  fi

  target_name="$base_name"; clash_number=2
  while [ -e "$files_folder/$target_name" ]; do
    target_name="$clash_number-$base_name"; clash_number=$((clash_number + 1))
  done

  temp_file="$(mktemp "$files_folder/.redacting.XXXXXX")"
  if ! redactor_output="$(bash "$redactor" "$source_file" "$temp_file" 2>&1)"; then
    rm -f "$temp_file"
    echo "redaction failed: $source_file: $redactor_output" >&2
    exit 1
  fi
  mv "$temp_file" "$files_folder/$target_name"
  printf 'copied\t%s\tfiles/%s\n' "$source_file" "$target_name"
done
