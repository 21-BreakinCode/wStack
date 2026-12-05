#!/usr/bin/env bash
# Compose generation: the per-stack names, the infra services, the recorder ports, the WSTACK_* variables, the slice
# compose rewrites, the duplicate service check, and the resolver Corefile. No Docker, no yq.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
stack_dir="$repo_root/scripts/stack"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
work_dir="$(cd "$work_dir" && pwd -P)"
export HOME="$work_dir/home"
mkdir -p "$HOME" "$work_dir/slices/example-service/stubs" "$work_dir/slices/worker-a"

cat > "$work_dir/driver.py" <<'PY'
"""Test driver: builds a made-up stack and prints one '<PASS|FAIL><TAB><label>' line per check."""
import copy, hashlib, json, os, re, sys
stack_dir, work_dir = sys.argv[1:3]
sys.path.insert(0, stack_dir)
from stack_compose import (compose_names, corefile, duplicate_services, infra_compose, recorder_ports,
                           service_env, slice_compose)
from stack_state import stack_id, state_dir


def check(label, condition):
    try:
        ok = bool(condition())
    except Exception as error:  # a check that raises is a failed check, with the reason in its label
        ok, label = False, f"{label} (raised {type(error).__name__}: {error})"
    print(f"{'PASS' if ok else 'FAIL'}\t{label}")


slices_dir, trees = f"{work_dir}/slices", f"{work_dir}/trees"
digest = "sha256:" + "a" * 64
apps = ("example-service", "worker-a", "worker-b", "client-c")
sid = stack_id("example-service", f"{trees}/example-service")
names = compose_names(sid)
plan = {"stack_id": sid, "root": "example-service",
        "services": {app: {"slice_dir": f"{slices_dir}/{app}", "chosen_tree": f"{trees}/{app}"} for app in apps},
        "edges": [{"from": "worker-a", "to": "example-service", "class": "real"},
                  {"from": "example-service", "to": "worker-b", "class": "real"},
                  {"from": "example-service", "to": "legacy-d", "class": "stub"},
                  {"from": "example-service", "to": "worker-a", "class": "real"},
                  {"from": "client-c", "to": "example-service", "class": "real"}]}
composes = {
    "example-service": {"services": {"example-api": {
        "build": "${WSTACK_TREE_EXAMPLE_SERVICE}", "labels": {"wstack.app": "example-service"},
        "ports": [{"target": 8000}], "dns": ["8.8.8.8"],
        "volumes": ["./stubs/legacy-d.json:/stubs/legacy-d.json:ro", "${WSTACK_RENDER_VOLUME}:/render:ro",
                    "data:/var/lib/data", "/abs/host:/abs", "/anonymous",
                    {"type": "bind", "source": "./config", "target": "/config"},
                    {"type": "volume", "source": "data", "target": "/more"}]}},
        "volumes": {"data": {}}},
    "worker-a": {"services": {
        "aa-cache": {"image": f"redis:7@{digest}", "ports": ["6379"]},
        "worker-api": {"build": {"context": "./docker", "dockerfile": "Dockerfile.dev"},
                       "labels": ["wstack.app=worker-a"], "ports": ["8080/tcp", "9090"], "env_file": "./worker.env"},
        "worker-init": {"build": {"dockerfile": "init.Dockerfile"}, "labels": {"wstack.app": "worker-a"},
                        "env_file": ["/abs/one.env", {"path": "extra.env", "required": False}]},
        "zz-admin": {"image": f"python:3.9-slim@{digest}", "labels": {"wstack.app": "worker-a"}, "ports": ["7000"]}}},
    "worker-b": {"services": {"worker-b-sub": {"build": "${WSTACK_TREE_WORKER_B}", "labels": {"wstack.app": "worker-b"}}}},
    "client-c": {"services": {"client": {"build": "${WSTACK_TREE_CLIENT_C}", "labels": {"wstack.app": "client-c"},
                                         "ports": ["3000"]}}}}
slices = {app: {"dir": f"{slices_dir}/{app}", "stack": {}, "compose": compose} for app, compose in composes.items()}
images = json.load(open(f"{stack_dir}/images.json"))
no_create = {"create_host_path": False}  # a missing host path fails, never becomes a folder
pinned = re.compile(r"^\S+:[^/@\s]+@sha256:[0-9a-f]{64}$")

infra = infra_compose(plan, images, plan["edges"], slices)
services = infra["services"]
recorder, resolver, tools = services["recorder"], services["resolver"], services["tools"]
ports = recorder_ports(plan["edges"], slices)
env = {app: service_env(plan, app, ports) for app in apps}
originals = copy.deepcopy(composes)
sliced = {app: slice_compose(sid, app, composes[app], f"{slices_dir}/{app}") for app in apps}
es_api, wa = sliced["example-service"]["services"]["example-api"], sliced["worker-a"]["services"]
all_services = list(services.values()) + [s for compose in sliced.values() for s in compose["services"].values()]


def bind(volumes, target):
    return [volume for volume in volumes if isinstance(volume, dict) and volume.get("target") == target]


print("== names")
check("compose_names gives the project, network, volume, holder, and image prefix",
      lambda: {key: value for key, value in names.items() if key != "tools_image"}
      == {"project": f"wstack-{sid}", "network": f"wstack-{sid}-net", "volume": f"wstack-{sid}-render",
          "holder": f"wstack-{sid}-holder", "image_prefix": f"wstack-{sid}"})
check("compose_names gives the tools image with a 12 character tag",
      lambda: re.fullmatch(r"wstack-tools:[0-9a-f]{12}", names["tools_image"]) is not None)
other_sid = stack_id("example-service", f"{trees}/example-service-second-worktree")
other = compose_names(other_sid)
check("Review Focus 1: two trees of one repository give two stack ids",
      lambda: sid != other_sid and sid.startswith("example-service-") and other_sid.startswith("example-service-"))
check("Review Focus 1: project, network, volume, and image prefix are pairwise different",
      lambda: all(names[key] != other[key] for key in ("project", "network", "volume", "image_prefix")))
check("Review Focus 1: the built image tags of the two stacks differ",
      lambda: slice_compose(other_sid, "client-c", composes["client-c"], f"{slices_dir}/client-c")
      ["services"]["client"]["image"] != sliced["client-c"]["services"]["client"]["image"])

print("== infra")
check("the infra holds pubsub, gcs, resolver, recorder, and tools",
      lambda: sorted(services) == ["gcs", "pubsub", "recorder", "resolver", "tools"])
check("no service has container_name", lambda: not any("container_name" in service for service in all_services))
check("R162: every infra ports entry is 127.0.0.1 with a container port",
      lambda: all(re.fullmatch(r"127\.0\.0\.1::[0-9]+", str(port)) for service in services.values()
                  for port in service.get("ports") or []))
check("images.json pins pubsub-emulator and fake-gcs-server by tag and digest",
      lambda: pinned.match(images["pubsub-emulator"]) and pinned.match(images["fake-gcs-server"])
      and images["pubsub-emulator"].startswith("gcr.io/google.com/cloudsdktool/google-cloud-cli:")
      and images["pubsub-emulator"].split("@")[0].endswith("-emulators")
      and images["fake-gcs-server"].startswith("fsouza/fake-gcs-server:"))
check("the infra images come from images.json",
      lambda: (services["pubsub"]["image"], services["gcs"]["image"], resolver["image"], recorder["image"])
      == (images["pubsub-emulator"], images["fake-gcs-server"], images["coredns"], images["mitmproxy"]))
tools_tag = hashlib.sha256(open(f"{stack_dir}/images/tools.Dockerfile", "rb").read()).hexdigest()[:12]
check("tools runs the tools image tag rule of stack-render.sh with sleep infinity",
      lambda: tools["image"] == f"wstack-tools:{tools_tag}" and tools["command"] == ["sleep", "infinity"])
check("tools mounts the render volume", lambda: f"{names['volume']}:/render" in tools["volumes"])
check("the network default is named wstack-<id>-net",
      lambda: infra["networks"] == {"default": {"name": names["network"]}} and infra["name"] == names["project"])
check("the render volume is external with its name",
      lambda: infra["volumes"] == {names["volume"]: {"external": True, "name": names["volume"]}})
resolver_dir = str(state_dir(sid) / "resolver")
# R76: a folder mount, because a single-file mount served an old copy after a replace (Task 18a probe)
check("the resolver mounts the folder <state dir>/resolver read-only and reads /etc/coredns/Corefile",
      lambda: resolver["command"] == ["-conf", "/etc/coredns/Corefile"] and bind(resolver["volumes"], "/etc/coredns")
      == [{"type": "bind", "source": resolver_dir, "target": "/etc/coredns", "read_only": True, "bind": no_create}]
      and resolver_dir.startswith(os.environ["HOME"] + "/.wstack/stacks/"))
check("tools mounts scripts/stack read-only at /scripts, for the tap (R63)",
      lambda: bind(tools["volumes"], "/scripts")
      == [{"type": "bind", "source": stack_dir, "target": "/scripts", "read_only": True, "bind": no_create}])
check("pubsub uses WSTACK_PROJECT and port 8085",
      lambda: f"--project={env['client-c']['WSTACK_PROJECT']}" in services["pubsub"]["command"]
      and "--host-port=0.0.0.0:8085" in services["pubsub"]["command"] and services["pubsub"]["ports"] == ["127.0.0.1::8085"])
check("gcs listens on http port 4443", lambda: services["gcs"]["ports"] == ["127.0.0.1::4443"]
      and "-port" in services["gcs"]["command"] and "4443" in services["gcs"]["command"])

print("== recorder")
check("ports: stub 18000, real edges sorted by (from, to) skipping a Pub/Sub-only target, runner ports, stub edges",
      lambda: ports == {"stub": 18000, "client-c->example-service": 18001, "example-service->worker-a": 18002,
                        "worker-a->example-service": 18003, "runner->client-c": 18004,
                        "runner->example-service": 18005, "runner->worker-a": 18006,
                        "example-service->legacy-d": 18000})
check("a Pub/Sub-only app gets no runner listener", lambda: "runner->worker-b" not in ports)
check("a stub edge adds no reverse mode and no repeated port (R96)",
      lambda: recorder["command"].count("reverse:http://127.0.0.1:9@18000") == 1
      and recorder["ports"].count("127.0.0.1::18000") == 1)
check("service_env is the same with the runner ports",
      lambda: env["example-service"] == service_env(
          plan, "example-service", {key: port for key, port in ports.items() if not key.startswith("runner->")}))
check("the upstream is the first labelled service in name order, at its first container port",
      lambda: "reverse:http://worker-api:8080@18002" in recorder["command"])
check("the recorder command is the S-b flags, one reverse mode per real HTTP edge, the stub mode, and lazy connect",
      lambda: recorder["command"] == [
          "mitmdump", "--mode", "reverse:http://127.0.0.1:9@18000",
          "--mode", "reverse:http://example-api:8000@18001", "--mode", "reverse:http://worker-api:8080@18002",
          "--mode", "reverse:http://example-api:8000@18003", "--mode", "reverse:http://client:3000@18004",
          "--mode", "reverse:http://example-api:8000@18005", "--mode", "reverse:http://worker-api:8080@18006",
          "-s", "/wstack_addon.py", "--set", "hardump=/render/recorder/http.har", "--set", "connection_strategy=lazy"])
check("the recorder publishes each listener port", lambda: recorder["ports"] == [f"127.0.0.1::{port}" for port in range(18000, 18007)])
check("the recorder mounts the addon read-only", lambda: bind(recorder["volumes"], "/wstack_addon.py") == [
    {"type": "bind", "source": f"{stack_dir}/recorder/wstack_addon.py", "target": "/wstack_addon.py",
     "read_only": True, "bind": no_create}])
check("the recorder mounts the render volume for the HAR and the fault file",
      lambda: f"{names['volume']}:/render" in recorder["volumes"])
check("each slice stubs/ folder is mounted read-only at /stubs/<app>, and a slice with none gets no mount",
      lambda: bind(recorder["volumes"], "/stubs/example-service") == [
          {"type": "bind", "source": f"{slices_dir}/example-service/stubs", "target": "/stubs/example-service",
           "read_only": True, "bind": no_create}] and not bind(recorder["volumes"], "/stubs/worker-a"))
check("the recorder stops with a grace time, so it writes the HAR", lambda: recorder["stop_grace_period"] == "30s")

print("== service env")
check("service_env uses upper case with _: WSTACK_URL_WORKER_A", lambda: "WSTACK_URL_WORKER_A" in env["example-service"])
check("a real edge points at its recorder port",
      lambda: env["example-service"]["WSTACK_URL_WORKER_A"] == "http://recorder:18002"
      and env["client-c"]["WSTACK_URL_EXAMPLE_SERVICE"] == "http://recorder:18001"
      and env["worker-a"]["WSTACK_URL_EXAMPLE_SERVICE"] == "http://recorder:18003")
check("a stub edge points at the stub route",
      lambda: env["example-service"]["WSTACK_URL_LEGACY_D"] == "http://recorder:18000/stub/example-service/legacy-d")
check("a Pub/Sub-only target gets no WSTACK_URL", lambda: "WSTACK_URL_WORKER_B" not in env["example-service"])
check("an app gets WSTACK_URL only for its own edges",
      lambda: sorted(k for k in env["client-c"] if k.startswith("WSTACK_URL_")) == ["WSTACK_URL_EXAMPLE_SERVICE"])
check("the stack variables of spec section 4",
      lambda: all(env["worker-b"][key] == value for key, value in {
          "WSTACK_NETWORK": names["network"], "WSTACK_PROJECT": "wstack-local", "WSTACK_PUBSUB_HOST": "pubsub:8085",
          "WSTACK_GCS_HOST": "gcs:4443", "WSTACK_RENDER_VOLUME": names["volume"],
          "WSTACK_TREE_EXAMPLE_SERVICE": f"{trees}/example-service", "WSTACK_TREE_WORKER_A": f"{trees}/worker-a"}.items()))

print("== slice compose")
es_dir, wa_dir = f"{slices_dir}/example-service", f"{slices_dir}/worker-a"
check("a relative short bind source becomes absolute",
      lambda: es_api["volumes"][0] == f"{es_dir}/stubs/legacy-d.json:/stubs/legacy-d.json:ro")
check("named volumes, absolute paths, variables, and anonymous volumes stay",
      lambda: es_api["volumes"][1:5] == ["${WSTACK_RENDER_VOLUME}:/render:ro", "data:/var/lib/data", "/abs/host:/abs",
                                         "/anonymous"] and es_api["volumes"][6] == {"type": "volume", "source": "data", "target": "/more"})
check("a relative long bind source becomes absolute",
      lambda: es_api["volumes"][5] == {"type": "bind", "source": f"{es_dir}/config", "target": "/config"})
check("R162: each slice port publishes on 127.0.0.1 only, short and long syntax",
      lambda: es_api["ports"] == [{"target": 8000, "host_ip": "127.0.0.1"}]
      and wa["worker-api"]["ports"] == ["127.0.0.1::8080/tcp", "127.0.0.1::9090"]
      and wa["aa-cache"]["ports"] == ["127.0.0.1::6379"])
check("a ${WSTACK_TREE_*} build context stays", lambda: es_api["build"] == "${WSTACK_TREE_EXAMPLE_SERVICE}")
check("a relative build context becomes absolute and keeps its dockerfile",
      lambda: wa["worker-api"]["build"] == {"context": f"{wa_dir}/docker", "dockerfile": "Dockerfile.dev"})
check("a build with no context gets the slice dir", lambda: wa["worker-init"]["build"]["context"] == wa_dir)
check("a relative env_file becomes absolute, as a string and in a list",
      lambda: wa["worker-api"]["env_file"] == f"{wa_dir}/worker.env" and wa["worker-init"]["env_file"]
      == ["/abs/one.env", {"path": f"{wa_dir}/extra.env", "required": False}])
check("each built service gets the image <prefix>-<app>-<service>",
      lambda: es_api["image"] == f"{names['image_prefix']}-example-service-example-api"
      and wa["worker-api"]["image"] == f"{names['image_prefix']}-worker-a-worker-api")
check("an image-only service keeps its image", lambda: wa["aa-cache"]["image"] == f"redis:7@{digest}")
check("every slice service uses the resolver, and a slice dns is replaced",
      lambda: all(service["dns"] == ["${WSTACK_RESOLVER_IP}"]
                  for compose in sliced.values() for service in compose["services"].values()))
check("the slice joins the stack network, project, and render volume, and keeps its own volumes",
      lambda: sliced["example-service"]["networks"]["default"] == {"name": names["network"]}
      and sliced["example-service"]["name"] == names["project"]
      and sliced["example-service"]["volumes"] == {"data": {}, names["volume"]: {"external": True, "name": names["volume"]}})
check("the input compose is not changed", lambda: composes == originals)


def refused(service_name):
    try:
        slice_compose(sid, "worker-a", {"services": {service_name: {"image": f"python:3.9-slim@{digest}"}}}, wa_dir)
    except ValueError as error:
        return service_name in str(error) and "worker-a" in str(error)
    return False


check("a slice service with an infra name is refused",
      lambda: all(refused(name) for name in ("pubsub", "gcs", "resolver", "recorder", "tools")))

print("== duplicate services")
clash = dict(slices, **{"client-c": {"dir": "", "stack": {}, "compose": {"services": {"worker-api": {}, "client": {}}}}})
check("no shared name gives no line", lambda: duplicate_services(slices) == [])
check("a shared name gives one line with both apps", lambda: duplicate_services(clash) == [
    "compose service worker-api is in more than one slice: client-c, worker-a"])

print("== corefile")
text = corefile(["deny.example", "hooks.chat.example", "deny.example", " Upper.Example. "])
patterns = re.findall(r'match "([^"]*)"', text)
blocks = re.findall(r"template ANY ANY \{[^}]*\}", text)


def matches(name):
    return any(re.search(pattern, name) for pattern in patterns)


check("the Corefile logs, then forwards to /etc/resolv.conf",
      lambda: text.startswith(". {\n    log\n") and text.endswith("    forward . /etc/resolv.conf\n}\n"))
check("one template block per deny host, each with rcode NXDOMAIN and fallthrough",
      lambda: len(blocks) == 3 == len(patterns) and all("rcode NXDOMAIN" in b and "fallthrough" in b for b in blocks))
check("the pattern is anchored with escaped dots", lambda: r"^(.*\.)?deny\.example\.$" in patterns)
check("deny.example and a.deny.example match", lambda: matches("deny.example.") and matches("a.deny.example."))
check("deny.example.com, xdeny.example, and denyxexample do not match",
      lambda: not matches("deny.example.com.") and not matches("xdeny.example.") and not matches("denyxexample."))
check("a host is lower case with no trailing dot", lambda: matches("upper.example.") and matches("b.upper.example."))
check("an empty deny list gives no template block", lambda: "template" not in corefile([]))


def bad_host_refused(host):
    try:
        corefile([host])
    except ValueError as error:
        return "not a host name" in str(error)
    return False


check("a deny entry that is not a host name is refused",
      lambda: all(bad_host_refused(host) for host in ('a"b.example', "a}.example", "a b.example", "*.example")))

print("== cdn")
from stack_compose import cdn_bucket


def with_cdn(**buckets):
    return {app: dict(slice_, stack={"cdn": {"bucket": buckets[app]}} if app in buckets else slice_["stack"])
            for app, slice_ in slices.items()}


def cdn_refused(changed_slices, text):
    try:
        cdn_bucket(changed_slices)
    except ValueError as error:
        return text in str(error) and "\n" not in str(error)
    return False


cdn_slices = with_cdn(**{"example-service": "example-bucket", "worker-a": "example-bucket"})
cdn_infra = infra_compose(plan, images, plan["edges"], cdn_slices)
cdn = cdn_infra["services"].get("cdn") or {}
check("no slice with cdn: no cdn service and no WSTACK_CDN_HOST",
      lambda: "cdn" not in services and cdn_bucket(slices) is None
      and not any("WSTACK_CDN_HOST" in variables for variables in env.values()))
check("two slices with the same bucket: one cdn service", lambda: cdn_bucket(cdn_slices) == "example-bucket"
      and sorted(cdn_infra["services"]) == ["cdn", "gcs", "pubsub", "recorder", "resolver", "tools"])
check("the cdn runs stack_cdn.py in the tools image, against gcs, for the bucket, at the cdn host",
      lambda: cdn["image"] == tools["image"] and cdn["command"] == [
          "python3", "/scripts/stack_cdn.py", "--upstream", "http://gcs:4443", "--bucket", "example-bucket",
          "--host", "cdn", "--port", "443", "--out", "/render/cdn"])
check("the cdn mounts the render volume and scripts/stack read-only, and publishes no port",
      lambda: f"{names['volume']}:/render" in cdn["volumes"] and bind(cdn["volumes"], "/scripts")
      == [{"type": "bind", "source": stack_dir, "target": "/scripts", "read_only": True, "bind": no_create}]
      and "ports" not in cdn)
check("the cdn is healthy once the bundle exists, so services start after it",
      lambda: cdn["healthcheck"]["test"] == ["CMD", "test", "-s", "/render/cdn/ca-bundle.pem"])
check("service_env with cdn gives WSTACK_CDN_HOST=cdn",
      lambda: service_env(plan, "worker-b", ports, cdn=True)["WSTACK_CDN_HOST"] == "cdn")
check("two different buckets stop with one line that names both apps and buckets",
      lambda: cdn_refused(with_cdn(**{"example-service": "example-bucket", "worker-a": "other-bucket"}),
                          "example-service (example-bucket), worker-a (other-bucket)"))
check("a cdn that is not a mapping with a bucket name is refused",
      lambda: all(cdn_refused(dict(slices, **{"worker-a": dict(slices["worker-a"], stack={"cdn": value})}), "worker-a")
                  for value in ("example-bucket", {}, {"bucket": "Bad Bucket"}, {"bucket": "a;b"})))
check("a slice service named cdn is refused", lambda: refused("cdn"))
PY

names_out="$(python3 "$stack_dir/stack_compose.py" names example-1)"
for pair in project=wstack-example-1 network=wstack-example-1-net volume=wstack-example-1-render \
  holder=wstack-example-1-holder; do
  assert "names CLI prints $pair" 'grep -qx -- "$pair" <<< "$names_out"'
done
assert "names CLI prints image_prefix" 'grep -qx "image_prefix=wstack-example-1" <<< "$names_out"'
assert "names CLI prints tools_image" 'grep -Eqx "tools_image=wstack-tools:[0-9a-f]{12}" <<< "$names_out"'
names_rc=0; python3 "$stack_dir/stack_compose.py" names _bad >/dev/null 2>&1 || names_rc=$?
assert "names CLI refuses a leading underscore, exit 2" '[ "$names_rc" -eq 2 ]'

driver_status=0
driver_out="$(python3 -I "$work_dir/driver.py" "$stack_dir" "$work_dir" 2>&1)" || driver_status=$?
while IFS= read -r line; do
  case "$line" in
    PASS$'\t'*) assert "${line#*$'\t'}" true ;;
    FAIL$'\t'*) assert "${line#*$'\t'}" false ;;
    *) echo "$line" ;;
  esac
done <<< "$driver_out"
assert "the driver ran to the end" '[ "$driver_status" = 0 ]'
finish
