#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
script="$repo_root/scripts/contract-validate.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

write_valid() {  # <path>
  cat > "$1" <<'YAML'
app_name: example-service
repo: example-org/example-service
base_branch: staging
verified_commit: "e2117a9"
verified_at: 2026-11-23T11:16:45Z
pending: []
ignore: []
tags: [type/contract]
summary: Stores uploaded media folders.
sections:
  team_docs:
    sources: [README.md]
  abilities:
    sources: [app/core/**]
    items:
      - text: A folder with storage_bucket set is read-only.
        refs: [app/config.py:147-152, "app/core/a.py:1,3-4"]
  interfaces:
    sources: [app/ports/**]
    items: []
  depends_on:
    sources: [pyproject.toml]
    items:
      - text: Calls sample-video-2 with no timeout.
        refs: [app/ports/clients/sample_video.py:10-14]
        app: sample-video-2
        mapped_commit: "4f3c2a1"
  consumers:
    items: []
  gotchas:
    items:
      - text: Video workers ack before they commit.
        refs: [app/workers/video_worker.py:40-42]
        planned: video-ack-after-commit
  open_questions:
    items: []
planned:
  - id: video-ack-after-commit
    title: Video workers ack after the commit
    why: A failed commit loses the message today.
    refs: [app/workers/video_worker.py:52-56]
YAML
}

run_case() {  # <label-free> <file>; sets rc and err
  rc=0; err="$(bash "$script" "$1" 2>&1 >/dev/null)" || rc=$?
}

valid="$work_dir/valid.yaml"; write_valid "$valid"
run_case "$valid"
assert "valid file exits 0" '[ "$rc" = "0" ] && [ -z "$err" ]'

mutate() {  # <name> <yq expression>; writes $work_dir/<name>.yaml
  yq "$2" "$valid" > "$work_dir/$1.yaml"
}

mutate nosummary 'del(.summary)'; run_case "$work_dir/nosummary.yaml"
assert "missing summary exits 1" '[ "$rc" = "1" ]'
assert "missing summary names summary" 'echo "$err" | grep_all "summary"'

mutate noopen 'del(.sections.open_questions)'; run_case "$work_dir/noopen.yaml"
assert "missing open_questions key exits 1" '[ "$rc" = "1" ] && echo "$err" | grep_all open_questions'

mutate extras '.sections.extras = {"items": []}'; run_case "$work_dir/extras.yaml"
assert "unknown section key exits 1" '[ "$rc" = "1" ] && echo "$err" | grep_all extras'

risk_item='{"text": "Migrations change the data shape.", "refs": ["app/config.py:147-152"], "paths": ["db/migrations/**"], "level": "high", "undo": "write and run a down migration"}'
mutate risk ".sections.risk = {\"items\": [$risk_item]}"; run_case "$work_dir/risk.yaml"
assert "risk: an optional section with a full item is valid" '[ "$rc" = "0" ] && [ -z "$err" ]'
mutate risknolevel ".sections.risk = {\"items\": [$risk_item]} | .sections.risk.items[0].level = \"severe\""; run_case "$work_dir/risknolevel.yaml"
assert "risk: a bad level exits 1" '[ "$rc" = "1" ] && echo "$err" | grep_all "risk\[0\]" && echo "$err" | grep_all severe'
mutate risknopaths ".sections.risk = {\"items\": [$risk_item]} | del(.sections.risk.items[0].paths)"; run_case "$work_dir/risknopaths.yaml"
assert "risk: an item without paths exits 1" '[ "$rc" = "1" ] && echo "$err" | grep_all "risk item without paths: risk\[0\]"'
mutate risknoundo ".sections.risk = {\"items\": [$risk_item]} | .sections.risk.items[0].undo = \"\""; run_case "$work_dir/risknoundo.yaml"
assert "risk: an item without an undo exits 1" '[ "$rc" = "1" ] && echo "$err" | grep_all "risk item without undo: risk\[0\]"'

# A badly shaped section is a finding (exit 1) that names the section, never a crash (exit 2).
for section in team_docs abilities interfaces depends_on consumers gotchas open_questions risk; do
  for shape in '[]' '"x"' '3' '{"items": "x"}' '{"items": ["x"]}' '{"items": [{"text": "t", "refs": "a.py:1"}]}' '{"sources": "x", "items": []}'; do
    case "$section:$shape" in
      team_docs:'{"items": "x"}'|team_docs:'{"items": ["x"]}'|team_docs:'{"items": [{"text": "t", "refs": "a.py:1"}]}') continue ;;  # team_docs has no items
      consumers:'{"sources": "x", "items": []}'|gotchas:'{"sources": "x", "items": []}'|open_questions:'{"sources": "x", "items": []}'|risk:'{"sources": "x", "items": []}') continue ;;  # no sources to check
    esac
    yq ".sections.$section = $shape" "$valid" > "$work_dir/shape.yaml"
    run_case "$work_dir/shape.yaml"
    assert "shape: sections.$section = $shape is a finding, not a crash" '[ "$rc" = "1" ] && echo "$err" | grep_all "$section" && ! echo "$err" | grep_all "cannot check"'
  done
done
for field in '.paths = "db/**"' '.paths = [3]' '.level = 3' '.undo = ["x"]'; do
  yq ".sections.risk = {\"items\": [$risk_item]} | .sections.risk.items[0]$field" "$valid" > "$work_dir/shape.yaml"
  run_case "$work_dir/shape.yaml"
  assert "shape: risk item $field is a finding, not a crash" '[ "$rc" = "1" ] && echo "$err" | grep_all "risk\[0\]" && ! echo "$err" | grep_all "cannot check"'
done
yq '.sections = []' "$valid" > "$work_dir/shape.yaml"; run_case "$work_dir/shape.yaml"
assert "shape: sections as a list is a finding" '[ "$rc" = "1" ] && echo "$err" | grep_all "sections must be a map"'
for shape_case in '.sections.abilities.sources = ["app/core/**", 123]' '.sections.abilities.sources = ["app/core/**", null]' \
    '.sections.abilities.items[0].refs = "app/config.py:1"' '.planned = ["x"]' '.planned[0].refs = "app/a.py:1"'; do
  yq "$shape_case" "$valid" > "$work_dir/shape.yaml"; run_case "$work_dir/shape.yaml"
  validate_rc="$rc"
  shape_rc=0; yq -o=json "." "$work_dir/shape.yaml" | python3 "$repo_root/scripts/contract_shape.py" >/dev/null || shape_rc=$?
  assert "shape parity: $shape_case is an error for both the validator and contract_shape.py" '[ "$validate_rc" = 1 ] && [ "$shape_rc" = 1 ]'
done

mutate nosources 'del(.sections.abilities.sources)'; run_case "$work_dir/nosources.yaml"
assert "abilities without sources exits 1" '[ "$rc" = "1" ] && echo "$err" | grep_all abilities'

mutate norefs 'del(.sections.abilities.items[0].refs)'; run_case "$work_dir/norefs.yaml"
assert "item without refs exits 1" '[ "$rc" = "1" ] && echo "$err" | grep_all abilities'

mutate badid '.planned[0].id = "Video_Ack"'; run_case "$work_dir/badid.yaml"
assert "planned id not kebab case exits 1" '[ "$rc" = "1" ] && echo "$err" | grep_all "Video_Ack"'

mutate badlink '.sections.gotchas.items[0].planned = "no-such-id"'; run_case "$work_dir/badlink.yaml"
assert "gotcha planned link to a missing id exits 0 with a warning" '[ "$rc" = "0" ] && echo "$err" | grep_all -x "warning: gotchas\[0\] links missing plan item no-such-id"'

mutate badlinkcase '.sections.gotchas.items[0].planned = "No_Such"'; run_case "$work_dir/badlinkcase.yaml"
assert "gotcha planned link not kebab case exits 1" '[ "$rc" = "1" ] && echo "$err" | grep_all "No_Such"'

mutate badlinktype '.sections.gotchas.items[0].planned = 5'; run_case "$work_dir/badlinktype.yaml"
assert "gotcha planned link not a string exits 1" '[ "$rc" = "1" ] && echo "$err" | grep_all "gotchas\[0\]"'

sed 's/^verified_commit: .*/verified_commit: 1234567/' "$valid" > "$work_dir/numeric.yaml"; run_case "$work_dir/numeric.yaml"
assert "numeric verified_commit exits 1" '[ "$rc" = "1" ] && echo "$err" | grep_all verified_commit'

mutate badref '.sections.abilities.items[0].refs = ["app/x.py"]'; run_case "$work_dir/badref.yaml"
assert "bad ref form exits 1" '[ "$rc" = "1" ] && echo "$err" | grep_all "app/x.py"'

mutate crossrepo '.sections.consumers.items = [{"text": "web sends the tag.", "refs": ["acme-org/web@ca3a273:src/a.ts:22"]}]'; run_case "$work_dir/crossrepo.yaml"
assert "cross-repo ref form is accepted" '[ "$rc" = "0" ]'

words="$(printf 'w%s ' $(seq 1 26))"
mutate long ".sections.abilities.items[0].text = \"$words\""
rc=0; err="$(bash "$script" "$work_dir/long.yaml" 2>&1)" || rc=$?
assert "26-word item warns and exits 0" '[ "$rc" = "0" ] && echo "$err" | grep_all "warning: abilities\[0\] has 26 words"'

rc=0; bash "$script" "$work_dir/missing.yaml" >/dev/null 2>&1 || rc=$?
assert "missing file exits 2" '[ "$rc" = "2" ]'

filled="$work_dir/filled.yaml"
sed -e 's/{{app_name}}/example-service/g' -e 's/{{repo}}/example-org\/example-service/' \
  -e 's/{{base_branch}}/staging/' -e 's/{{org_kebab}}/example-org/' \
  -e 's/^summary: ""/summary: Does one thing./' "$repo_root/templates/contract.yaml" > "$filled"
run_case "$filled"
assert "template with placeholders filled is valid except empty verified_commit" '[ "$rc" = "0" ]'

fixture="$repo_root/tests/fixtures/contract/diagrams-block.yaml"
with_diagrams="$work_dir/with-diagrams.yaml"
cp "$valid" "$with_diagrams"; yq -i '. *= load("'"$fixture"'")' "$with_diagrams"
mutate_diagrams() {  # <name> <yq expression>; mutates a copy of the full fixture block
  yq "$2" "$with_diagrams" > "$work_dir/$1.yaml"; run_case "$work_dir/$1.yaml"
}
expect_error() {  # <label> <stderr text>
  expected_text="$2"
  assert "$1" '[ "$rc" = "1" ] && printf "%s\n" "$err" | grep_all -F -- "$expected_text"'
}

run_case "$with_diagrams"
assert "the full fixture block is valid" '[ "$rc" = "0" ] && [ -z "$err" ]'
mutate_diagrams nodiagrams 'del(.diagrams)'
assert "no diagrams key is valid" '[ "$rc" = "0" ]'
mutate_diagrams emptydiagrams '.diagrams = {}'
assert "diagrams: {} is valid" '[ "$rc" = "0" ]'
mutate_diagrams nulldiagrams '.diagrams = null'
assert "diagrams: null is valid" '[ "$rc" = "0" ]'

mutate_diagrams listdiagrams '.diagrams = []'
expect_error "diagrams that is a list fails" "diagrams must be a map: diagrams"
mutate_diagrams badid '.diagrams.flow.parts[0].id = "Bad_Id"'
expect_error "a bad id fails" "bad diagram id: diagrams.flow.parts[0]: Bad_Id"
mutate_diagrams dupid '.diagrams.flow.callers[0].id = "api"'
expect_error "a duplicate id fails" "duplicate diagram id: diagrams.flow.callers[0]: api"
mutate_diagrams unknownedge '.diagrams.flow.edges[0].from = "nobody"'
expect_error "an edge to an unknown id fails" "edge names an unknown id: diagrams.flow.edges[0]: nobody"
mutate_diagrams noparttouch '.diagrams.flow.edges[0].from = "other-svc" | .diagrams.flow.edges[0].to = "postgres"'
expect_error "an edge that touches no part fails" "edge touches no part: diagrams.flow.edges[0]"
mutate_diagrams callertostore '.diagrams.flow.edges[0].to = "postgres"'
assert "P3: a caller-to-store edge passes" '[ "$rc" = "0" ] && ! printf "%s\n" "$err" | grep_all -F "touches no part"'
mutate_diagrams storetocaller '.diagrams.flow.edges[0].from = "postgres" | .diagrams.flow.edges[0].to = "web-ui"'
expect_error "P3: a store-to-caller edge still touches no part" "edge touches no part: diagrams.flow.edges[0]"

mutate_diagrams partnorefs 'del(.diagrams.flow.parts[0].refs)'
expect_error "a part without refs fails" "diagram entry without refs: diagrams.flow.parts[0]"
mutate_diagrams edgenorefs 'del(.diagrams.flow.edges[0].refs)'
expect_error "an edge without refs fails" "diagram entry without refs: diagrams.flow.edges[0]"
mutate_diagrams stepnorefs 'del(.diagrams.sequences[0].steps[0].refs)'
expect_error "a step without refs fails" "diagram entry without refs: diagrams.sequences[0].steps[0]"
mutate_diagrams transitionnorefs 'del(.diagrams.states[0].transitions[0].refs)'
expect_error "a transition without refs fails" "diagram entry without refs: diagrams.states[0].transitions[0]"
mutate_diagrams wrongtypeflow '.diagrams.flow = ["x"]'
expect_error "wrong type flow fails" "diagrams.flow must be a map: diagrams.flow"
mutate_diagrams wrongtypearchitecture '.diagrams.architecture = "clean"'
expect_error "wrong type architecture fails" "diagrams.architecture must be a map: diagrams.architecture"
mutate_diagrams wrongtypeparts '.diagrams.flow.parts = "x"'
expect_error "wrong type parts fails" "diagrams.flow.parts must be a list: diagrams.flow.parts"
mutate_diagrams wrongtypecallers '.diagrams.flow.callers = "x"'
expect_error "wrong type callers fails" "diagrams.flow.callers must be a list: diagrams.flow.callers"
mutate_diagrams wrongtypedependencies '.diagrams.flow.dependencies = "x"'
expect_error "wrong type dependencies fails" "diagrams.flow.dependencies must be a list: diagrams.flow.dependencies"
mutate_diagrams wrongtypeedges '.diagrams.flow.edges = "x"'
expect_error "wrong type edges fails" "diagrams.flow.edges must be a list: diagrams.flow.edges"
mutate_diagrams wrongtypesequences '.diagrams.sequences = {"a": 1}'
expect_error "wrong type sequences fails" "diagrams.sequences must be a list: diagrams.sequences"
mutate_diagrams wrongtypestates '.diagrams.states = "x"'
expect_error "wrong type states fails" "diagrams.states must be a list: diagrams.states"
mutate_diagrams wrongtypelayers '.diagrams.architecture.layers = "x"'
expect_error "wrong type layers fails" "diagrams.architecture.layers must be a list: diagrams.architecture.layers"
mutate_diagrams wrongtypecomponents '.diagrams.architecture.layers[0].components = "x"'
expect_error "wrong type components fails" "diagrams.architecture.layers[0].components must be a list: diagrams.architecture.layers[0].components"
mutate_diagrams wrongtypeimplements '.diagrams.architecture.implements = "x"'
expect_error "wrong type implements fails" "diagrams.architecture.implements must be a list: diagrams.architecture.implements"
mutate_diagrams wrongtypesteps '.diagrams.sequences[0].steps = "x"'
expect_error "wrong type steps fails" "diagrams.sequences[0].steps must be a list: diagrams.sequences[0].steps"
mutate_diagrams wrongtypetransitions '.diagrams.states[0].transitions = "x"'
expect_error "wrong type transitions fails" "diagrams.states[0].transitions must be a list: diagrams.states[0].transitions"
mutate_diagrams wrongtypepartrefs '.diagrams.flow.parts[0].refs = "x"'
expect_error "wrong type partrefs fails" "diagrams.flow.parts[0].refs must be a list: diagrams.flow.parts[0].refs"
mutate_diagrams wrongtypecallerrefs '.diagrams.flow.callers[0].refs = "x"'
expect_error "wrong type callerrefs fails" "diagrams.flow.callers[0].refs must be a list: diagrams.flow.callers[0].refs"
mutate_diagrams wrongtypedependencyrefs '.diagrams.flow.dependencies[0].refs = "x"'
expect_error "wrong type dependencyrefs fails" "diagrams.flow.dependencies[0].refs must be a list: diagrams.flow.dependencies[0].refs"
mutate_diagrams componentnorefs 'del(.diagrams.architecture.layers[0].components[0].refs)'
expect_error "an architecture component without refs fails" "diagram entry without refs: diagrams.architecture.layers[0].components[0]"
mutate_diagrams callernorefs 'del(.diagrams.flow.callers[0].refs)'
assert "a caller without refs is valid" '[ "$rc" = "0" ]'

mutate_diagrams partnolabel 'del(.diagrams.flow.parts[0].label)'
expect_error "a part without a label fails" "diagram entry without label: diagrams.flow.parts[0]"
mutate_diagrams callernolabel 'del(.diagrams.flow.callers[0].label)'
expect_error "a caller without a label fails" "diagram entry without label: diagrams.flow.callers[0]"
mutate_diagrams depnolabel 'del(.diagrams.flow.dependencies[0].label)'
expect_error "a dependency without a label fails" "diagram entry without label: diagrams.flow.dependencies[0]"
mutate_diagrams stepnolabel 'del(.diagrams.sequences[0].steps[0].label)'
expect_error "a step without a label fails" "diagram entry without label: diagrams.sequences[0].steps[0]"
mutate_diagrams componentnolabel 'del(.diagrams.architecture.layers[0].components[0].label)'
expect_error "a component without a label fails" "diagram entry without label: diagrams.architecture.layers[0].components[0]"
mutate_diagrams edgenolabel 'del(.diagrams.flow.edges[0].label) | del(.diagrams.states[0].transitions[0].label)'
assert "edges and transitions need no label" '[ "$rc" = "0" ]'

mutate_diagrams nosteps '.diagrams.sequences[0].steps = []'
expect_error "a sequence without steps fails" "sequence without steps: diagrams.sequences[0]"
mutate_diagrams notransitions '.diagrams.states[0].transitions = []'
expect_error "a state lifecycle without transitions fails" "state lifecycle without transitions: diagrams.states[0]"
mutate_diagrams badinitial '.diagrams.states[0].initial = "gone"'
expect_error "initial that names no state fails" "initial names no state: diagrams.states[0]: gone"
mutate_diagrams badstyle '.diagrams.architecture.style = "onion"'
expect_error "a bad style fails" "bad architecture style: diagrams.architecture.style: onion"
mutate_diagrams badkind '.diagrams.architecture.layers[0].components[0].kind = "thing"'
expect_error "a bad component kind fails" "bad component kind: diagrams.architecture.layers[0].components[0]: thing"
mutate_diagrams badsibling '.diagrams.architecture.layers[0].sibling = "yes"'
expect_error "a string sibling flag fails" "bad sibling flag: diagrams.architecture.layers[0]: yes"
mutate_diagrams siblingtrue '.diagrams.architecture.layers[0].sibling = true | .diagrams.architecture.layers[1].sibling = false'
assert "boolean sibling flags pass" '[ "$rc" = "0" ]'
mutate_diagrams nosibling 'del(.diagrams.architecture.layers[0].sibling)'
assert "an absent sibling flag passes" '[ "$rc" = "0" ]'
mutate_diagrams badimplements '.diagrams.architecture.implements[0].port = "sql-store"'
expect_error "an implements pair with a wrong kind fails" "implements needs an adapter and a port: diagrams.architecture.implements[0]"
mutate_diagrams badrefform '.diagrams.flow.edges[0].refs = ["nofile"]'
expect_error "a bad ref form in a diagram fails" "bad ref form: diagrams.flow.edges[0]: nofile"

extra_parts="$(for n in $(seq 1 25); do printf '{"id": "extra-%s", "label": "x", "refs": ["a.go:1"]}, ' "$n"; done)"
mutate_diagrams manynodes ".diagrams.flow.parts += [${extra_parts%, }]"
assert "31 flow nodes only warn" '[ "$rc" = "0" ] && printf "%s\n" "$err" | grep_all -F "diagrams.flow has 31 nodes"'
mutate_diagrams longlabel '.diagrams.flow.parts[0].label = "01234567890123456789012345678901234567890"'
assert "a 41-character label only warns" '[ "$rc" = "0" ] && printf "%s\n" "$err" | grep_all -F "label has 41 characters"'

printf 'sections: [\n' > "$work_dir/broken.yaml"; run_case "$work_dir/broken.yaml"
assert "unreadable YAML exits 2, shows the yq reason, and names the file" '[ "$rc" = "2" ] && [[ "$err" == *"cannot read YAML: $work_dir/broken.yaml"* ]] && [ "$(printf "%s\n" "$err" | wc -l)" -ge 2 ]'

# The yq version is checked when the read fails: another yq gets the install hint, a v4 yq the YAML error.
mkdir -p "$work_dir/old-yq" "$work_dir/v4-yq"
printf '#!/bin/sh\n[ "$1" = --version ] && { echo "yq version 3.4.1"; exit 0; }\nexit 1\n' > "$work_dir/old-yq/yq"
printf '#!/bin/sh\n[ "$1" = --version ] && { echo "yq (https://github.com/mikefarah/yq/) version v4.54.3"; exit 0; }\nexit 1\n' > "$work_dir/v4-yq/yq"
chmod +x "$work_dir/old-yq/yq" "$work_dir/v4-yq/yq"
write_valid "$work_dir/yq-check.yaml"
old_yq_out="$(PATH="$work_dir/old-yq:$PATH" bash "$script" "$work_dir/yq-check.yaml" 2>&1)" && old_yq_rc=0 || old_yq_rc=$?
assert "another yq: exit 2 with the install hint" '[ "$old_yq_rc" = 2 ] && [[ "$old_yq_out" == *"needs mikefarah yq v4"* ]]'
v4_yq_out="$(PATH="$work_dir/v4-yq:$PATH" bash "$script" "$work_dir/yq-check.yaml" 2>&1)" && v4_yq_rc=0 || v4_yq_rc=$?
assert "a v4 yq that cannot read the file: exit 2, cannot read YAML" '[ "$v4_yq_rc" = 2 ] && [[ "$v4_yq_out" == *"cannot read YAML"* ]]'

finish
