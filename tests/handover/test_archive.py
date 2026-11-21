"""Self-check for archive planning: python3 tests/handover/test_archive.py"""
import sys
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

print("handover archive: ok")
