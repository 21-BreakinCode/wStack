#!/bin/sh
# Usage: render_in_container.sh render <token file> [static] | json
# Runs inside a container, never on the host. Step render runs in the render image (consul-template, then
# helm template). Step json runs in the pinned yq image. Both images are Alpine with busybox sh and no bash,
# so this script is POSIX sh. It reads /in/apps.tsv (<app><TAB><chart path><TAB><values path>) and works in
# /render/.work/<app>. Tool output can quote a Vault value, so it goes only to files in the volume. On a
# failure the script prints one line, "<app>: <fixed label>", and exits with the tool's exit code. A <no value>
# line gives "<app>: template error in <values path or chart path>". With static (the throwaway dev Vault, which
# holds only placeholders), a consul-template or helm failure first prints "<app>: detail: <first error line>",
# and for a nil pointer "<app>: hint: ...".
set -eu
set -o pipefail
tab="$(printf '\t')"

fail() { # <app> <label> <exit code>
  echo "$1: $2"
  exit "$3"
}

render_error_label() { # <error file>
  if grep -qi "permission denied" "$1"; then echo "permission denied"
  elif grep -qi "no secret exists" "$1"; then echo "secret missing"
  elif grep -qiE "connection refused|no such host|i/o timeout|deadline exceeded|x509|tls" "$1"; then echo "vault unreachable"
  elif grep -qiE "parse|function|executing" "$1"; then echo "template error"
  else echo "unknown error"; fi
}

# tool_failed <app> <label> <exit code> <error file>
tool_failed() {
  if [ "$render_mode" = static ]; then
    # helm splits one error over indented lines, so those join their first line before the pick
    joined_errors="$4.joined"
    awk '/^[ \t]/ && NR > 1 { sub(/^[ \t]+/, " "); line = line $0; next }
      { if (line != "") print line; line = $0 } END { if (line != "") print line }' "$4" > "$joined_errors"
    # the "executing ... at <action>: ..." line names the failing action and the cause
    first_error_line="$({ grep 'executing' "$joined_errors" || grep -iE 'error|\[err\]' "$joined_errors" \
      || cat "$joined_errors"; } | head -n 1)"
    echo "$1: detail: $(printf '%s' "$first_error_line" | tr -d '\000-\037\177' | cut -c1-300)"
    if grep -q "nil pointer evaluating" "$4"; then
      echo "$1: hint: a nil values key usually means a missing render.values entry, for example image.tag"
    fi
  fi
  fail "$1" "$2" "$3"
}

render_app() { # <app> <chart path in the env repo> <values template path in the env repo> <token file>
  work="/render/.work/$1"
  status=0
  mkdir -m 1777 "$work"
  timeout 120 consul-template -once -log-level=warn -vault-renew-token=false -vault-retry=false \
    -vault-agent-token-file="$4" \
    -template "/in/$1/values.tpl:$work/values.yml" \
    -template "/in/$1/value-list.tpl:$work/value-list.json" > "$work/render.err" 2>&1 || status=$?
  [ "$status" -eq 0 ] || tool_failed "$1" "$(render_error_label "$work/render.err")" "$status" "$work/render.err"
  # the file names come from stack.yaml, never from Vault
  if grep -q "<no value>" "$work/values.yml"; then fail "$1" "template error in $3" 1; fi
  HOME=/tmp helm template "$1" "/env-repo/$2" -f "$work/values.yml" -f "/in/$1/overrides.json" \
    > "$work/manifests.yml" 2> "$work/helm.err" || status=$?
  [ "$status" -eq 0 ] || tool_failed "$1" "helm error" "$status" "$work/helm.err"
  if grep -q "<no value>" "$work/manifests.yml"; then fail "$1" "template error in $2" 1; fi
}

# Raw JSON keeps each ConfigMap file as text for the files. Parsed JSON gives the key paths.
json_app() { # <app>
  work="/render/.work/$1"
  status=0
  yq ea -o=json -I=0 '[.]' "$work/manifests.yml" > "$work/manifests.raw.json" 2> "$work/yq.err" || status=$?
  [ "$status" -eq 0 ] || fail "$1" "yq error" "$status"
  sh /scripts/manifests_to_json.sh "$work/manifests.yml" > "$work/manifests.json" 2>> "$work/yq.err" || status=$?
  [ "$status" -eq 0 ] || fail "$1" "yq error" "$status"
}

render_mode=real
case "${1:-}:$#:${3:-}" in
  render:2:) mkdir -p -m 1777 /render/.work ;;
  render:3:static) render_mode=static; mkdir -p -m 1777 /render/.work ;;
  json:1:) ;;
  *) echo "usage: render_in_container.sh render <token file> [static] | json" >&2; exit 2 ;;
esac
while IFS="$tab" read -r app chart values; do
  if [ "$1" = render ]; then render_app "$app" "$chart" "$values" "$2"; else json_app "$app"; fi
done < /in/apps.tsv
