#!/usr/bin/env python3
"""Render a contract (JSON on stdin) to a vault note and an HTML page.

Usage: contract_render.py <note path> <html path> <contract file name>
"""
import html
import json
import os
import re
import sys
from urllib.parse import quote

import contract_diagrams
import contract_diagrams_svg

SECTIONS = [
    ("gotchas", "Gotchas"),
    ("abilities", "Abilities"),
    ("interfaces", "Interfaces"),
    ("depends_on", "Depends on"),
    ("consumers", "Consumers"),
]
RISK_SECTION = ("risk", "Risk map")


def section_list(sections):
    """The note and page sections in order. The optional Risk map sits after Gotchas, only when it has items."""
    has_risk = bool((sections.get("risk") or {}).get("items"))
    return SECTIONS[:1] + ([RISK_SECTION] if has_risk else []) + SECTIONS[1:]


CARD_ORDER = [
    ("gotchas", "gotcha", "gotchas"), ("abilities", "ability", "abilities"),
    ("interfaces", "interface", "interfaces"), ("depends_on", "dependency", "dependencies"),
    ("consumers", "consumer", "consumers"), ("planned", "planned", "planned"),
    ("open_questions", "open question", "open questions"),
]
CROSS_REPO = re.compile(r"^([^/@:]+/[^/@:]+)@([0-9a-f]+):(.+)$")
LINES = re.compile(r"^\d+(-\d+)?(\s*,\s*\d+(-\d+)?)*$")
HEADING_UNSAFE = re.compile(r"[#^|\[\]:%]")


def one_line(text):
    return " ".join(str(text).split())


def ref_url(ref, repo, commit):
    """GitHub link for a ref. Anchor uses the first range only."""
    cross = CROSS_REPO.match(ref)
    if cross:
        repo, commit, rest = cross.groups()
    else:
        rest = ref
    path, _, lines = rest.rpartition(":")
    if not path or not LINES.match(lines):
        path, lines = rest, ""
    url = "https://github.com/%s/blob/%s/%s" % (repo, commit, quote(path))
    first = lines.split(",")[0].strip()
    if first:
        start, _, end = first.partition("-")
        url += "#L%s" % start + ("-L%s" % end if end else "")
    return url


def plural(count, singular, plural_form):
    return "%d %s" % (count, singular if count == 1 else plural_form)


def heading_text(title):
    return one_line(HEADING_UNSAFE.sub(" ", title))


def md_text(text):
    text = one_line(text)
    return "\\" + text if text[:1] in "#>-" else text


def md_link_text(text):
    return re.sub(r"([\[\]])", r"\\\1", one_line(text))


def md_refs(refs, repo, commit):
    if not refs:
        return []
    lines = ["  > [!quote]- refs (%d)" % len(refs)]
    lines += ["  > - [%s](%s)" % (md_link_text(r), ref_url(r, repo, commit)) for r in refs]
    return lines


def md_plan_link(plan_id, plans_by_id):
    plan = plans_by_id.get(plan_id)
    if plan is None:
        return "  planned: plan item removed (%s)" % md_text(plan_id)
    return "  planned: [[#%s|%s]]" % (heading_text(plan["title"]), md_link_text(plan["title"]))


def md_item(item, repo, commit, plans_by_id):
    lines = ["- " + md_text(item.get("text", ""))]
    if item.get("app"):
        mapped = " at %s" % item["mapped_commit"] if item.get("mapped_commit") else ""
        lines.append("  mapped service: `%s`%s" % (one_line(item["app"]), one_line(mapped)))
    if item.get("planned"):
        lines.append(md_plan_link(item["planned"], plans_by_id))
    if item.get("level"):
        lines.append("  level: %s, paths: %s, undo: %s" % (
            one_line(item["level"]), ", ".join("`%s`" % one_line(p) for p in item.get("paths") or []),
            one_line(item.get("undo", ""))))
    return lines + md_refs(item.get("refs") or [], repo, commit)


def render_note(data, contract_name, deep_dives):
    repo, commit = data.get("repo", ""), str(data.get("verified_commit") or "")
    sections = data.get("sections") or {}
    planned = data.get("planned") or []
    plans_by_id = {p.get("id"): p for p in planned}
    out = ["---", "tags: %s" % json.dumps(data.get("tags") or []), "---",
           "Generated from `%s`. Any edits are lost on the next render." % contract_name, "",
           "# %s" % one_line(data.get("app_name", "")), "",
           one_line(data.get("summary", "")), "",
           "Verified at `%s` on %s. Base branch: `%s`." % (
               commit, one_line(data.get("verified_at") or "unknown time"), one_line(data.get("base_branch", ""))),
           ""]
    diagram_lines = contract_diagrams.note_lines(data.get("diagrams") or {}, deep_dives)
    out += diagram_lines
    for key, title in section_list(sections):
        out += ["## " + title, ""]
        if key == "interfaces" and data.get("openapi"):
            path = data["openapi"]
            out += ["OpenAPI: [%s](%s)" % (md_link_text(path), ref_url(path, repo, commit)), ""]
        for item in (sections.get(key) or {}).get("items") or []:
            out += md_item(item, repo, commit, plans_by_id)
        out.append("")
    out += ["## Planned", ""]
    for plan in planned:
        out += ["### " + heading_text(plan.get("title", "")), "", md_text(plan.get("why", "")), ""]
        out += [line[2:] for line in md_refs(plan.get("refs") or [], repo, commit)] + [""]
    open_questions = (sections.get("open_questions") or {}).get("items") or []
    if open_questions:
        out += ["## Open questions", ""]
        for item in open_questions:
            out += md_item(item, repo, commit, plans_by_id)
        out.append("")
    out += ["## Team docs", ""]
    for name, block in (("team_docs", sections.get("team_docs") or {}),) + tuple(
            (key, sections.get(key) or {}) for key in ("abilities", "interfaces", "depends_on")):
        sources = block.get("sources") or []
        if sources:
            out += ["> [!note]- %s sources (%d)" % (name, len(sources))]
            out += ["> - `%s`" % one_line(s).replace("`", "'") for s in sources]
            out.append("")
    return "\n".join(out).rstrip("\n") + "\n"


CSS = """
:root { --bg: #fff; --fg: #1d2330; --muted: #5b6475; --card: #f3f5f9; --line: #d9deea; --link: #1a56c4; }
@media (prefers-color-scheme: dark) { :root { --bg: #14181f; --fg: #e6e9f0; --muted: #9aa3b5; --card: #1e242e; --line: #343c4a; --link: #7aa7ff; } }
* { box-sizing: border-box; }
body { margin: 0; padding: 16px; background: var(--bg); color: var(--fg); font: 16px/1.5 system-ui, sans-serif; overflow-wrap: anywhere; }
main { max-width: 760px; margin: 0 auto; }
h1 { font-size: 1.5rem; margin: 0 0 8px; }
h2 { font-size: 1.15rem; margin: 28px 0 8px; border-bottom: 1px solid var(--line); padding-bottom: 4px; }
h3 { font-size: 1rem; margin: 16px 0 4px; }
a { color: var(--link); }
.card { background: var(--card); border: 1px solid var(--line); border-radius: 8px; padding: 12px; margin: 12px 0; }
.card > :first-child { margin-top: 0; }
.card > :last-child { margin-bottom: 0; }
.counts { display: flex; flex-wrap: wrap; gap: 6px 12px; margin: 8px 0 0; padding: 0; list-style: none; }
.muted { color: var(--muted); }
ul.items { padding-left: 20px; }
ul.items li { margin: 8px 0; }
details { margin: 4px 0; }
summary { cursor: pointer; color: var(--muted); }
code { overflow-wrap: anywhere; background: color-mix(in srgb, var(--fg) 8%, transparent); padding: 1px 4px; border-radius: 4px; }
.diagram { margin: 12px 0; }
.diagram .scroll { overflow-x: auto; position: relative; left: 50%; transform: translateX(-50%); width: min(1200px, calc(100vw - 32px)); }
.part-card h4 { margin-bottom: 8px; }
.part-card p { margin: 12px 0 4px; }
.part-card ul { margin: 0; }
.cards { display: grid; grid-template-columns: repeat(auto-fill, minmax(min(340px, 100%), 1fr)); gap: 12px; align-items: start; }
.diagram figcaption { font-weight: 600; margin: 0 0 6px; }
.diagram svg { display: block; max-width: none; margin: 0 auto; }
.diagram text { font: 13px system-ui, sans-serif; fill: var(--fg); }
.diagram .layer-name { font-weight: 600; }
.diagram .node, .diagram .pill { fill: var(--card); stroke: var(--line); stroke-width: 1.5; }
.diagram .layer { fill: var(--card); fill-opacity: .5; stroke: var(--line); stroke-width: 1.5; }
.diagram .svc { fill: none; stroke: var(--link); stroke-width: 1.5; }
.diagram .edge { fill: none; stroke: var(--muted); stroke-width: 1.5; }
.diagram .impl { stroke-dasharray: 5 4; }
.diagram .mk { fill: var(--card); stroke: var(--link); stroke-width: 1.5; }
.diagram .mkt { font: 600 11px system-ui, sans-serif; fill: var(--link); }
.key { margin: 8px 0 0; padding-left: 28px; }
.diagram .life { stroke: var(--line); stroke-width: 1.5; stroke-dasharray: 4 4; }
.diagram .head, .diagram .start { fill: var(--link); }
.badge { margin-left: 6px; padding: 0 6px; border: 1px solid var(--line); border-radius: 999px; color: var(--muted); font-size: .8rem; }
"""


def esc(text):
    return html.escape(str(text))


prose_html = contract_diagrams_svg.prose_html


def html_refs(refs, repo, commit):
    if not refs:
        return ""
    links = "".join('<li><a href="%s">%s</a></li>' % (esc(ref_url(r, repo, commit)), esc(r)) for r in refs)
    return "<details><summary>refs (%d)</summary><ul>%s</ul></details>" % (len(refs), links)


def html_item(item, repo, commit, plans_by_id):
    parts = [prose_html(item.get("text", ""))]
    if item.get("app"):
        parts.append('<div class="muted">mapped service: <code>%s</code>%s</div>' % (
            esc(item["app"]), " at <code>%s</code>" % esc(item["mapped_commit"]) if item.get("mapped_commit") else ""))
    plan_id = item.get("planned")
    if plan_id:
        plan = plans_by_id.get(plan_id)
        parts.append('<div class="muted">planned: %s</div>' % (
            '<a href="#plan-%s">%s</a>' % (esc(quote(plan_id)), prose_html(plan.get("title", ""))) if plan
            else "plan item removed (%s)" % esc(plan_id)))
    if item.get("level"):
        parts.append('<div class="muted">level: %s, paths: %s, undo: %s</div>' % (
            esc(item["level"]), ", ".join("<code>%s</code>" % esc(p) for p in item.get("paths") or []),
            esc(item.get("undo", ""))))
    parts.append(html_refs(item.get("refs") or [], repo, commit))
    return "<li>%s</li>" % "".join(parts)


def render_html(data, deep_dives):
    repo, commit = data.get("repo", ""), str(data.get("verified_commit") or "")
    sections = data.get("sections") or {}
    planned = data.get("planned") or []
    plans_by_id = {p.get("id"): p for p in planned}

    def items_of(key):
        return (sections.get(key) or {}).get("items") or []

    counts = {key: len(items_of(key)) for key, _, _ in CARD_ORDER}
    counts["planned"] = len(planned)
    count_html = "".join(
        "<li>%s</li>" % plural(counts[key], singular, plural_form)
        for key, singular, plural_form in CARD_ORDER)
    body = [
        "<h1>%s</h1>" % esc(data.get("app_name", "")),
        "<p>%s</p>" % prose_html(data.get("summary", "")),
        '<div class="card"><div class="muted">verified <code>%s</code> at %s on branch <code>%s</code></div>'
        '<ul class="counts">%s</ul></div>' % (
            esc(commit), esc(data.get("verified_at") or "unknown time"), esc(data.get("base_branch", "")), count_html),
    ]
    diagram_section = contract_diagrams_svg.html_section(data.get("diagrams") or {}, deep_dives)
    if diagram_section:
        body.append(diagram_section)
    for key, title in section_list(sections) + [("planned", "Planned"), ("open_questions", "Open questions")]:
        if key == "open_questions" and not items_of(key):
            continue
        body.append("<h2>%s</h2>" % title)
        if key == "interfaces" and data.get("openapi"):
            body.append('<p>OpenAPI: <a href="%s">%s</a></p>' % (
                esc(ref_url(data["openapi"], repo, commit)), esc(data["openapi"])))
        if key == "planned":
            for plan in planned:
                body.append('<h3 id="plan-%s">%s</h3><p>%s</p>%s' % (
                    esc(quote(str(plan.get("id", "")))), prose_html(plan.get("title", "")), prose_html(plan.get("why", "")),
                    html_refs(plan.get("refs") or [], repo, commit)))
            continue
        items = "".join(html_item(i, repo, commit, plans_by_id) for i in items_of(key))
        body.append('<ul class="items">%s</ul>' % items)
    body.append("<h2>Team docs</h2>")
    for name in ("team_docs", "abilities", "interfaces", "depends_on"):
        sources = (sections.get(name) or {}).get("sources") or []
        if sources:
            body.append("<details><summary>%s sources (%d)</summary><ul>%s</ul></details>" % (
                esc(name), len(sources), "".join("<li><code>%s</code></li>" % esc(s) for s in sources)))
    return ('<!doctype html>\n<html lang="en"><head><meta charset="utf-8">'
            '<meta name="viewport" content="width=device-width, initial-scale=1">'
            "<title>%s contract</title><style>%s</style></head><body><main>%s</main></body></html>\n") % (
        esc(data.get("app_name", "")), CSS, "\n".join(body))


def clean_sections(data):
    """A copy of the contract with only well-shaped sections, item lists, items, and sources lists.

    Each dropped part gets one warning on stderr. contract-validate.sh names the same parts as errors.
    """
    raw = data.get("sections")
    if raw is not None and not isinstance(raw, dict):
        print("warning: skipped sections: not a map. Run contract-validate.sh.", file=sys.stderr)
    clean = {}
    for key, section in (raw if isinstance(raw, dict) else {}).items():
        if not isinstance(section, dict):
            print("warning: skipped sections.%s: not a map. Run contract-validate.sh." % key, file=sys.stderr)
            continue
        section = dict(section)
        items = section.get("items")
        if items is not None and not isinstance(items, list):
            print("warning: skipped sections.%s.items: not a list. Run contract-validate.sh." % key, file=sys.stderr)
            items = []
        if isinstance(items, list) and any(not isinstance(item, dict) for item in items):
            print("warning: skipped items of sections.%s that are not maps. Run contract-validate.sh." % key, file=sys.stderr)
            items = [item for item in items if isinstance(item, dict)]
        if items is not None:
            section["items"] = items
        sources = section.get("sources")
        if sources is not None and not (isinstance(sources, list) and all(isinstance(s, str) for s in sources)):
            print("warning: skipped sections.%s.sources: not a list of strings. Run contract-validate.sh." % key, file=sys.stderr)
            section["sources"] = []
        clean[key] = section
    return dict(data, sections=clean)


def main():
    if len(sys.argv) != 4:
        sys.exit("usage: contract_render.py <note path> <html path> <contract file name>")
    note_path, html_path, contract_name = sys.argv[1:]
    data = clean_sections(json.load(sys.stdin))
    if not isinstance(data, dict):
        sys.exit("contract is not a mapping")
    deep_dives = contract_diagrams.read_deep_dives(
        os.path.dirname(os.path.abspath(note_path)), data.get("diagrams") or {})
    note_text = render_note(data, contract_name, deep_dives)
    page_text = render_html(data, deep_dives)
    with open(note_path, "w", encoding="utf-8") as note:
        note.write(note_text)
    with open(html_path, "w", encoding="utf-8") as page:
        page.write(page_text)


if __name__ == "__main__":
    main()
