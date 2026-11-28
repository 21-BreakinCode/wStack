#!/usr/bin/env bash
# Usage: risk-record.sh --source judge|quiet|consent --cwd <dir> --command <text> --category <c>
#          [--undo yes|no --reach local|self|others|shared --undo-steps <text>] --reason <text> [--task <id>]
#        risk-record.sh lookup --cwd <dir> --command <text>
# The only writer of ~/.wstack/risk-contract.json. A record prints "<decision> level <n>".
# A lookup prints the decision of a judgment from the last 60 minutes, or "none" (also for a corrupt contract).
# Exit 0 done, 1 corrupt contract or busy lock (the file is kept), 2 bad call.
set -euo pipefail

contract_py="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/risk_contract.py"
action=record
if [ "${1:-}" = lookup ]; then action=lookup; shift; fi
exec python3 "$contract_py" "$action" "$@"
