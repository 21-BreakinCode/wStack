#!/usr/bin/env python3
"""Stop hook: in a wStack task session with sleep or away on, a reply must not end by waiting for the user.

It blocks once when the last reply ends with a question or an offer while the task runs on its own.
It lets the stop through on any error, and always on the second pass (stop_hook_active).
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

SCRIPTS_DIR = Path(__file__).resolve().parent
STATUS_TIMEOUT_S = 10
# The statuses where the pipeline runs on its own. Every other status (the spec approval, a stop, the ship ask,
# the deliver approval, the audit of in-review) waits for the user, so the stop goes through.
RUNNING_STATUSES = {"drafting", "executing", "verifying"}
FENCED_BLOCK = re.compile(r"```.*?(```|$)", re.DOTALL)
TRAILING_DECORATION = "*_)]}\"'`」』）】 \t"
OFFER_EN = re.compile(
    r"\b(shall i|should i|want me to|would you like|do you want|let me know|say the word|ok to proceed|can i proceed)\b",
    re.IGNORECASE,
)
# 要我 and 需要我 count only at the start of a clause and not before 們, so 主要我 and 不需要我們 stay reports.
OFFER_ZH = re.compile(r"要不要|(?:^|[，,。；;：:\s])(?:需要我|要我)(?!們)|是否要|好嗎|可以嗎|請確認|請告訴我")


def ends_with_ask(message: str) -> bool:
    prose = FENCED_BLOCK.sub("", message)
    lines = [line.strip() for line in prose.splitlines() if line.strip()]
    if not lines or lines[-1].startswith("#"):  # a heading closes a section, it does not ask
        return False
    last_line = lines[-1]
    if last_line.rstrip(TRAILING_DECORATION).endswith(("?", "？")):
        return True
    return bool(OFFER_EN.search(last_line) or OFFER_ZH.search(last_line))


def task_status(vault: str, tasks_dir: str, task_id: str) -> str:
    task_root = Path(vault) / tasks_dir / task_id
    spec = task_root / "work" / "spec.md" if (task_root / "work").is_dir() else task_root / "spec.md"
    lines = spec.read_text(encoding="utf-8").splitlines()
    if not lines or lines[0].strip() != "---":
        return ""
    for line in lines[1:]:
        if line.strip() == "---":
            break
        if line.startswith("status:"):
            return line.split(":", 1)[1].strip().strip("\"'")
    return ""


def mode_status(cwd: str, session_id: str) -> dict:
    env = {**os.environ, "CLAUDE_CODE_SESSION_ID": session_id}
    run = subprocess.run(
        ["bash", str(SCRIPTS_DIR / "wstack-mode.sh"), "status"],
        cwd=cwd, env=env, capture_output=True, text=True, timeout=STATUS_TIMEOUT_S, check=True,
    )
    return dict(line.split(": ", 1) for line in run.stdout.splitlines() if ": " in line)


def log_error(message: str) -> None:
    """Append one line to ~/.wstack/errors.log, as scripts/lib/error_log.sh does. The band shows the count."""
    print(message, file=sys.stderr)
    stamp = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    log_dir = Path.home() / ".wstack"
    line = " ".join(message.splitlines())
    try:
        log_dir.mkdir(parents=True, exist_ok=True)
        log_file = log_dir / "errors.log"
        last = log_file.read_text(encoding="utf-8").splitlines()[-1:] if log_file.exists() else []
        if last and last[0].split(" ", 1)[-1] == line:  # the same error as the last line counts once, as lib/error_log.sh does
            return
        with open(log_file, "a", encoding="utf-8") as log:
            log.write(f"{stamp} {line}\n")
    except OSError as error:  # fail open: logging must not block; the stderr lines carry the error when the log cannot
        print(f"sleep_stop.py: cannot write {log_dir / 'errors.log'}: {error}", file=sys.stderr)


def block_reason(task_id: str) -> str:
    return (
        f"wStack sleep mode is on for task {task_id}, and this reply ends with a question or an offer. "
        'Do not wait for the user: decide by "sleep" in skills/start-task/references/decisions.md, '
        "log the row in sleep-decisions.md, and go on. If the step needs the user's own yes, "
        "append a stop item and set status to waiting-user first."
    )


def main() -> int:
    try:
        hook_input = json.load(sys.stdin)
        if not isinstance(hook_input, dict) or hook_input.get("stop_hook_active"):
            return 0
        if not ends_with_ask(hook_input.get("last_assistant_message") or ""):
            return 0
        status = mode_status(hook_input.get("cwd") or ".", hook_input.get("session_id") or "")
        if status.get("enforce") != "on":
            return 0
        task_id = status.get("task", "none")
        vault = os.environ.get("WSTACK_VAULT_PATH") or os.environ.get("CLAUDE_PLUGIN_OPTION_VAULT_PATH") or ""
        tasks_dir = os.environ.get("WSTACK_TASKS_DIR") or os.environ.get("CLAUDE_PLUGIN_OPTION_TASKS_DIR") or "Workflow/Tasks"
        if task_status(vault, tasks_dir, task_id) not in RUNNING_STATUSES:
            return 0
    except Exception as error:  # fail open: a broken hook must never trap the session, so it logs the error instead
        detail = getattr(error, "stderr", "") or ""
        reason = f"{type(error).__name__}: {error}" + (f" stderr: {detail.strip().splitlines()[-1]}" if detail.strip() else "")
        log_error(f"sleep_stop.py: let the stop through: {reason}")
        return 0
    print(json.dumps({"decision": "block", "reason": block_reason(task_id)}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
