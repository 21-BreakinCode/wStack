#!/usr/bin/env python3
"""The host steps of stack-up.sh (spec sections 7 to 10): the hard checks before start (ruling R59, checks 3 to 8),
the files under the state folder (R61), ports.json (R64), and the plan status (R65, R66). Standard library only.
Its inputs hold key paths, refs, and markers, never a rendered value, so no line it prints holds one."""
from __future__ import annotations

import json
import os
import re
import shutil
import shlex
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from stack_compose import (cdn_bucket, compose_names, corefile, duplicate_services, infra_compose,  # noqa: E402
                           recorder_ports, service_env, slice_compose)
from stack_coverage import COMPOSE_KEY, compose_hashes, current_tree_ids  # noqa: E402
from stack_gate import NEEDS_REAL, UNCLASSIFIED, classify  # noqa: E402
from stack_records import subs_approved  # noqa: E402
from stack_state import STACK_ID, index_add, load_json, state_dir, write_json_atomic  # noqa: E402
from stack_table import (STACK_DIR, BadCall, _deny_list, _load_object, _read_slice,  # noqa: E402
                         _tree_and_branch, _vault_paths, build_rows, table_sha)

USAGE = """usage: stack_up.py check <stack id>
       stack_up.py gate <stack id> [--static]   (the key gate on keys.json or keys-static.json; exit 1 on a stop)
       stack_up.py files <stack id>
       stack_up.py ports <stack id>   (docker compose ps --format json on stdin)
       stack_up.py mark <stack id> up|down
       stack_up.py lint <stack id>    (warns when a slice command does not run the image CMD)"""
REGISTRY_ROW = "image registry: "
UNRESOLVED_ROWS = (REGISTRY_ROW + "unresolved:", REGISTRY_ROW + "unknown:")
NOT_PINNED = "image not pinned"
GATE_STOPS = (("unclassified", UNCLASSIFIED), ("needs_real", NEEDS_REAL),
              ("malformed", "malformed stack.yaml entry"))
PUBLIC_REGISTRY = "docker.io"  # public pulls work without a login
GCLOUD_REGISTRY = re.compile(r".*-docker\.pkg\.dev|gcr\.io|.*\.gcr\.io")
URL_PREFIX = "WSTACK_URL_"
# ${WSTACK_URL_ or $WSTACK_URL_ after an odd run of dollar signs. Each $$ pair is an escape, which a shell in the
# container expands from its environment.
URL_INTERPOLATION = re.compile(r"(?<!\$)(?:\$\$)*\$\{?" + URL_PREFIX)
ENV_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")


def _plan(stack_id: str) -> tuple:
    """(state folder, plan) of one stack."""
    if not STACK_ID.fullmatch(stack_id):
        raise BadCall(f"bad stack id: {stack_id}")
    folder = str(state_dir(stack_id))
    return folder, _load_object(os.path.join(folder, "plan.json"), "stack-plan.sh")


def _gate_lines(plan: dict, keys: dict, slices: dict) -> tuple:
    """(stop lines, note lines) of the key gate (spec section 7). A stale entry is a note, not a stop."""
    results = {app: classify(keys.get(app) or {}, ((slices.get(app) or {}).get("stack") or {}).get("keys") or {})
               for app in sorted(plan.get("services") or {})}
    stops = [f"{app}: {text}: {label}" for app, result in results.items()
             for kind, text in GATE_STOPS for label in result[kind]]
    notes = [f"{app}: note: stack.yaml entry matches no rendered key: {label}"
             for app, result in results.items() for label in result["stale_entries"]]
    return stops, notes


def _table_lines(stack_id: str, rows: list) -> list:
    """The table approval (spec section 8, gate step 6), then each row that cannot start."""
    sha = table_sha(stack_id, False)
    approval = [] if subs_approved(stack_id, sha) else [
        f"the substitution table {sha} is not approved: run stack_table.py write {stack_id}, "
        f"then stack-confirm-subs.sh {stack_id} {sha}"]
    not_pinned = [f"table row {row['service']}: {row['resource']}: {NOT_PINNED}"
                  for row in rows if NOT_PINNED in row["substitute"]]
    unresolved = [f"table row {row['service']}: {row['resource']}"
                  for row in rows if row["resource"].startswith(UNRESOLVED_ROWS)]
    return approval + not_pinned + unresolved


def _credential_lines(rows: list) -> list:
    """A line for each registry host of the table with no credHelpers or auths entry (spec section 10)."""
    config_dir = os.environ.get("DOCKER_CONFIG") or os.path.join(os.environ["HOME"], ".docker")
    config = load_json(os.path.join(config_dir, "config.json"), {})
    entries = list(config.get("credHelpers") or {}) + list(config.get("auths") or {})
    known = {re.sub(r"^https?://", "", name).split("/")[0] for name in entries}
    hosts = {row["resource"][len(REGISTRY_ROW):] for row in rows if row["resource"].startswith(REGISTRY_ROW)}
    return [f"no Docker credential for {host}: run "
            + (f"gcloud auth configure-docker {host}" if GCLOUD_REGISTRY.fullmatch(host) else f"docker login {host}")
            for host in sorted(hosts - known - {PUBLIC_REGISTRY})]


def _render_lines(stack_id: str) -> list:
    """A line when the render volume or a running holder container is missing. The tmpfs files are gone once no
    container mounts the volume (spike S-a), so a stopped holder means no render."""
    volume = subprocess.run(["docker", "volume", "inspect", compose_names(stack_id)["volume"]], capture_output=True)
    holder = subprocess.run(["docker", "inspect", "-f", "{{.State.Running}}", compose_names(stack_id)["holder"]],
                            capture_output=True, text=True)
    if volume.returncode == 0 and holder.returncode == 0 and holder.stdout.strip() == "true":
        return []
    return [f"no render for stack {stack_id}: run stack-render.sh {stack_id} first"]


def _url_lines(slices: dict) -> list:
    """A line for each slice compose.yml that interpolates WSTACK_URL_*. Compose has one value per project, but each
    calling app has its own recorder port (Task 17 report, concern 3)."""
    paths = {app: Path(slice_["dir"], "compose.yml") for app, slice_ in slices.items() if slice_["dir"]}
    return [f"{app}: compose.yml uses ${{{URL_PREFIX}...}}: read it from the service environment"
            for app, path in sorted(paths.items())
            if path.is_file() and URL_INTERPOLATION.search(path.read_text(encoding="utf-8", errors="replace"))]


def _check_lines(stack_id: str, plan: dict, keys: dict, slices: dict):
    """Yield the stop lines of each hard check in the order of ruling R59. The caller stops at the first lines."""
    stops, notes = _gate_lines(plan, keys, slices)
    if notes:
        print("\n".join(notes))
    yield stops
    catalog = load_json(os.path.join(STACK_DIR, "gap-catalog.json"), {})
    infra_images = load_json(os.path.join(STACK_DIR, "images.json"), {})
    rows = build_rows(plan, keys, slices, catalog, _deny_list(plan, slices), _vault_paths(keys), infra_images)
    yield _table_lines(stack_id, rows)
    cdn_bucket(slices)  # two different buckets stop here with a ValueError line
    yield duplicate_services(slices)
    yield _credential_lines(rows)
    yield _render_lines(stack_id)
    yield _url_lines(slices)


def check(stack_id: str) -> int:
    folder, plan = _plan(stack_id)
    keys = _load_object(os.path.join(folder, "keys.json"), f"stack-render.sh {stack_id}")
    slices = {app: _read_slice(service) for app, service in sorted((plan.get("services") or {}).items())}
    for lines in _check_lines(stack_id, plan, keys, slices):
        if lines:
            print("\n".join(lines))
            return 3
    return 0


def gate(stack_id: str, static: bool) -> int:
    """The key gate alone, right after a render and before its table is offered (spec section 7): the notes, then
    each stop line. Exit 1 when the gate stops."""
    folder, plan = _plan(stack_id)
    keys_name, render_call = ("keys-static.json", f"stack-render.sh {stack_id} --static") if static \
        else ("keys.json", f"stack-render.sh {stack_id}")
    keys = _load_object(os.path.join(folder, keys_name), render_call)
    slices = {app: _read_slice(service) for app, service in sorted((plan.get("services") or {}).items())}
    stops, notes = _gate_lines(plan, keys, slices)
    for line in notes + stops:
        print(line)
    return 1 if stops else 0


def _environment_map(environment) -> dict:
    """A compose environment as a map. A list item with no = passes the value through from the shell."""
    if isinstance(environment, dict):
        return environment
    return {name: (value if equals else None)
            for name, equals, value in (str(item).partition("=") for item in environment or [])}


def _build_secret_names(compose: dict) -> set:
    """The top-level secret names that a service's build.secrets lists, as a string or as a {"source": ...} item.
    A secret that only a running service mounts is no build secret (ruling R142)."""
    items = [item for service in compose["services"].values() if isinstance(service.get("build"), dict)
             for item in service["build"].get("secrets") or []]
    return {str(item.get("source")) if isinstance(item, dict) else str(item) for item in items}


def files(stack_id: str) -> int:
    """Write resolver/Corefile, compose/infra.json, compose/<app>.json, compose/env, compose/secret-env-names
    (ruling R61), and built.json (ruling R143). compose/env holds the wStack values that no app differs in, for the
    compose process environment (ruling R62). compose/secret-env-names holds the variable names, never the values, that a top-level
    secrets.<name>.environment entry that a build.secrets item uses names: compose reads a build secret from its own environment (R119)."""
    folder, plan = _plan(stack_id)
    slices = {app: _read_slice(service) for app, service in sorted((plan.get("services") or {}).items())}
    composes = {app: slice_compose(stack_id, app, slice_["compose"], slice_["dir"]) for app, slice_ in slices.items()}
    secret_env_names = sorted({str(secret["environment"]) for compose in composes.values()
                               for secret_name in _build_secret_names(compose)
                               for secret in [(compose.get("secrets") or {}).get(secret_name)]
                               if isinstance(secret, dict) and secret.get("environment")})
    bad_names = [name for name in secret_env_names if not ENV_NAME.fullmatch(name)]
    if bad_names:
        raise ValueError(f"compose.yml: a secret environment is not a variable name: {', '.join(bad_names)}")
    edges = plan.get("edges") or []
    ports, cdn = recorder_ports(edges, slices), bool(cdn_bucket(slices))
    os.makedirs(os.path.join(folder, "resolver"), exist_ok=True)
    Path(folder, "resolver", "Corefile").write_text(corefile(_deny_list(plan, slices)), encoding="utf-8")
    compose_dir = os.path.join(folder, "compose")
    shutil.rmtree(compose_dir, ignore_errors=True)  # the file of an app that left the plan must not start
    images = load_json(os.path.join(STACK_DIR, "images.json"), {})
    write_json_atomic(os.path.join(compose_dir, "infra.json"), infra_compose(plan, images, edges, slices))
    for app, compose in composes.items():
        variables = service_env(plan, app, ports, cdn)
        services = {name: {**service, "environment": {**_environment_map(service.get("environment")), **variables}}
                    for name, service in compose["services"].items()}
        write_json_atomic(os.path.join(compose_dir, f"{app}.json"), {**compose, "services": services})
    shared = {name: value for name, value in service_env(plan, "", ports, cdn).items() if not name.startswith(URL_PREFIX)}
    Path(compose_dir, "env").write_text("".join(f"{name}={value}\n" for name, value in sorted(shared.items())),
                                        encoding="utf-8")
    Path(compose_dir, "secret-env-names").write_text("".join(f"{name}\n" for name in secret_env_names),
                                                     encoding="utf-8")
    # before the build, so an edit while it builds also shows as a change at stack-run.sh check 1 (ruling R143)
    built = {**current_tree_ids(plan), COMPOSE_KEY: compose_hashes(plan)}
    write_json_atomic(os.path.join(folder, "built.json"), built)
    print(f"stack-up: wrote the resolver Corefile, {len(slices) + 1} compose files, and built.json")
    return 0


def ports(stack_id: str, ps_text: str) -> int:
    """Write ports.json, {"<compose service>": {"<container port>": <host port>}}, from docker compose ps --format
    json: one JSON object per line, or one JSON list from Compose before 2.21."""
    folder = _plan(stack_id)[0]
    text = ps_text.strip()
    entries = json.loads(text) if text.startswith("[") else [json.loads(line) for line in text.splitlines()
                                                             if line.strip()]
    published = {entry["Service"]: {str(port["TargetPort"]): port["PublishedPort"]
                                    for port in entry.get("Publishers") or [] if port.get("PublishedPort")}
                 for entry in entries}
    published = {service: service_ports for service, service_ports in published.items() if service_ports}
    write_json_atomic(os.path.join(folder, "ports.json"), published)
    print(f"stack-up: wrote ports.json for {len(published)} services")
    return 0


SHELLS = ("sh", "bash", "/bin/sh", "/bin/bash")  # [<shell>, "-c", <script>] is a shell-form CMD


def command_skips_image_cmd(image_config: dict, slice_service: dict):
    """The image CMD text when the slice command and entrypoint text lacks it, else None. A shell-form CMD is
    ["/bin/sh", "-c", "<text>"]: its text is <text>. Whitespace runs collapse before the comparison. A service with
    the label wstack.cmd=own runs its own command on purpose, for example a worker or an init container."""
    labels = slice_service.get("labels") or {}
    if isinstance(labels, list):
        labels = dict(str(label).partition("=")[::2] for label in labels)
    if str(labels.get("wstack.cmd", "")) == "own":
        return None
    cmd = image_config.get("Cmd") or []
    shell_form = len(cmd) == 3 and cmd[0] in SHELLS and cmd[1] == "-c"
    cmd_text = cmd[2] if shell_form else " ".join(cmd)
    cmd_text = " ".join(cmd_text.split())
    slice_words = [str(word) for key in ("entrypoint", "command") for word in (
        [slice_service[key]] if isinstance(slice_service.get(key), str) else slice_service.get(key) or [])]
    if not cmd_text or cmd_text in " ".join(" ".join(slice_words).split()):
        return None
    cmd_tokens = _shell_tokens([cmd_text]) if shell_form else [str(word) for word in cmd]
    slice_tokens = _shell_tokens(slice_words)
    if cmd_tokens and slice_tokens and any(slice_tokens[start:start + len(cmd_tokens)] == cmd_tokens
                                           for start in range(len(slice_tokens) - len(cmd_tokens) + 1)):
        return None
    return cmd_text


def _shell_tokens(words: list) -> list:
    """The shell tokens of each word, so ["gunicorn", "app:create()"] and "gunicorn 'app:create()'" compare equal.
    A word that shlex cannot split (an open quote) gives no tokens, so the text comparison above decides."""
    try:
        return [token for word in words for token in shlex.split(word)]
    except ValueError:  # expected: an unsplittable word gives no tokens, the text comparison decides
        return []


def command_lint(stack_id: str) -> int:
    """Print one warning line for each built slice service whose command or entrypoint does not run the image CMD. It
    never fails the start. One docker image inspect call reads every image."""
    folder = _plan(stack_id)[0]
    candidates = {}  # image -> (app, service name, compose service)
    for path in sorted(Path(folder, "compose").glob("*.json")):
        if path.stem == "infra":
            continue
        for name, service in load_json(str(path), {}).get("services", {}).items():
            if service.get("build") and service.get("image") and (service.get("command") or service.get("entrypoint")):
                candidates[service["image"]] = (path.stem, name, service)
    if not candidates:
        return 0
    inspected = subprocess.run(["docker", "image", "inspect", *candidates], capture_output=True, text=True)
    try:
        images = json.loads(inspected.stdout)
    except ValueError:  # expected: no image inspect output means nothing to lint (a warning only)
        return 0
    for image in images:
        for tag in image.get("RepoTags") or []:
            app, name, service = candidates.get(tag) or candidates.get(tag.removesuffix(":latest")) or (None,) * 3
            cmd_text = service and command_skips_image_cmd(image.get("Config") or {}, service)
            if cmd_text:
                print(f"stack-up: {app}/{name}: the slice command does not run the image CMD: {cmd_text}")
    return 0


def mark(stack_id: str, status: str) -> int:
    """Set the status. For up, then add each service repo with its chosen branch to index.json (ruling R65). The
    status comes first, so a failed status write leaves no index entry for a stack that is not up (ruling R122).
    --down keeps the index entries, so the pre-push hook still checks the stack. Only --forget removes them (R160)."""
    folder, plan = _plan(stack_id)
    write_json_atomic(os.path.join(folder, "plan.json"), {**plan, "status": status})
    if status == "up":
        for service in (plan.get("services") or {}).values():
            if (service or {}).get("common_dir"):
                index_add(service["common_dir"], stack_id, _tree_and_branch(service)[1])
    return 0


def main(argv: list) -> int:
    commands = {("check", 2): lambda: check(argv[1]), ("files", 2): lambda: files(argv[1]),
                ("ports", 2): lambda: ports(argv[1], sys.stdin.read()),
                ("lint", 2): lambda: command_lint(argv[1]), ("gate", 2): lambda: gate(argv[1], False)}
    if len(argv) == 3 and argv[0] == "gate" and argv[2] == "--static":
        commands[("gate", 3)] = lambda: gate(argv[1], True)
    if len(argv) == 3 and argv[0] == "mark" and argv[2] in ("up", "down"):
        commands[("mark", 3)] = lambda: mark(argv[1], argv[2])
    command = commands.get((argv[0] if argv else "", len(argv)))
    if command is None:
        print(USAGE, file=sys.stderr)
        return 2
    try:
        return command()
    except BadCall as error:  # expected: printed to stderr, exit 2
        print(f"stack-up: {error}", file=sys.stderr)
        return 2
    except ValueError as error:  # expected: a yq error in a slice, an infra service name in a slice, a bad deny list host
        print(f"stack-up: {error}")
        return 3


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
