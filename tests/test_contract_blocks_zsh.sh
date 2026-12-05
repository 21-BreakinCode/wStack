#!/usr/bin/env bash
# The zsh half of test_contract_blocks.sh: the same blocks, run in zsh, because the Bash tool runs the user's shell.
# A file of its own, so the runner runs it next to the bash half.
set -euo pipefail
if ! command -v zsh >/dev/null 2>&1; then
  echo "SKIP test_contract_blocks_zsh: zsh not installed"
  exit 0
fi
WSTACK_BLOCK_SHELL=zsh exec "$BASH" "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_contract_blocks.sh"
