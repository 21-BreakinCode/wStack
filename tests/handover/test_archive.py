"""Self-check for archive planning: python3 tests/handover/test_archive.py"""
import os
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
from handover.archive import archive_tags, plan_archive  # noqa: E402
from handover.discover import OrgUnresolved  # noqa: E402

# every tag is wrapped, status/archived is added unprefixed
assert archive_tags(["type/handover", "project/acme/team-domain"]) == [
    "archived/type/handover", "archived/project/acme/team-domain", "status/archived",
]

# a note already carrying status/archived is not double-prefixed, and the
# state tag stays unwrapped
assert archive_tags(["type/handover", "status/archived"]) == [
    "archived/type/handover", "status/archived",
]

# an already-archived tag is left alone
assert archive_tags(["archived/type/handover", "status/archived"]) == [
    "archived/type/handover", "status/archived",
]

plan = plan_archive(
    "01Project/Acme/Services/team-domain/handover/team-domain__2026-09-21-x.md",
    Path("/vault"),
)
assert plan["org"] == "Acme", plan
assert plan["destination"] == Path("/vault/04Archive/Acme"), plan
assert plan["filename"] == "team-domain__2026-09-21-x.md", plan
assert plan["move_to"] == Path("04Archive/Acme/team-domain__2026-09-21-x.md"), plan

# the command passes the vault as a string, and a real vault path can hold a dot
dotted = plan_archive("01Project/Acme/x/handover/a.md", "/Users/first.last/vault")
assert dotted["move_to"] == Path("04Archive/Acme/a.md"), dotted

plan = plan_archive("01Project/Acme/Services/x/handover/note.md", "/Users/first.last/Vault")
assert plan["destination"] == Path("/Users/first.last/Vault/04Archive/Acme")
assert plan["move_to"] == Path("04Archive/Acme/note.md")

try:
    plan_archive("02Area/Journal/2026-09-26.md", Path("/vault"))
    raise AssertionError("expected OrgUnresolved")
except OrgUnresolved:
    pass

# command line: a fake Obsidian CLI in a temp vault, never a real one
SCRIPT = Path(__file__).resolve().parents[2] / "scripts" / "handover" / "archive.py"
with tempfile.TemporaryDirectory() as work:
    vault = Path(work) / "vault"
    source = "01Project/Acme/Services/widget/handover/widget__x.md"
    (vault / source).parent.mkdir(parents=True)
    (vault / source).write_text("---\ntags:\n  - type/handover\n  - project/acme\nstatus: active\n---\nbody\n")
    fake = Path(work) / "fake-obsidian"
    fake.write_text('#!/usr/bin/env bash\n'
                    '[ "${FAKE_FAIL:-}" = 1 ] && { echo "Error: File not found"; exit 0; }\n'
                    '[ "${FAKE_SILENT:-}" = 1 ] && exit 0\n'
                    'case "$2" in path=*) from="${2#path=}" ;; *) echo "Error: no path= argument"; exit 0 ;; esac\n'
                    'to="${3#to=}"; mv "$FAKE_VAULT/${FAKE_MOVES:-$from}" "$FAKE_VAULT/$to"; echo "Moved: $from"\n')
    fake.chmod(0o755)
    env = dict(os.environ, WSTACK_OBSIDIAN_BIN=str(fake), FAKE_VAULT=str(vault), FAKE_SOURCE=source)

    def run(*args, **extra):
        return subprocess.run([sys.executable, str(SCRIPT), *args], capture_output=True, text=True, env=dict(env, **extra))

    failed = run("--vault", str(vault), source, FAKE_FAIL="1")
    assert failed.returncode == 1 and "Error: File not found" in failed.stdout + failed.stderr, failed
    assert (vault / source).exists(), "a failed move leaves the file alone"

    # RK7b: a move that does not land writes nothing, so no copy appears and no other note loses its text
    silent = run("--vault", str(vault), source, FAKE_SILENT="1")
    assert silent.returncode == 1 and "Moved:" not in silent.stdout, silent
    assert (vault / source).exists() and not (vault / "04Archive/Acme/widget__x.md").exists(), "no copy after a silent move"
    other = "01Project/Acme/Services/widget/handover/other/widget__x.md"
    (vault / other).parent.mkdir(parents=True)
    (vault / other).write_text("---\ntags: [other]\n---\nother text\n")
    wrong = run("--vault", str(vault), source, FAKE_MOVES=other)
    assert wrong.returncode == 1 and "nothing is written" in wrong.stdout, wrong
    assert (vault / "04Archive/Acme/widget__x.md").read_text() == "---\ntags: [other]\n---\nother text\n", "other note kept"
    assert (vault / source).exists(), "the source stays after a wrong move"
    os.rename(vault / "04Archive/Acme/widget__x.md", vault / other)

    outside = run("--vault", str(vault), "../elsewhere.md")
    assert outside.returncode == 1 and "outside the vault" in outside.stdout + outside.stderr, outside
    assert run("--vault", str(vault)).returncode == 2

    done = run("--vault", str(vault), source)
    assert done.returncode == 0, done
    text = (vault / "04Archive/Acme/widget__x.md").read_text()
    assert "  - archived/type/handover" in text and "  - status/archived" in text, text
    assert "status: active" not in text and text.endswith("body\n"), text

    # refused before any move: no frontmatter, a scalar tags value
    for name, body in (("plain", "no frontmatter\n"), ("scalar", "---\ntags: a\n---\nx\n")):
        path = "01Project/Acme/Services/widget/handover/" + name + ".md"
        (vault / path).write_text(body)
        refused = run("--vault", str(vault), path, FAKE_SOURCE=path)
        assert refused.returncode == 1 and name + ".md: failed" in refused.stdout, refused
        assert (vault / path).read_text() == body, "a refused note stays put and unchanged"

    # CRLF ends stay CRLF; an unindented list is rewritten, not corrupted
    for name, body, want in (
        ("crlf", "---\r\ntags:\r\n  - a\r\n---\r\nx\r\n", "tags:\r\n  - archived/a\r\n  - status/archived\r\n---\r\nx\r\n"),
        ("flat", "---\ntags:\n- a\ntitle: t\n---\nx\n", "title: t\ntags:\n  - archived/a\n  - status/archived\n---\nx\n"),
    ):
        path = "01Project/Acme/Services/widget/handover/" + name + ".md"
        (vault / path).write_bytes(body.encode())
        assert run("--vault", str(vault), path, FAKE_SOURCE=path).returncode == 0
        got = (vault / "04Archive/Acme" / (name + ".md")).read_bytes().decode()
        assert got.endswith(want) and "- a\n" not in got.replace("archived/a", ""), got

print("handover archive: ok")
