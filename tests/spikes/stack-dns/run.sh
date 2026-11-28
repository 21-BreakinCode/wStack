#!/usr/bin/env bash
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
project="wstack-spike-dns"
compose=(docker compose -p "$project" -f "$here/compose.yml")
trap '"${compose[@]}" down -v >/dev/null 2>&1' EXIT

fail() { echo "FAIL: $1"; exit 1; }
# nslookup exits non-zero on NXDOMAIN, so capture its output and assert on the text
lookup() { "${compose[@]}" exec -T probe nslookup "$1" 2>&1 || true; }

"${compose[@]}" up -d resolver
resolver_id="$("${compose[@]}" ps -q resolver)"
resolver_ip="$(docker inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$resolver_id")"
echo "resolver ip: $resolver_ip"
[ "$resolver_ip" = "172.29.53.2" ] || fail "resolver ip differs from probe dns in compose.yml"
"${compose[@]}" up -d probe

name_out="$(lookup resolver)"
deny_out="$(lookup deny.example)"
example_out="$(lookup example.com)"
log_out="$("${compose[@]}" logs --no-log-prefix resolver)"
printf '%s\n' "$name_out" "$deny_out" "$example_out" "$log_out"

grep -q "Address: $resolver_ip" <<<"$name_out" || fail "container name did not resolve to $resolver_ip"
grep -q "NXDOMAIN" <<<"$deny_out" || fail "deny.example did not get NXDOMAIN"
grep -q "Name:.*example.com" <<<"$example_out" || fail "example.com did not resolve"
grep -q '"A IN deny.example\. .*NXDOMAIN' <<<"$log_out" || fail "log lacks the deny.example query"
grep -q '"A IN example.com\. .*NOERROR' <<<"$log_out" || fail "log lacks the example.com query"
echo "PASS: all criteria met"
