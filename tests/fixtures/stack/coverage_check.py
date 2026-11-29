"""Checks for tests/test_stack_coverage.sh. usage: coverage_check.py <repo_root> <fixture_dir> <temp repo> <work_dir>"""
import json
import pathlib
import subprocess
import sys

repo_root, fixture_dir, repo, work_dir = sys.argv[1:5]
sys.path.insert(0, repo_root + "/scripts/stack")
import stack_coverage as cov  # noqa: E402
import stack_graph  # noqa: E402

fails = []


def check(label, ok):
    print("  %s  %s" % ("PASS" if ok else "FAIL", label))
    if not ok:
        fails.append(label)


contracts = {p.stem: json.loads(p.read_text()) for p in sorted(pathlib.Path(fixture_dir).glob("*.json"))}
graph = stack_graph.walk("example-service", contracts, 1)
plan = {"services": {name: {} for name in graph["services"]}}
all_edges = stack_graph.walk("example-service", contracts, 2)["edges"]
edges = cov.edge_classes(plan, all_edges)
classes = {(e["from"], e["to"]): e["class"] for e in edges}
check("legacy edge is stub", classes[("client-c", "legacy-d")] == "stub")
check("in-stack edge is real", classes[("worker-a", "example-service")] == "real")


def row(edge, kind, result="pass"):
    return {"edges": [list(edge)], "kind": kind, "result": result}


results = [row(e, k) for e in graph["edges"] for k in ("happy", "failure")]
check("no gaps", cov.coverage_gaps(edges, results) == [])
without_failure = [r for r in results
                   if not (r["edges"] == [["worker-a", "example-service"]] and r["kind"] == "failure")]
gaps = cov.coverage_gaps(edges, without_failure)
check("missing failure listed", [(g["from"], g["to"]) for g in gaps] == [("worker-a", "example-service")])
failed = [dict(r, result="fail") if r is results[0] else r for r in results]
check("failed row does not count", len(cov.coverage_gaps(edges, failed)) == 1)
injected = [dict(r, injected=True) if r["edges"] == [["worker-a", "example-service"]] else r for r in results]
check("R158: an injected happy row is no happy coverage, an injected failure row counts",
      [(g["from"], g["to"], g["missing"]) for g in cov.coverage_gaps(edges, injected)]
      == [("worker-a", "example-service", ["happy"])])

scopes = cov.repo_scopes(plan, all_edges, edges, results)
check("example-service full", scopes["example-service"]["scope"] == "full")
check("client-c partial", scopes["client-c"]["scope"] == "partial"
      and scopes["client-c"]["stub_edges"] == [["client-c", "legacy-d"]])
check("gap makes partial", cov.repo_scopes(plan, all_edges, edges, without_failure)["worker-a"]["scope"] == "partial")


def vcs(*args):
    return subprocess.check_output(["git", "-C", repo] + list(args), text=True).strip()


tid = cov.tree_id(repo)
check("index untouched", vcs("diff", "--cached", "--name-only") == "")
vcs("add", "-A")
vcs("commit", "-q", "-m", "second")
check("tree id equals committed tree", tid == vcs("rev-parse", "HEAD^{tree}"))

plan2 = {"services": {"example-service": {"common_dir": repo + "/.git", "chosen_tree": repo,
                                          "trees": [{"path": repo, "branch": "main"}]}}}
cov.write_stamp("example-service-1a2b3c4d", plan2, scopes)
stamp = json.load(open(work_dir + "/home/.wstack/stacks/example-service-1a2b3c4d/stamp.json"))
entry = stamp["repos"][repo + "/.git"]
check("stamp entry", entry == {"app": "example-service", "tree_id": tid, "branch": "main",
                               "scope": "full", "stub_edges": []} and bool(stamp["run"]))

shared = {"common_dir": repo + "/.git", "chosen_tree": repo, "trees": [{"path": repo, "branch": "main"}]}
plan3 = {"services": {"client-c": dict(shared), "example-service": dict(shared)}}
cov.write_stamp("shared-1", plan3, scopes)
merged = json.load(open(work_dir + "/home/.wstack/stacks/shared-1/stamp.json"))["repos"][repo + "/.git"]
check("shared repo merges to partial", merged["scope"] == "partial" and merged["app"] == "client-c,example-service"
      and merged["stub_edges"] == [["client-c", "legacy-d"]])
try:
    cov.write_stamp("bad-1", {"services": {"worker-a": dict(shared, chosen_tree="/nowhere")}}, scopes)
    check("missing chosen_tree raises", False)
except ValueError as error:
    check("missing chosen_tree raises ValueError naming the app", "worker-a" in str(error))
sys.exit(1 if fails else 0)
