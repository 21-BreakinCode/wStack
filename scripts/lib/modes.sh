#!/usr/bin/env bash
# Mode flags under ~/.wstack and the project settings in wStack.yaml. Source this file.
# Each function returns 0 when its mode is on. A caller sets settings_dir to the folder of the step, else $PWD counts.
set -euo pipefail
case "${BASH_SOURCE[0]}" in */*) source "${BASH_SOURCE[0]%/*}/settings.sh" ;; *) source settings.sh ;; esac  # no dirname start

away_on() { [ -e "$HOME/.wstack/away" ] || [ "$(project_setting decision "${settings_dir:-$PWD}")" = sleep ]; }
quiet_on() { [ -e "$HOME/.wstack/quiet" ] || [ "$(project_setting dev_mode "${settings_dir:-$PWD}")" = only_local ]; }
guard_off() { [ -e "$HOME/.wstack/guard-off" ]; }
