#!/usr/bin/env python3
"""Risk contract: judgments and held steps in ~/.wstack/risk-contract.json. Run it through risk-record.sh and wstack-mode.sh."""
from __future__ import annotations

import hashlib
import json
import os
import signal
import sys
import time
from contextlib import contextmanager, suppress
from datetime import datetime, timezone
from pathlib import Path
from types import SimpleNamespace

LOCK_WAIT_S = 5
STALE_LOCK_S = 30
FIXED_LEVELS = {"queue": 2, "consent": 3}
REPORT_GROUPS = (("proceed", "Went on"), ("hold", "Held"), ("stop", "Stopped"))


class ContractError(ValueError):
    pass


def wstack_dir() -> Path:
    return Path(os.environ["HOME"]) / ".wstack"


def contract_path() -> Path:
    return wstack_dir() / "risk-contract.json"


def level_for(undo: str, reach: str) -> int:
    if undo == "no" or reach == "shared":
        return 3
    return {"others": 2, "self": 1, "local": 0}[reach]


def decision_for(source: str, level: int, queue_on: bool) -> str:
    if source == "night":
        return "proceed"
    if source == "queue":
        return "hold"
    if source == "consent" or level == 3:
        return "stop"
    return "hold" if queue_on and level == 2 else "proceed"


def queue_on(cwd: str) -> bool:
    """The queue_on of modes.sh: work_mode away, and scope team, in the wStack.yaml of cwd."""
    modes_sh = Path(__file__).resolve().parent / "modes.sh"
    import subprocess  # here, not at the top: only a lookup or a record needs it

    check = 'source "$1"; settings_dir="$2"; queue_on'
    return subprocess.run(["bash", "-c", check, "_", str(modes_sh), cwd], check=False).returncode == 0


def repository_top(cwd: str) -> str:
    import subprocess  # here, not at the top: only queue-count and report --cwd need it

    top = subprocess.run(["git", "-C", cwd, "rev-parse", "--show-toplevel"], capture_output=True, text=True, check=False)
    return os.path.realpath(top.stdout.strip()) if top.returncode == 0 and top.stdout.strip() else os.path.realpath(cwd)  # not in a repository: that folder is the top


def inside_repository(entry: dict, top: str) -> bool:
    entry_cwd = os.path.realpath(str(entry.get("cwd")))
    return entry_cwd == top or entry_cwd.startswith(top + os.sep)


def command_key(command: str) -> str:
    """The shell words of the command without the redirections that change no file (retro P9): an fd copy such as 2>&1
    or >&2, and a redirect to the null device. So a judgment still matches the step after 2>&1 is added. Any other
    redirect target stays, so a judgment of echo x never covers echo x > some/file. A digit word right before a dropped
    redirection counts as its file number. Text that shlex cannot read stays as it is."""
    import shlex
    import quiet_check  # here, not at the top: only a record or a lookup needs it

    try:
        tokens = list(quiet_check._tokens(command))
    except ValueError:  # expected: an unreadable command matches only its exact text
        return command
    words, index = [], 0
    while index < len(tokens):
        token, target = tokens[index], tokens[index + 1] if index + 1 < len(tokens) else ""
        redirect = ">" in token and set(token) <= set("<>&|")
        fd_copy = token in (">&", "<&") and (target.isdigit() or target == "-")
        if redirect and (fd_copy or target == "/dev/null"):
            if words and words[-1].isdigit():
                words.pop()
            index += 2
            continue
        words.append(token if token and set(token) <= quiet_check.SEPARATOR_CHARS else shlex.quote(token))
        index += 1
    return " ".join(words)


def command_sha(cwd: str, command: str) -> str:
    return hashlib.sha256(f"{os.path.realpath(cwd)}\n{command_key(command)}".encode("utf-8")).hexdigest()


def parse_time(text: str) -> datetime:
    parsed = datetime.fromisoformat(text.replace("Z", "+00:00"))  # Python 3.9 does not read the Z suffix
    return parsed if parsed.tzinfo else parsed.replace(tzinfo=timezone.utc)


def load() -> list:
    try:
        with open(contract_path(), encoding="utf-8") as handle:
            entries = json.load(handle)
    except FileNotFoundError:  # expected: no contract yet means no entries
        return []
    except ValueError as error:  # handled: re-raised as a ContractError that names the file
        raise ContractError(f"corrupt risk contract {contract_path()}: {error}") from error
    if not isinstance(entries, list) or not all(isinstance(entry, dict) for entry in entries):
        raise ContractError(f"corrupt risk contract {contract_path()}: not a JSON array of entries")
    return entries


@contextmanager
def _contract_lock():
    lock_dir = wstack_dir() / "risk-contract.lock"
    lock_dir.parent.mkdir(parents=True, exist_ok=True)
    previous_term = signal.signal(signal.SIGTERM, lambda signum, frame: sys.exit(128 + signum))  # so a TERM runs the finally
    deadline = time.monotonic() + LOCK_WAIT_S
    try:
        while True:
            try:
                lock_dir.mkdir()
                break
            except FileExistsError:  # expected: another writer holds the lock, wait below
                pass
            # shortcut: two writers that break one stale lock at the same moment can both get in; a stale lock needs a killed writer, so add an owner pid check if this shows up.
            with suppress(OSError):  # expected: another writer moved or removed the stale lock first
                if time.time() - lock_dir.stat().st_mtime > STALE_LOCK_S:
                    stale_name = f"{lock_dir}.stale-{os.getpid()}"
                    os.rename(lock_dir, stale_name)
                    os.rmdir(stale_name)
                    continue
            if time.monotonic() > deadline:
                raise ContractError(f"lock is busy: {lock_dir}. If no wStack step runs, remove the lock folder.")
            time.sleep(0.05)
        try:
            yield
        finally:
            lock_dir.rmdir()
    finally:
        signal.signal(signal.SIGTERM, previous_term)


def append(entry: dict) -> dict:
    stored = {
        "time": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        **entry,
        "command_sha": command_sha(entry["cwd"], entry["command"]),
    }
    with _contract_lock():
        try:
            entries = load() + [stored]
        except ContractError as error:  # handled: the bad file is kept for the user and named on stderr, and recording goes on
            aside = f"{contract_path()}.corrupt-{datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%SZ')}"
            os.replace(contract_path(), aside)
            print(f"risk-record: {error}. Moved it to {aside} and started a new contract.", file=sys.stderr)
            entries = [stored]
        import tempfile  # here, not at the top: only a record needs it

        fd, temp_name = tempfile.mkstemp(dir=str(wstack_dir()), prefix="risk-contract.")  # mkstemp makes it 0600
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as handle:
                json.dump(entries, handle, indent=2)
                handle.flush()
                os.fsync(handle.fileno())
            os.replace(temp_name, contract_path())
        except BaseException:  # expected: removes the temp file, then re-raises
            if os.path.exists(temp_name):
                os.unlink(temp_name)
            raise
    return stored


def lookup(cwd: str, command: str, max_age_s: int = 3600) -> dict | None:
    sha = command_sha(cwd, command)
    judgments = [e for e in load() if e.get("source") == "judge" and e.get("command_sha") == sha]
    if not judgments:
        return None
    newest = judgments[-1]  # the writer appends under a lock, so file order is write order
    age_s = (datetime.now(timezone.utc) - parse_time(str(newest.get("time")))).total_seconds()
    if age_s > max_age_s or newest.get("level") not in (0, 1, 2, 3):
        return None
    return {**newest, "decision": decision_for("judge", newest["level"], queue_on(cwd))}  # night can start after the judgment


def repository_folders(cwd: str) -> list:
    """The main worktree and every linked worktree of the repository of cwd. Outside a repository: cwd itself."""
    import subprocess  # here, not at the top: only queue-count needs it

    listing = subprocess.run(["git", "-C", cwd, "worktree", "list", "--porcelain"], capture_output=True, text=True, check=False)
    folders = [os.path.realpath(line[len("worktree "):]) for line in listing.stdout.splitlines() if line.startswith("worktree ")]
    return folders if listing.returncode == 0 and folders else [repository_top(cwd)]


def queue_count(cwd: str, since_epoch: int, handled: list = ()) -> int:
    """Holds since since_epoch in any worktree of the repository. A (folder, done file) pair of handled drops the holds
    of that folder up to the time of the done file: Deliver writes it when the user ships the queued steps."""
    folders = repository_folders(cwd)
    handled_until = [(os.path.realpath(folder), os.path.getmtime(done)) for folder, done in handled if os.path.exists(done)]
    count = 0
    for e in load():
        if e.get("decision") not in ("hold", "stop"):
            continue
        entry_time = parse_time(str(e.get("time"))).timestamp()
        if entry_time < since_epoch or not any(inside_repository(e, folder) for folder in folders):
            continue
        if any(inside_repository(e, folder) and entry_time <= until for folder, until in handled_until):
            continue
        count += 1
    return count


def report_md(since: str | None, cwd: str | None = None) -> str:
    entries = load()
    if cwd:
        top = repository_top(cwd)
        entries = [e for e in entries if inside_repository(e, top)]
    if since:
        start = parse_time(since)
        entries = [e for e in entries if parse_time(str(e.get("time"))) >= start]
    lines = ["# wStack risk report", ""] + ([f"Since {since}.", ""] if since else [])
    for decision, heading in REPORT_GROUPS:
        group = [
            f"- {e.get('time')} level {e.get('level')} {e.get('category')} ({e.get('source')}"
            + (f", task {e['task_id']}" if e.get("task_id") else "")
            + f"): `{e.get('command')}` in {e.get('cwd')}\n  - Reason: {e.get('reason')}"
            + (f"\n  - Undo: {e['undo_steps']}" if e.get("undo_steps") else "")
            for e in entries
            if e.get("decision") == decision
        ]
        lines += [f"## {heading}", ""] + (group or ["None."]) + [""]
    return "\n".join(lines)


def _record(args: argparse.Namespace) -> str:
    source = args.source
    level = FIXED_LEVELS.get(source)
    if level is None:
        level = level_for(args.undo or "yes", args.reach or "self") if source == "night" else level_for(args.undo, args.reach)
    decision = decision_for(source, level, queue_on(args.cwd) if source == "judge" else False)
    append({
        "source": source, "cwd": args.cwd, "command": args.command, "category": args.category,
        "undo": args.undo, "undo_steps": args.undo_steps, "reach": args.reach,
        "level": level, "decision": decision, "reason": args.reason, "task_id": args.task,
    })
    return f"{decision} level {level}"


def _parser() -> argparse.ArgumentParser:
    import argparse  # here, not at the top: its import costs about 7 ms, and the two calls in _fast_args skip it

    parser = argparse.ArgumentParser(prog="risk_contract.py")
    actions = parser.add_subparsers(dest="action", required=True)
    record = actions.add_parser("record")
    record.add_argument("--source", required=True, choices=["judge", "queue", "quiet", "consent", "night"])  # quiet only to name its replacement in main
    record.add_argument("--category", required=True)
    record.add_argument("--undo", choices=["yes", "no"])
    record.add_argument("--reach", choices=["local", "self", "others", "shared"])
    record.add_argument("--undo-steps")
    record.add_argument("--reason", required=True)
    record.add_argument("--task")
    lookup_parser = actions.add_parser("lookup")
    for step_parser in (record, lookup_parser):
        step_parser.add_argument("--cwd", required=True)
        step_parser.add_argument("--command")
        step_parser.add_argument("--command-file")
    report = actions.add_parser("report")
    report.add_argument("--since")
    report.add_argument("--cwd")
    queue_count_parser = actions.add_parser("queue-count")
    queue_count_parser.add_argument("--cwd", required=True)
    queue_count_parser.add_argument("--since", required=True, type=int)
    queue_count_parser.add_argument("--handled", nargs=2, action="append", default=[], metavar=("FOLDER", "DONE_FILE"))
    return parser


def _fast_args(argv: list[str]) -> SimpleNamespace | None:
    """The guard asks lookup for each judged step: it skips argparse."""
    # A value that starts with "-" goes to argparse, which refuses it, as before.
    if len(argv) == 5 and argv[0] == "lookup" and argv[1] == "--cwd" and argv[3] == "--command" \
            and os.path.isabs(argv[2]) and argv[4] and not argv[4].startswith("-"):
        return SimpleNamespace(action="lookup", cwd=argv[2], command=argv[4])
    return None


def main(argv: list[str]) -> int:
    args = _fast_args(argv)
    if args is None:
        parser = _parser()
        args = parser.parse_args(argv)
        if args.action == "record" and args.source == "quiet":
            parser.error("--source quiet is gone since 0.27.0: use --source queue")
        if args.action in ("record", "lookup"):
            if (args.command is None) == (args.command_file is None):
                parser.error("give exactly one of --command and --command-file")
            if args.command_file is not None:
                try:
                    with open(args.command_file, encoding="utf-8") as handle:
                        args.command = handle.read().rstrip("\n")
                except (OSError, UnicodeDecodeError) as error:  # handled: parser.error names the file and exits 2
                    parser.error(f"cannot read --command-file {args.command_file}: {error}")
            if not (os.path.isabs(args.cwd) and args.command):
                parser.error("--cwd must be an absolute folder and the command must not be empty")
        if args.action in ("report", "queue-count") and args.cwd and not os.path.isabs(args.cwd):
            parser.error("--cwd must be an absolute folder")
        if args.action == "record" and args.source == "judge" and None in (args.undo, args.reach, args.undo_steps):
            parser.error("--source judge needs --undo, --reach, and --undo-steps")
        if args.action == "report" and args.since:
            try:
                parse_time(args.since)
            except ValueError:  # handled: parser.error names the bad --since and exits 2
                parser.error(f"--since is not an ISO time: {args.since}")
    if args.action == "lookup":
        try:
            judgment = lookup(args.cwd, args.command)
        except ValueError as error:  # expected: a corrupt contract counts as no judgment; stderr names it and the guard logs it
            print(f"risk-record: {error}", file=sys.stderr)
            judgment = None
        print(judgment["decision"] if judgment else "none")
        return 0
    try:
        if args.action == "record":
            print(_record(args))
        elif args.action == "report":
            print(report_md(args.since, args.cwd))
        elif args.action == "queue-count":
            print(queue_count(args.cwd, args.since, args.handled))
    except ContractError as error:  # handled: printed to stderr, exit 1
        print(f"risk-record: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
