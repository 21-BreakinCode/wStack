#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
while IFS= read -r py_file; do
  assert "py3.9 syntax: ${py_file#"$repo_root"/}" 'python3 -c "
import ast, sys
ast.parse(open(sys.argv[1]).read(), feature_version=(3, 9))" "$py_file"'
done < <(find "$repo_root/scripts/stack" -name '*.py')
finish
