#!/usr/bin/env python3
"""The only writer of work/state.json and of a pause job.json. The model reads these files and never edits them.

usage: task-state.py init <task_dir>
         Writes <task_dir>/state.json: size normal, no checks, and an empty handoff with the status of spec.md.
       task-state.py checks-from-plan <task_dir>
         Parses "## Verification plan" of spec.md into checks[] with ids c1, c2, ... in plan order. A check is a
         top-level "- " or "N. " line, as review-check.sh counts them. "- allowed skip:" lines are not checks.
         New form "- `name`: text. Pass: rule. Evidence: `file`.": the name is the first backtick text.
         Old form with no "`name`:" start: the name is the text up to the first ": ", or the whole line.
         In both forms, pass_rule is the text between "Pass:" and "Evidence:" (or empty), and evidence is each
         backtick token after "Evidence:" that has a dot and no space (bare words when there is no backtick).
         Each check starts with passes: false.
       task-state.py pass <task_dir> <id>
         Sets passes: true for one check and adds its id to handoff.done. It refuses when an evidence file is missing. It looks in the
         evidence_location of review.md (when that is an absolute folder), then in /tmp/wstack-evidence/<task_id>/.
         "<...>" in a file name matches any text. A review.md item counts when "## Findings" of review.md holds text.
       task-state.py size <task_dir> small|normal
         Sets size. Confirmation runs it after the spec is written: small takes the light path.
       task-state.py reset-passes <task_dir>
         Sets passes: false for every check and empties handoff.done. Verify runs it at the start of each Order and after a reset.
       task-state.py handoff <task_dir> [--stage S] [--next TEXT] [--blocker TEXT]... | [--clear-blockers]
                             [--done ID]... [--smoke-check ID] [--base-commit SHA]
         Changes the given handoff fields. --blocker and --done replace their lists, --clear-blockers empties
         blockers. --smoke-check must be an id in checks[]. It also sets updated_at, and files_touched from
         "git diff --name-only <base_commit>..HEAD" in workspace_cwd of spec.md.
       task-state.py good <task_dir>
         Sets last_good_commit to HEAD in workspace_cwd of spec.md. It refuses when the branch there is not
         task_branch of spec.md, so a later reset to last_good_commit stays on the task branch.
       task-state.py job <job_dir> --next TEXT [--task-dir DIR] [--blocker TEXT]... [--done ID]...
                         [--agent NAME]... [--shell TEXT]...
         Writes <job_dir>/job.json. With --task-dir, the task fields, done, and blockers come from that task's
         state.json, and --done or --blocker replace those lists.
         A session job (no --task-dir) sets task_id, task_dir, and the task fields of handoff to null.
       task-state.py check <file>
         Checks a file against templates/state.schema.json (job.json against $defs/job). Exit 1 names the field.
Each write checks the whole file against the schema before and after it writes, and writes atomically.
Exit codes: 0 ok, 1 a refused change or a bad file (stderr names the field and the fix), 2 bad call.
"""
import argparse
import datetime
import glob
import json
import os
import re
import subprocess
import sys
import tempfile

SCHEMA_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "templates", "state.schema.json")
EVIDENCE_ROOT = "/tmp/wstack-evidence"
TASK_FIELDS = ("stage", "base_commit", "last_good_commit", "smoke_check", "files_touched")
JSON_TYPES = {"object": dict, "array": list, "string": str, "boolean": bool, "null": type(None)}


class Refused(Exception):
    pass


def load_schema():
    with open(SCHEMA_PATH, encoding="utf-8") as schema_file:
        return json.load(schema_file)


def type_ok(value, type_name):
    if type_name == "integer":
        return isinstance(value, int) and not isinstance(value, bool)
    if type_name in ("string", "array", "object", "null"):
        return isinstance(value, JSON_TYPES[type_name])
    if type_name == "boolean":
        return isinstance(value, bool)
    raise Refused("schema: unknown type %s in %s" % (type_name, SCHEMA_PATH))


def schema_errors(value, rule, root, path):
    if "$ref" in rule:
        rule = root["$defs"][rule["$ref"].split("/")[-1]]
    type_names = rule["type"] if isinstance(rule.get("type"), list) else [rule.get("type")]
    if rule.get("type") and not any(type_ok(value, name) for name in type_names):
        return ["%s: is %s, needs %s" % (path, json.dumps(value), " or ".join(type_names))]
    if "enum" in rule and value not in rule["enum"]:
        return ["%s: %s is not one of %s" % (path, json.dumps(value), json.dumps(rule["enum"]))]
    errors = []
    if isinstance(value, dict):
        properties = rule.get("properties", {})
        errors += ["%s.%s: missing field" % (path, key) for key in rule.get("required", []) if key not in value]
        if rule.get("additionalProperties") is False:
            errors += ["%s.%s: extra field, the schema has no such key" % (path, key) for key in value if key not in properties]
        for key, item in value.items():
            if key in properties:
                errors += schema_errors(item, properties[key], root, "%s.%s" % (path, key))
    if isinstance(value, list) and "items" in rule:
        for index, item in enumerate(value):
            errors += schema_errors(item, rule["items"], root, "%s[%d]" % (path, index))
    return errors


def validate(document, file_path):
    root = load_schema()
    rule = root["$defs"]["job"] if os.path.basename(file_path) == "job.json" else root
    errors = schema_errors(document, rule, root, "$")
    if errors:
        rewrite_command = "job" if os.path.basename(file_path) == "job.json" else "init"
        raise Refused("%s does not match %s:\n  %s\nFix: only task-state.py writes this file. Undo the hand edit, "
                      "or run task-state.py %s again." % (file_path, SCHEMA_PATH, "\n  ".join(errors), rewrite_command))


def read_checked(file_path):
    if not os.path.isfile(file_path):
        raise Refused("no such file: %s. Fix: run task-state.py init <task_dir> first." % file_path)
    try:
        with open(file_path, encoding="utf-8") as state_file:
            document = json.load(state_file)
    except ValueError as error:  # handled: raised again as a named refusal
        raise Refused("%s is not valid JSON: %s. Fix: undo the hand edit." % (file_path, error))
    validate(document, file_path)
    return document


def write_checked(document, file_path):
    validate(document, file_path)
    fd, temp_path = tempfile.mkstemp(prefix=".state.", dir=os.path.dirname(os.path.abspath(file_path)))
    with os.fdopen(fd, "w", encoding="utf-8") as temp_file:
        json.dump(document, temp_file, indent=2)
        temp_file.write("\n")
    os.replace(temp_path, file_path)


def now_iso():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def frontmatter_value(md_path, key):
    if not os.path.isfile(md_path):
        return ""
    with open(md_path, encoding="utf-8") as md_file:
        lines = md_file.read().splitlines()
    if not lines or lines[0].strip() != "---":
        return ""
    for line in lines[1:]:
        if line.strip() == "---":
            break
        if line.startswith(key + ":"):
            return line[len(key) + 1:].strip()
    return ""


def section_lines(md_path, heading):
    """The non-blank, non-comment lines under "## <heading>", as review-check.sh section_lines reads them."""
    lines, inside = [], False
    with open(md_path, encoding="utf-8") as md_file:
        for line in md_file.read().splitlines():
            line = line.rstrip("\r")
            if line == "## " + heading:
                inside = True
                continue
            if line.startswith("## "):
                inside = False
            if inside and line.strip() and not re.match(r"^<!--.*-->$", line):
                lines.append(line)
    return lines


def git(workspace, *args):
    result = subprocess.run(["git", "-C", workspace] + list(args), capture_output=True, text=True)
    if result.returncode != 0:
        raise Refused("git %s failed in %s: %s. Fix: check workspace_cwd in spec.md and the commit."
                      % (" ".join(args), workspace, result.stderr.strip()))
    return result.stdout


def workspace_of(task_dir):
    workspace = frontmatter_value(os.path.join(task_dir, "spec.md"), "workspace_cwd")
    if not workspace or not os.path.isdir(workspace):
        raise Refused("spec.md has no workspace_cwd folder (%r). Fix: run launch-task.sh for this task." % workspace)
    return workspace


def empty_handoff(stage):
    return {"stage": stage, "base_commit": None, "last_good_commit": None, "smoke_check": None, "done": [],
            "next": "", "blockers": [], "files_touched": [], "updated_at": now_iso()}


def parse_plan_line(line):
    text = re.sub(r"^(- |[0-9]+\. )", "", line).strip()
    named = re.match(r"^`([^`]+)`:\s*(.*)$", text)
    if named:
        name, rest = named.group(1), named.group(2)
    else:
        name, _, rest = text.partition(": ")
    pass_rule, evidence_text = "", ""
    pass_match = re.search(r"\bPass:\s*(.*?)(?=\s*\bEvidence:|$)", rest)
    if pass_match:
        pass_rule = pass_match.group(1).strip()
    evidence_match = re.search(r"\bEvidence:\s*(.*)$", rest)
    if evidence_match:
        evidence_text = evidence_match.group(1)
    tokens = re.findall(r"`([^`]+)`", evidence_text) or evidence_text.split()
    evidence = [token.rstrip(".,;") for token in tokens if "." in token.rstrip(".,;") and " " not in token]
    return {"name": name.strip(), "pass_rule": pass_rule, "evidence": evidence, "passes": False}


def evidence_present(task_dir, file_name):
    review = os.path.join(task_dir, "review.md")
    if file_name == "review.md":
        return os.path.isfile(review) and bool(section_lines(review, "Findings"))
    task_id = frontmatter_value(review, "task_id") or frontmatter_value(os.path.join(task_dir, "spec.md"), "task_id")
    folders = []
    location = frontmatter_value(review, "evidence_location")
    if location.startswith("/") and os.path.isdir(location):
        folders.append(location)
    if task_id:
        folders.append(os.path.join(EVIDENCE_ROOT, task_id))
    pattern = re.sub(r"<[^>]*>", "*", glob.escape(file_name))
    return any(glob.glob(os.path.join(folder, pattern)) for folder in folders)


def command_init(args):
    state_path = os.path.join(args.task_dir, "state.json")
    if os.path.exists(state_path):
        raise Refused("%s already exists. Fix: use the other commands to change it." % state_path)
    stage = frontmatter_value(os.path.join(args.task_dir, "spec.md"), "status") or "drafting"
    write_checked({"schema": 1, "size": "normal", "checks": [], "handoff": empty_handoff(stage)}, state_path)


def command_checks_from_plan(args):
    state_path = os.path.join(args.task_dir, "state.json")
    state = read_checked(state_path)
    spec = os.path.join(args.task_dir, "spec.md")
    if not os.path.isfile(spec):
        raise Refused("no such file: %s. Fix: write the spec first." % spec)
    plan_lines = [line for line in section_lines(spec, "Verification plan")
                  if re.match(r"^(- |[0-9]+\. )", line) and not line.startswith("- allowed skip:")]
    checks = []
    for index, line in enumerate(plan_lines, start=1):
        check = parse_plan_line(line)
        checks.append(dict(id="c%d" % index, **check))
    write_checked(dict(state, checks=checks), state_path)
    for check in checks:
        print("%s %s" % (check["id"], check["name"]))


def command_pass(args):
    state_path = os.path.join(args.task_dir, "state.json")
    state = read_checked(state_path)
    matches = [check for check in state["checks"] if check["id"] == args.id]
    if not matches:
        raise Refused("no check %s in %s. Fix: use an id from checks[]." % (args.id, state_path))
    missing = [name for name in matches[0]["evidence"] if not evidence_present(args.task_dir, name)]
    if missing:
        raise Refused("check %s: evidence is missing: %s. Fix: save the evidence file in /tmp/wstack-evidence/"
                      "<task_id>/ (or write ## Findings in review.md), then run pass again." % (args.id, ", ".join(missing)))
    if not matches[0]["evidence"]:
        print("task-state: warning: check %s names no evidence file in the plan, so pass cannot prove one" % args.id,
              file=sys.stderr)
    checks = [dict(check, passes=True) if check["id"] == args.id else check for check in state["checks"]]
    done = state["handoff"]["done"] + ([] if args.id in state["handoff"]["done"] else [args.id])
    write_checked(dict(state, checks=checks, handoff=dict(state["handoff"], done=done)), state_path)


def command_size(args):
    state_path = os.path.join(args.task_dir, "state.json")
    write_checked(dict(read_checked(state_path), size=args.size), state_path)


def command_reset_passes(args):
    state_path = os.path.join(args.task_dir, "state.json")
    state = read_checked(state_path)
    write_checked(dict(state, checks=[dict(check, passes=False) for check in state["checks"]],
                       handoff=dict(state["handoff"], done=[])), state_path)


def command_handoff(args):
    state_path = os.path.join(args.task_dir, "state.json")
    state = read_checked(state_path)
    blockers = [] if args.clear_blockers else args.blocker
    changes = {"stage": args.stage, "next": args.next, "blockers": blockers, "done": args.done,
               "smoke_check": args.smoke_check, "base_commit": args.base_commit}
    given = {key: value for key, value in changes.items() if value is not None}
    if not given:
        raise Refused("handoff needs at least one field flag. Fix: pass --stage, --next, or another flag.")
    check_ids = [check["id"] for check in state["checks"]]
    if args.smoke_check is not None and args.smoke_check not in check_ids:
        raise Refused("smoke check %s is not an id in checks[] of %s (ids: %s). Fix: pass an id from checks[]."
                      % (args.smoke_check, state_path, ", ".join(check_ids) or "none"))
    handoff = dict(state["handoff"], updated_at=now_iso(), **given)
    if handoff["base_commit"]:
        diff = git(workspace_of(args.task_dir), "diff", "--name-only", "%s..HEAD" % handoff["base_commit"])
        handoff["files_touched"] = diff.splitlines()
    write_checked(dict(state, handoff=handoff), state_path)


def command_good(args):
    state_path = os.path.join(args.task_dir, "state.json")
    state = read_checked(state_path)
    workspace = workspace_of(args.task_dir)
    task_branch = frontmatter_value(os.path.join(args.task_dir, "spec.md"), "task_branch")
    current_branch = git(workspace, "rev-parse", "--abbrev-ref", "HEAD").strip()
    if not task_branch or current_branch != task_branch:
        raise Refused("good: %s is on branch %s, not on task_branch %r of spec.md. A reset to this commit would leave "
                      "the task branch. Fix: run git switch %s in %s, then run good again."
                      % (workspace, current_branch, task_branch, task_branch or "<task_branch>", workspace))
    head = git(workspace, "rev-parse", "HEAD").strip()
    write_checked(dict(state, handoff=dict(state["handoff"], last_good_commit=head, updated_at=now_iso())), state_path)
    print("last_good_commit: %s" % head)


def command_job(args):
    if not os.path.isdir(args.job_dir):
        raise Refused("no such folder: %s. Fix: make the job folder first." % args.job_dir)
    handoff = empty_handoff(None)
    task_id = task_dir = None
    if args.task_dir:
        task_dir = os.path.abspath(args.task_dir)
        task_handoff = read_checked(os.path.join(task_dir, "state.json"))["handoff"]
        handoff.update({key: task_handoff[key] for key in TASK_FIELDS + ("done", "blockers")})
        task_id = frontmatter_value(os.path.join(task_dir, "spec.md"), "task_id") or None
    handoff["next"] = args.next
    if args.blocker is not None:
        handoff["blockers"] = args.blocker
    if args.done is not None:
        handoff["done"] = args.done
    job = {"schema": 1, "task_id": task_id, "task_dir": task_dir, "handoff": handoff,
           "agents": args.agent or [], "shells": args.shell or []}
    write_checked(job, os.path.join(args.job_dir, "job.json"))


def command_check(args):
    read_checked(args.file)
    print("ok: %s" % args.file)


def main():
    parser = argparse.ArgumentParser(prog="task-state.py", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("init", "checks-from-plan", "reset-passes", "good"):
        commands.add_parser(name).add_argument("task_dir")
    pass_parser = commands.add_parser("pass")
    pass_parser.add_argument("task_dir")
    pass_parser.add_argument("id")
    size_parser = commands.add_parser("size")
    size_parser.add_argument("task_dir")
    size_parser.add_argument("size", choices=["small", "normal"])
    handoff_parser = commands.add_parser("handoff")
    handoff_parser.add_argument("task_dir")
    handoff_parser.add_argument("--stage")
    handoff_parser.add_argument("--next")
    blocker_flags = handoff_parser.add_mutually_exclusive_group()
    blocker_flags.add_argument("--blocker", action="append")
    blocker_flags.add_argument("--clear-blockers", action="store_true")
    handoff_parser.add_argument("--done", action="append")
    handoff_parser.add_argument("--smoke-check")
    handoff_parser.add_argument("--base-commit")
    job_parser = commands.add_parser("job")
    job_parser.add_argument("job_dir")
    job_parser.add_argument("--next", required=True)
    job_parser.add_argument("--task-dir")
    for flag in ("--blocker", "--done", "--agent", "--shell"):
        job_parser.add_argument(flag, action="append")
    commands.add_parser("check").add_argument("file")
    args = parser.parse_args()
    handlers = {"init": command_init, "checks-from-plan": command_checks_from_plan, "pass": command_pass,
                "reset-passes": command_reset_passes, "size": command_size, "handoff": command_handoff, "good": command_good,
                "job": command_job, "check": command_check}
    try:
        handlers[args.command](args)
    except Refused as error:  # handled: printed with the fix and turned into exit 1
        print("task-state: %s" % error, file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
