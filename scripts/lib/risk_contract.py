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
FIXED_LEVELS = {"quiet": 2, "consent": 3}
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


def decision_for(source: str, level: int, quiet: bool) -> str:
    if source == "quiet":
        return "hold"
    if source == "consent" or level == 3:
        return "stop"
    return "hold" if quiet and level == 2 else "proceed"


def quiet_on(cwd: str) -> bool:
    """The quiet_on of modes.sh: the ~/.wstack/quiet flag, or dev_mode only_local in the wStack.yaml of cwd."""
    modes_sh = Path(__file__).resolve().parent / "modes.sh"
    import subprocess  # here, not at the top: only a lookup or a record needs it

    check = 'source "$1"; settings_dir="$2"; quiet_on'
    return subprocess.run(["bash", "-c", check, "_", str(modes_sh), cwd], check=False).returncode == 0


def command_sha(cwd: str, command: str) -> str:
    return hashlib.sha256(f"{os.path.realpath(cwd)}\n{command}".encode("utf-8")).hexdigest()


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
    return {**newest, "decision": decision_for("judge", newest["level"], quiet_on(cwd))}  # quiet mode can turn on after the judgment


def report_md(since: str | None) -> str:
    entries = load()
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
    level = FIXED_LEVELS.get(args.source)
    if level is None:
        level = level_for(args.undo, args.reach)
    decision = decision_for(args.source, level, quiet_on(args.cwd))
    append({
        "source": args.source, "cwd": args.cwd, "command": args.command, "category": args.category,
        "undo": args.undo, "undo_steps": args.undo_steps, "reach": args.reach,
        "level": level, "decision": decision, "reason": args.reason, "task_id": args.task,
    })
    return f"{decision} level {level}"


def _parser() -> argparse.ArgumentParser:
    import argparse  # here, not at the top: its import costs about 7 ms, and the two calls in _fast_args skip it

    parser = argparse.ArgumentParser(prog="risk_contract.py")
    actions = parser.add_subparsers(dest="action", required=True)
    record = actions.add_parser("record")
    record.add_argument("--source", required=True, choices=["judge", "quiet", "consent"])
    record.add_argument("--category", required=True)
    record.add_argument("--undo", choices=["yes", "no"])
    record.add_argument("--reach", choices=["local", "self", "others", "shared"])
    record.add_argument("--undo-steps")
    record.add_argument("--reason", required=True)
    record.add_argument("--task")
    lookup_parser = actions.add_parser("lookup")
    for step_parser in (record, lookup_parser):
        step_parser.add_argument("--cwd", required=True)
        step_parser.add_argument("--command", required=True)
    actions.add_parser("report").add_argument("--since")
    actions.add_parser("held-count")
    return parser


def _fast_args(argv: list[str]) -> SimpleNamespace | None:
    """The band asks held-count each turn, and the guard asks lookup for each judged step: both skip argparse."""
    if argv == ["held-count"]:
        return SimpleNamespace(action="held-count")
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
        if args.action in ("record", "lookup") and not (os.path.isabs(args.cwd) and args.command):
            parser.error("--cwd must be an absolute folder and --command must not be empty")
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
            print(report_md(args.since))
        else:
            print(sum(1 for e in load() if e.get("decision") in ("hold", "stop")))
    except ContractError as error:  # handled: printed to stderr, exit 1
        print(f"risk-record: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
