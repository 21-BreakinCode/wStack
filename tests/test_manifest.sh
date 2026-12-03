#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$repo_root/tests/_assert.sh"
plugin_json="$repo_root/.claude-plugin/plugin.json"
market_json="$repo_root/.claude-plugin/marketplace.json"

assert "plugin name" '[ "$(jq -r .name "$plugin_json")" = "wstack" ]'
assert "display name" '[ "$(jq -r .displayName "$plugin_json")" = "wStack" ]'
assert "version is 0.19.0 in both" '[ "$(jq -r .version "$plugin_json")" = "0.19.0" ] && [ "$(jq -r ".plugins[0].version" "$market_json")" = "0.19.0" ]'
mod_json="$repo_root/mods/wstack-settings/.claude-plugin/plugin.json"
assert "settings mod is listed with its own version" '[ "$(jq -r ".plugins[1] | .name + \" \" + .source + \" \" + .version" "$market_json")" = "wstack-settings ./mods/wstack-settings $(jq -r .version "$mod_json")" ]'
assert "dependency" '[ "$(jq -r ".dependencies[0]" "$plugin_json")" = "answer-me-with-html@answer-me-with-html" ]'
assert "cross-marketplace allowlist" '[ "$(jq -c .allowCrossMarketplaceDependenciesOn "$market_json")" = "[\"answer-me-with-html\"]" ]'
assert "plugin source" '[ "$(jq -r ".plugins[0].source" "$market_json")" = "./" ]'
assert "userConfig keys" '[ "$(jq -r ".userConfig | keys | join(\",\")" "$plugin_json")" = "evidence_domain,evidence_retention_days,local_evidence_only_repos,pr_media_max_mb,r2_bucket,retry_limit,tasks_dir,vault_path" ]'
assert "no sensitive userConfig" '[ "$(jq "[.userConfig[] | select(.sensitive == true)] | length" "$plugin_json")" = "0" ]'
for skill in build-stack run-stack; do
  assert "$skill skill exists and is user-invoked" 'grep -qx "disable-model-invocation: true" "$repo_root/skills/$skill/SKILL.md"'
done
assert "claude plugin validate" '(cd "$repo_root" && claude plugin validate . >/dev/null 2>&1)'
finish
