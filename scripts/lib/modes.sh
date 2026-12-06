#!/usr/bin/env bash
# Mode flags under ~/.wstack and the project settings in wStack.yaml. Source this file.
# Each function returns 0 when its mode is on. A caller sets settings_dir to the folder of the step, else $PWD counts.
set -euo pipefail
case "${BASH_SOURCE[0]}" in */*) source "${BASH_SOURCE[0]%/*}/settings.sh" ;; *) source settings.sh ;; esac  # no dirname start

night_on() { [[ "$(mode_with_source "${settings_dir:-$PWD}")" == night* ]]; }
queue_on() { night_on && [ "$(settings_audience "${settings_dir:-$PWD}")" = team ]; }
away_on() { night_on; }  # wrapper until Task 4 deletes it
quiet_on() { queue_on; }  # wrapper until Task 4 deletes it
guard_off() { [ -e "$HOME/.wstack/guard-off" ]; }
