"""The Docker Compose model of one stack (spec sections 3, 4, and 9): the per-stack names, the infra services, the
recorder listeners, the WSTACK_* variables of each app, each slice compose made ready to merge into one project, and
the resolver Corefile. Standard library only. Compose reads the JSON that these functions return as YAML."""
from __future__ import annotations

import hashlib
import itertools
import os
import re
import sys
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from stack_state import STACK_ID, state_dir  # noqa: E402
from stack_slice import CDN_BUCKET  # noqa: E402
from stack_table import app_variable  # noqa: E402

STACK_DIR = os.path.dirname(os.path.abspath(__file__))
INFRA_SERVICES = ("pubsub", "gcs", "resolver", "recorder", "tools", "cdn")  # cdn starts only when a slice declares it
LOCAL_PROJECT = "wstack-local"
PUBSUB_PORT, GCS_PORT = 8085, 4443
STUB_PORT, FIRST_EDGE_PORT = 18000, 18001
STUB_KEY, RUNNER_KEY = "stub", "runner"
# Nothing listens on port 9. The addon answers every stub request, so a request it misses fails with a 502.
STUB_MODE = f"reverse:http://127.0.0.1:9@{STUB_PORT}"
ADDON_SOURCE = os.path.join(STACK_DIR, "recorder", "wstack_addon.py")
ADDON_TARGET = "/wstack_addon.py"
HAR_PATH = "/render/recorder/http.har"
TOOLS_DOCKERFILE = os.path.join(STACK_DIR, "images", "tools.Dockerfile")
RESOLVER_IP = "${WSTACK_RESOLVER_IP}"  # stack-up.sh sets it after it reads the resolver IP (spike S-e)
APP_LABEL = "wstack.app"
DENY_HOST = re.compile(r"[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*")
LOCAL_HOST_IP = "127.0.0.1"  # ruling R162: no published port is reachable from the network
CDN_HOST, CDN_PORT, CDN_DIR = "cdn", 443, "/render/cdn"


def local_port(port):
    """A ports entry published on 127.0.0.1 only, on a host port that Docker picks (ruling R162). The slice lint
    refuses a fixed host port and another host address, so those forms pass through unchanged."""
    if isinstance(port, dict):
        return port if port.get("host_ip") else {**port, "host_ip": LOCAL_HOST_IP}
    parts = str(port).split("/")[0].split(":")
    if len(parts) == 1:
        return f"{LOCAL_HOST_IP}::{port}"
    if len(parts) == 3 and not parts[0] and not parts[1]:
        return f"{LOCAL_HOST_IP}{port}"
    return port


def compose_names(stack_id: str) -> dict:
    """The names that keep two stacks apart (spec section 3)."""
    if not STACK_ID.fullmatch(stack_id):
        raise ValueError(f"bad stack id: {stack_id}")
    prefix = f"wstack-{stack_id}"
    tools_tag = hashlib.sha256(Path(TOOLS_DOCKERFILE).read_bytes()).hexdigest()[:12]
    return {"project": prefix, "network": f"{prefix}-net", "volume": f"{prefix}-render", "holder": f"{prefix}-holder",
            "image_prefix": prefix, "tools_image": f"wstack-tools:{tools_tag}"}


def _project_keys(names: dict) -> dict:
    """The top-level keys that put a compose file into the stack's project, network, and render volume. The volume
    is external, so compose down -v keeps it. The volume key is its name, so a slice mounts ${WSTACK_RENDER_VOLUME}."""
    return {"name": names["project"], "networks": {"default": {"name": names["network"]}},
            "volumes": {names["volume"]: {"external": True, "name": names["volume"]}}}


def _services(compose) -> dict:
    services = compose.get("services") if isinstance(compose, dict) else None
    return {name: service or {} for name, service in (services or {}).items()}


def _read_only_bind(source: str, target: str) -> dict:
    """A read-only bind mount that fails on a missing host path. Without create_host_path false, Docker creates the
    missing path as a folder, in the long syntax too."""
    return {"type": "bind", "source": source, "target": target, "read_only": True, "bind": {"create_host_path": False}}


def _container_port(port):
    """The container port of one ports entry: 8000, "8000", "8000/tcp", "8000-8001", or {"target": 8000}."""
    text = str(port.get("target") if isinstance(port, dict) else str(port).split("/")[0].split(":")[-1].split("-")[0])
    return int(text) if text.isdigit() else None


def _upstream(app: str, slices: dict):
    """http://<service>:<first container port> of the first service in name order that has the label
    wstack.app: <app> and a container port, or None for an app with no such service (a Pub/Sub-only worker)."""
    for name, service in sorted(_services((slices.get(app) or {}).get("compose")).items()):
        labels = service.get("labels") or {}
        labels = dict(str(label).partition("=")[::2] for label in labels) if isinstance(labels, list) else labels
        container_ports = [port for port in map(_container_port, service.get("ports") or []) if port]
        if labels.get(APP_LABEL) == app and container_ports:
            return f"http://{name}:{container_ports[0]}"
    return None


def recorder_ports(edges: list, slices: dict) -> dict:
    """{"stub": 18000, "<from>-><to>": port} with ports 18001 and up for each real edge, sorted by (from, to),
    whose target app has an upstream. Then "runner-><app>" for each app with an upstream, in sorted app order
    (the runner calls each app through the recorder, ruling R68). Each stub edge maps to 18000 (ruling R96)."""
    real_edges = sorted({(edge["from"], edge["to"]) for edge in edges if edge.get("class") == "real"})
    listeners = [f"{source}->{target}" for source, target in real_edges if _upstream(target, slices)]
    listeners += [f"{RUNNER_KEY}->{app}" for app in sorted(slices) if _upstream(app, slices)]
    stub_edges = sorted({(edge["from"], edge["to"]) for edge in edges if edge.get("class") == "stub"})
    return {STUB_KEY: STUB_PORT, **{key: FIRST_EDGE_PORT + index for index, key in enumerate(listeners)},
            **{f"{source}->{target}": STUB_PORT for source, target in stub_edges}}


def cdn_bucket(slices: dict):
    """The bucket that the cdn service serves: the cdn.bucket of each slice that declares cdn, or None when no slice
    does. A malformed cdn entry or two different buckets is a ValueError with one line."""
    buckets = {app: ((slice_ or {}).get("stack") or {}).get("cdn") for app, slice_ in sorted(slices.items())}
    buckets = {app: cdn for app, cdn in buckets.items() if cdn is not None}
    bad = [app for app, cdn in buckets.items()
           if not (isinstance(cdn, dict) and CDN_BUCKET.fullmatch(str(cdn.get("bucket") or "")))]
    if bad:
        raise ValueError(f"stack.yaml: cdn needs a bucket name: {', '.join(bad)}")
    named = {app: cdn["bucket"] for app, cdn in buckets.items()}
    if len(set(named.values())) > 1:
        raise ValueError("stack.yaml: slices declare different cdn buckets: "
                         + ", ".join(f"{app} ({bucket})" for app, bucket in named.items()))
    return next(iter(named.values()), None)


def service_env(plan: dict, app: str, ports: dict, cdn: bool = False) -> dict:
    """The WSTACK_* variables of spec section 4 for the services of one app. WSTACK_URL_<TO> is the recorder
    listener of a real edge from this app, or the stub route of a stub edge. A real edge with no listener has none.
    WSTACK_CDN_HOST is there only when cdn is true, so a swap to it fails in a stack with no cdn service."""
    names = compose_names(plan["stack_id"])
    variables = {"WSTACK_NETWORK": names["network"], "WSTACK_PROJECT": LOCAL_PROJECT,
                 "WSTACK_PUBSUB_HOST": f"pubsub:{PUBSUB_PORT}", "WSTACK_GCS_HOST": f"gcs:{GCS_PORT}",
                 "WSTACK_RENDER_VOLUME": names["volume"], **({"WSTACK_CDN_HOST": CDN_HOST} if cdn else {})}
    trees = {f"WSTACK_TREE_{app_variable(name)}": service["chosen_tree"]
             for name, service in (plan.get("services") or {}).items() if (service or {}).get("chosen_tree")}
    urls = {}
    for edge in [edge for edge in plan.get("edges") or [] if edge.get("from") == app]:
        variable, port = f"WSTACK_URL_{app_variable(edge['to'])}", ports.get(f"{app}->{edge['to']}")
        if edge.get("class") == "stub":
            urls = {**urls, variable: f"http://recorder:{STUB_PORT}/stub/{app}/{edge['to']}"}
        elif edge.get("class") == "real" and port:
            urls = {**urls, variable: f"http://recorder:{port}"}
    return {**variables, **trees, **urls}


def _recorder_service(images: dict, edges: list, slices: dict, volume: str) -> dict:
    """mitmdump with the spike S-b flags: the stub listener, one reverse listener per listener edge, the addon, and
    the HAR in the render volume. Each slice's stubs/ folder is mounted read-only at /stubs/<app>."""
    listeners = sorted(recorder_ports(edges, slices).items(), key=lambda item: item[1])
    reverse_listeners = [(key, port) for key, port in listeners if port != STUB_PORT]  # stub edges share the stub listener
    modes = [STUB_MODE] + [f"reverse:{_upstream(key.split('->', 1)[1], slices)}@{port}"
                           for key, port in reverse_listeners]
    stub_dirs = [(app, os.path.join(slice_["dir"], "stubs")) for app, slice_ in sorted(slices.items())
                 if (slice_ or {}).get("dir")]
    return {"image": images["mitmproxy"],
            # lazy: the stub listener never opens its upstream, because the addon answers in the request hook
            "command": ["mitmdump"] + [arg for mode in modes for arg in ("--mode", mode)]
                       + ["-s", ADDON_TARGET, "--set", f"hardump={HAR_PATH}", "--set", "connection_strategy=lazy"],
            "ports": [local_port(str(port)) for port in [STUB_PORT] + [port for _key, port in reverse_listeners]],
            "stop_grace_period": "30s",  # mitmdump writes the HAR only on a graceful stop (spike S-b)
            "volumes": [_read_only_bind(ADDON_SOURCE, ADDON_TARGET), f"{volume}:/render"]
                       + [_read_only_bind(stubs, f"/stubs/{app}") for app, stubs in stub_dirs if os.path.isdir(stubs)]}


def infra_compose(plan: dict, images: dict, edges: list, slices: dict) -> dict:
    """The infra compose of one stack (spec section 9). slices is {app: {"dir", "stack", "compose"}}."""
    names = compose_names(plan["stack_id"])
    volume = names["volume"]
    resolver_dir = str(state_dir(plan["stack_id"]) / "resolver")
    services = {
        "pubsub": {"image": images["pubsub-emulator"],
                   "command": ["gcloud", "beta", "emulators", "pubsub", "start",
                               f"--host-port=0.0.0.0:{PUBSUB_PORT}", f"--project={LOCAL_PROJECT}"],
                   "ports": [local_port(str(PUBSUB_PORT))]},
        "gcs": {"image": images["fake-gcs-server"],
                "command": ["-scheme", "http", "-port", str(GCS_PORT), "-backend", "memory",
                            "-external-url", f"http://gcs:{GCS_PORT}"],
                "ports": [local_port(str(GCS_PORT))]},
        # a folder mount: a single-file mount served an old copy after a replace (ruling R76, Task 18a probe)
        "resolver": {"image": images["coredns"], "command": ["-conf", "/etc/coredns/Corefile"],
                     "volumes": [_read_only_bind(resolver_dir, "/etc/coredns")]},
        "recorder": _recorder_service(images, edges, slices, volume),
        "tools": {"image": names["tools_image"], "command": ["sleep", "infinity"],
                  "volumes": [f"{volume}:/render", _read_only_bind(STACK_DIR, "/scripts")]},  # the tap (R63)
    }
    bucket = cdn_bucket(slices)
    if bucket:
        # The CA key stays in a temp folder inside this container. Healthy once the bundle exists, so the slice
        # services start after it and find /render/cdn/ca-bundle.pem.
        services = {**services, "cdn": {
            "image": names["tools_image"],
            "command": ["python3", "/scripts/stack_cdn.py", "--upstream", f"http://gcs:{GCS_PORT}", "--bucket", bucket,
                        "--host", CDN_HOST, "--port", str(CDN_PORT), "--out", CDN_DIR],
            "volumes": [f"{volume}:/render", _read_only_bind(STACK_DIR, "/scripts")],
            "healthcheck": {"test": ["CMD", "test", "-s", f"{CDN_DIR}/ca-bundle.pem"], "interval": "1s",
                            "retries": 60}}}
    return {**_project_keys(names), "services": services}


def _host_path(path, slice_dir: str):
    """path made absolute against the slice dir, unless it is absolute, starts with ~ or a $ variable, or is a URL."""
    text = str(path)
    if os.path.isabs(text) or text.startswith(("~", "$")) or "://" in text:
        return path
    return os.path.normpath(os.path.join(slice_dir, text))


def _volume(volume, slice_dir: str):
    """A bind mount with a relative source made absolute. In the short syntax, only a source that starts with . is a
    relative host path. Any other source is absolute, a home path, a variable, or a named volume."""
    if isinstance(volume, dict):
        is_bind = volume.get("type") == "bind" and "source" in volume
        return {**volume, "source": _host_path(volume["source"], slice_dir)} if is_bind else volume
    source, colon, rest = str(volume).partition(":")
    return f"{_host_path(source, slice_dir)}:{rest}" if colon and source.startswith(".") else volume


def _slice_service(service: dict, image: str, slice_dir: str) -> dict:
    """One slice service with its relative host paths made absolute, its per-stack image tag, and the resolver."""
    changes = {"dns": [RESOLVER_IP]}
    if "ports" in service:
        changes["ports"] = [local_port(port) for port in service["ports"] or []]
    if "volumes" in service:
        changes["volumes"] = [_volume(volume, slice_dir) for volume in service["volumes"] or []]
    env_file, build = service.get("env_file"), service.get("build")
    if isinstance(env_file, str):
        changes["env_file"] = _host_path(env_file, slice_dir)
    elif isinstance(env_file, list):
        changes["env_file"] = [{**entry, "path": _host_path(entry["path"], slice_dir)}
                               if isinstance(entry, dict) and "path" in entry else _host_path(entry, slice_dir)
                               for entry in env_file]
    if isinstance(build, dict):
        changes["build"] = {**build, "context": _host_path(build.get("context") or ".", slice_dir)}
    elif build:
        changes["build"] = _host_path(build, slice_dir)
    if build:
        changes["image"] = image
    return {**service, **changes}


def slice_compose(stack_id: str, app: str, compose: dict, slice_dir: str) -> dict:
    """One slice compose, ready to merge into the stack project. Compose resolves the relative paths of every file
    against the first file's folder, so each relative host path becomes absolute against slice_dir. A slice service
    with an infra name is a ValueError. A slice service is never renamed, because its name is its host name."""
    names = compose_names(stack_id)
    clashes = sorted(set(_services(compose)) & set(INFRA_SERVICES))
    if clashes:
        raise ValueError(f"{app}: compose.yml: service {', '.join(clashes)} has a wStack infra name")
    project = _project_keys(names)
    services = {name: _slice_service(service, f"{names['image_prefix']}-{app}-{name}", slice_dir)
                for name, service in _services(compose).items()}
    return {**compose, "name": project["name"], "services": services,
            "networks": {**(compose.get("networks") or {}), **project["networks"]},
            "volumes": {**(compose.get("volumes") or {}), **project["volumes"]}}


def duplicate_services(slices: dict) -> list:
    """One line per compose service name that two or more slices share. Compose merges same-name services from
    several files without a warning, so stack-up.sh stops on any line."""
    owners = sorted((name, app) for app, slice_ in slices.items() for name in _services((slice_ or {}).get("compose")))
    shared = [(name, [app for _name, app in group]) for name, group in itertools.groupby(owners, key=lambda o: o[0])]
    return [f"compose service {name} is in more than one slice: {', '.join(apps)}"
            for name, apps in shared if len(apps) > 1]


def corefile(deny_list: list) -> str:
    """The resolver Corefile: log every query, answer NXDOMAIN for each deny host and its subdomains, and forward the
    rest. Each pattern is anchored, because spike S-e found that a plain pattern also matched deny.example.com.
    fallthrough sends a query that a template does not match to the next plugin."""
    hosts = sorted({str(host).strip().rstrip(".").lower() for host in deny_list} - {""})
    bad_hosts = [host for host in hosts if not DENY_HOST.fullmatch(host)]
    if bad_hosts:
        raise ValueError(f"stack-deny.txt: not a host name: {', '.join(bad_hosts)}")
    patterns = [r"^(.*\.)?" + host.replace(".", r"\.") + r"\.$" for host in hosts]
    templates = "".join(f'    template ANY ANY {{\n        match "{pattern}"\n'
                        "        rcode NXDOMAIN\n        fallthrough\n    }\n" for pattern in patterns)
    return ". {\n    log\n" + templates + "    forward . /etc/resolv.conf\n}\n"


def main(argv: list) -> int:
    """names <stack id>: the compose_names of one stack as key=value lines, for the shell scripts."""
    if len(argv) != 2 or argv[0] != "names":
        print("usage: stack_compose.py names <stack id>", file=sys.stderr)
        return 2
    try:
        names = compose_names(argv[1])
    except ValueError as error:  # expected: printed to stderr, exit 2
        print(f"stack_compose: {error}", file=sys.stderr)
        return 2
    print("\n".join(f"{key}={value}" for key, value in names.items()))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
