"""Self-check for the pause block in handover notes: python3 tests/handover/test_pause_link.py"""
import subprocess
import sys
import tempfile
from pathlib import Path

script = Path(__file__).resolve().parents[2] / "scripts" / "handover" / "pause_link.py"
START, END = "<!-- wstack:pause -->", "<!-- /wstack:pause -->"


def run(*arguments):
    return subprocess.run([sys.executable, str(script), *map(str, arguments)], capture_output=True, text=True)


def note_text(branch="feat/login", tags=("type/handover", "project/acme/example-service"), body="# Body\n"):
    tag_lines = "".join(f"  - {tag}\n" for tag in tags)
    return f"---\ncreated: 2026-11-29\nbranch: {branch}\ntags:\n{tag_lines}---\n\n{body}"


with tempfile.TemporaryDirectory() as temp:
    root = Path(temp)
    job = root / "jobs" / "example-service-20261129-100000"
    job.mkdir(parents=True)
    handover = root / "vault" / "01Project" / "Acme" / "example-service" / "handover"
    handover.mkdir(parents=True)

    # a note with no block gets one appended under a heading, and the old bytes stay a prefix
    plain = handover / "a.md"
    original = note_text(body="# Body\n\n## To-Be\n\n- done\n").encode()
    plain.write_bytes(original)
    result = run("pause", plain, job, "login form half done", "wire the submit button")
    assert result.returncode == 0, result.stderr
    after = plain.read_bytes()
    assert after.startswith(original), after
    added = after[len(original):].decode()
    assert added.startswith("\n## Where it stands\n\n" + START + "\n"), added
    assert added.endswith(END + "\n"), added
    for expected in ("- paused at ", "- status: login form half done", "- next: wire the submit button", f"- job: {job}"):
        assert expected in added, (expected, added)

    # a second pause replaces the block, and every byte outside the markers stays
    before_text = plain.read_text()
    head, tail = before_text.split(START)[0], before_text.split(END)[1]
    assert run("pause", plain, job, "form done", "write tests").returncode == 0
    text = plain.read_text()
    assert text.count(START) == 1 and text.count(END) == 1, text
    assert text.split(START)[0] == head and text.split(END)[1] == tail, text
    assert "- status: form done" in text and "half done" not in text, text

    # a block in the middle of a note is replaced in place, text after it and CRLF line ends stay
    middle = handover / "b.md"
    middle_head = note_text().replace("\n", "\r\n") + "## Where it stands\r\n\r\n"
    middle_tail = "\r\n## Updates\r\n\r\n### 2026-11-28\r\nkept\r\n"
    middle.write_bytes((middle_head + START + "\r\nold\r\n" + END + middle_tail).encode())
    assert run("continue", middle, job, "worker-a").returncode == 0
    raw = middle.read_bytes().decode()
    assert raw.startswith(middle_head) and raw.endswith(END + middle_tail), raw
    assert "\r\nold\r\n" not in raw and "- continued at " in raw and " by worker-a" in raw and f"- job: {job}\r\n" in raw, raw

    # a note with two blocks, or a newline in a value, is refused and left alone
    double = handover / "c.md"
    double_bytes = (note_text() + START + "\n" + END + "\n" + START + "\n" + END + "\n").encode()
    double.write_bytes(double_bytes)
    assert run("pause", double, job, "s", "n").returncode == 1
    assert double.read_bytes() == double_bytes
    assert run("pause", plain, job, "two\nlines", "n").returncode == 2

    # state: paused and continued while the job folder exists, missing otherwise
    assert run("state", plain).stdout == f"paused {job}\n", run("state", plain).stdout
    assert run("state", middle).stdout == f"continued {job}\n"
    no_block = handover / "d.md"
    no_block.write_text(note_text(branch="main"))
    assert run("state", no_block).stdout == "missing\n"
    gone = root / "jobs" / "gone-20261101-000000"
    assert run("pause", no_block, gone, "s", "n").returncode == 0
    assert run("state", no_block).stdout == "missing\n"

    # find: live notes of the folder whose branch matches
    archived = handover / "e.md"
    archived.write_text(note_text(tags=("archived/type/handover", "status/archived")))
    inline = handover / "f.md"
    inline.write_text(note_text(body="Done. #status/archived\n"))
    found = run("find", handover, "feat/login").stdout.split()
    assert found == [str(handover / name) for name in ("a.md", "b.md", "c.md")], found
    assert run("find", handover, "main").stdout.split() == [str(no_block)]
    assert run("find", handover, "feat/none").stdout == ""

    # live: exit 0 for a live note, 1 for archived, missing, or under 04Archive
    assert run("live", plain).returncode == 0
    assert run("live", archived).returncode == 1
    assert run("live", inline).returncode == 1
    assert run("live", handover / "none.md").returncode == 1
    archive_folder = root / "vault" / "04Archive" / "Acme"
    archive_folder.mkdir(parents=True)
    moved = archive_folder / "g.md"
    moved.write_text(note_text())
    assert run("live", moved).returncode == 1

print("pause link: ok")
