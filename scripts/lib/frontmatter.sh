#!/usr/bin/env bash
# Frontmatter helpers. Format: one "key: value" per line between two "---" lines.
# List values are one-line JSON. Source this file.
set -euo pipefail

fm_replace() {  # <tmp> <file>: move <tmp> over <file>, giving it the mode <file> had
  local mode
  mode="$(stat -c %a "$2" 2>/dev/null || stat -f %Lp "$2")" || mode=""  # expected: GNU stat first, then BSD stat; a file with no mode to copy keeps the default
  if [ -n "$mode" ]; then chmod "$mode" "$1"; fi
  mv -f "$1" "$2"
}

fm_get() {  # <file> <key>: bash, not awk, because callers ask for many keys and each program start costs about 5 ms
  local line first=1
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    if [ "$first" = 1 ]; then [ "$line" = "---" ] || return 0; first=0; continue; fi  # expected: no front matter, so no value
    [ "$line" != "---" ] || return 0  # expected: the front matter ended without the key
    if [[ "$line" == "$2:"* ]]; then line="${line:$((${#2} + 1))}"; printf '%s\n' "${line# }"; return 0; fi
  done <"$1"
}

fm_has_block_list() {  # <file> <key>: succeed when the key is empty and the next non-blank, non-comment line is a "- " item, indented or not
  awk -v key="$2" '
    { sub(/\r$/, "") }
    NR == 1 { if ($0 != "---") exit 1; next }
    $0 == "---" { exit 1 }
    found && /^[ \t]*(#.*)?$/ { next }
    found { exit ($0 ~ /^[ \t]*-([ \t]|$)/) ? 0 : 1 }
    index($0, key ":") == 1 && substr($0, length(key) + 2) ~ /^[ \t]*$/ { found = 1 }
  ' "$1"
}

fm_set() {  # <file> <key> <value>
  local file="$1" tmp
  tmp="$(mktemp "${file}.XXXXXX")"
  # Every write leaves LF line ends, so a CRLF file becomes LF on its first write (same rule as contract-edit.sh).
  FM_VALUE="$3" awk -v key="$2" '
    { sub(/\r$/, "") }
    NR == 1 { print; inside = 1; next }
    inside && $0 == "---" { if (!done) print key ": " ENVIRON["FM_VALUE"]; inside = 0; done = 1; print; next }
    inside && index($0, key ":") == 1 && !done { print key ": " ENVIRON["FM_VALUE"]; done = 1; next }
    { print }
  ' "$file" >"$tmp" && fm_replace "$tmp" "$file" || { rm -f "$tmp"; return 1; }
}

fm_append() {  # <file> <key> <json-object>
  local current updated
  current="$(fm_get "$1" "$2")"
  updated="$(jq -c --argjson item "$3" '. + [$item]' <<<"${current:-[]}")"
  fm_set "$1" "$2" "$updated"
}

fm_to_json() {  # <file>
  tr -d '\r' <"$1" | awk 'NR == 1 { next } $0 == "---" { exit } { print }' | jq -Rn '
    [inputs | capture("^(?<k>[^:]+):[ ]*(?<v>.*)$")]
    | map({key: .k, value: (if .v == "" then null
                            elif (.v | test("^[\\[{]")) then (.v | fromjson)
                            else .v end)})
    | from_entries'
}
