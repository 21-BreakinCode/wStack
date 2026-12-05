#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
plugin_json="$repo_root/.claude-plugin/plugin.json"
market_json="$repo_root/.claude-plugin/marketplace.json"

assert "plugin name" '[ "$(jq -r .name "$plugin_json")" = "wstack" ]'
assert "display name" '[ "$(jq -r .displayName "$plugin_json")" = "wStack" ]'
assert "version is 0.24.7 in both" '[ "$(jq -r .version "$plugin_json")" = "0.24.7" ] && [ "$(jq -r ".plugins[0].version" "$market_json")" = "0.24.7" ]'
assert "the marketplace lists one plugin" '[ "$(jq ".plugins | length" "$market_json")" = 1 ]'
assert "the settings band is a module of the wstack plugin" '[ "$(jq -c .modules "$repo_root/hooks/hooks.json")" = "[\"./register.tsx\"]" ] && [ "$(jq -r .types "$plugin_json")" = "./types/index.d.ts" ]'
assert "no plugin dependency" '[ "$(jq -r ".dependencies // empty" "$plugin_json")" = "" ] && [ "$(jq -r ".allowCrossMarketplaceDependenciesOn // empty" "$market_json")" = "" ]'
assert "the page renderer ships in the plugin with its MIT notices" '[ -f "$repo_root/scripts/page/page.mjs" ] && [ -f "$repo_root/scripts/page/LICENSE" ] && [ -f "$repo_root/scripts/page/vendor/marked.LICENSE" ] && [ -f "$repo_root/scripts/page/vendor/dagre.LICENSE" ]'
assert "plugin source" '[ "$(jq -r ".plugins[0].source" "$market_json")" = "./" ]'
assert "userConfig keys" '[ "$(jq -r ".userConfig | keys | join(\",\")" "$plugin_json")" = "evidence_domain,evidence_retention_days,local_evidence_only_repos,pr_media_max_mb,r2_bucket,retry_limit,tasks_dir,vault_path" ]'
assert "no sensitive userConfig" '[ "$(jq "[.userConfig[] | select(.sensitive == true)] | length" "$plugin_json")" = "0" ]'
for skill in stack; do
  assert "$skill skill exists and is user-invoked" 'grep -qx "disable-model-invocation: true" "$repo_root/skills/$skill/SKILL.md"'
done
assert "claude plugin validate" '(cd "$repo_root" && claude plugin validate . >/dev/null 2>&1)'
finish
