#!/usr/bin/env bash
set -euo pipefail
# Spike S-h: ask with a 40-row, 5-column table as the reason.
cat >/dev/null
reason="Substitution table:"
for n in $(seq -w 1 40); do
  reason+=$'\n'"$n | svc-$n | resource-$n | substitute-$n | gap-$n"
done
python3 -c 'import json,sys; print(json.dumps({"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":sys.argv[1]}}))' "$reason"
