#!/usr/bin/env bash
set -euo pipefail
# Turn a stream of rendered manifests (helm template output) into one JSON array on stdout.
# One yq call parses every ConfigMap data entry as YAML (JSON is YAML), so stack_tpl.py needs no YAML parser.
# A Secret entry is parsed only when its key ends in .yml, .yaml, or .json, because a Secret also holds INI files and
# PEM keys that do not parse as YAML. The dot is [.], not an escape: the pinned yq 4.30.8 matched no key with \\.
usage="usage: manifests_to_json.sh <manifests.yaml>"
[ "$#" -eq 1 ] || { echo "$usage" >&2; exit 2; }
[ -f "$1" ] || { echo "FAIL: manifests file not found" >&2; exit 2; }
yq ea -o=json -I=0 '[.] | (.[] | select(.kind == "ConfigMap") | .data[]) |= from_yaml
  | (.[] | select(.kind == "Secret") | .stringData[] | select(key | test("[.](ya?ml|json)$"))) |= from_yaml
  | (.[] | select(.kind == "Secret") | .data[] | select(key | test("[.](ya?ml|json)$"))) |= (@base64d | from_yaml)' "$1"
