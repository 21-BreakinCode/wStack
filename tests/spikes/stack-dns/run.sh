#!/usr/bin/env bash
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
project="wstack-spike-dns"
compose=(docker compose -p "$project" -f "$here/compose.yml")
trap '"${compose[@]}" down -v >/dev/null 2>&1' EXIT

"${compose[@]}" up -d resolver
resolver_id="$("${compose[@]}" ps -q resolver)"
resolver_ip="$(docker inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$resolver_id")"
echo "resolver ip: $resolver_ip"
[ "$resolver_ip" = "172.29.53.2" ] || { echo "FAIL: resolver ip differs from probe dns in compose.yml"; exit 1; }
"${compose[@]}" up -d probe

for name in resolver deny.example example.com; do
  echo "--- nslookup $name"
  "${compose[@]}" exec -T probe nslookup "$name" || true
done

echo "--- resolver log"
"${compose[@]}" logs --no-log-prefix resolver
