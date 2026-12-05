#!/usr/bin/env bash
# Task folder lookup. Source this file.
# A task folder is <vault>/<tasks_dir>/<task_id>/, or <vault>/<tasks_dir>/_archive/<YYYY-Www>/<task_id>/ after the weekly retro archives it.
set -euo pipefail

# The one task id rule. scripts/archive-tasks.py holds the same pattern.
task_id_ok() {  # <task_id>: return 0 for YYYY-MM-DD-<slug>
  [[ "$1" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}-[a-z][a-z0-9-]{0,31}$ ]]
}
slug_ok() {  # <slug>: return 0 for a lowercase letter, then at most 31 lowercase letters, digits, or dashes
  [[ "$1" =~ ^[a-z][a-z0-9-]{0,31}$ ]]
}
slug_of() {  # <task_id>: print the slug, the part after the YYYY-MM-DD- date
  printf '%s\n' "${1:11}"
}

task_dir_of() {  # <vault> <tasks_dir> <task_id>: print the folder (top level first, then the archive) and return 0, or print nothing and return 1
  [ -d "$1/$2/$3" ] && { printf '%s\n' "$1/$2/$3"; return 0; }
  # In zsh a glob with no match is a fatal error. The subshell keeps it from ending the caller's shell.
  ( for folder in "$1/$2"/_archive/*/"$3"; do
      [ -d "$folder" ] && { printf '%s\n' "$folder"; exit 0; }
    done
    exit 1 ) 2>/dev/null  # expected: zsh reports a glob with no match, which only means no archived folder
}

work_dir_of() {  # <task_folder>: print <task_folder>/work, or the folder itself for an old task with no work/
  if [ -d "$1/work" ]; then printf '%s\n' "$1/work"; else printf '%s\n' "$1"; fi
}

task_root_of() {  # <task_dir>: print the folder of task.md, the parent of a work/ folder, else the folder itself (an old task)
  if [ "$(basename "$1")" = work ]; then dirname "$1"; else printf '%s\n' "$1"; fi
}
