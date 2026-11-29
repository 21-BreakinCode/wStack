#!/usr/bin/env bash
# Mode flags under ~/.wstack. Source this file. Each function returns 0 when its flag file exists.
set -euo pipefail

away_on() { [ -e "$HOME/.wstack/away" ]; }
quiet_on() { [ -e "$HOME/.wstack/quiet" ]; }
guard_off() { [ -e "$HOME/.wstack/guard-off" ]; }
