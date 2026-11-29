"""Compare the key paths of a static and a real rendered manifest set. Never prints a value.

Usage: keys.py <static manifests.json> <real manifests.json>
Each file is a JSON array of Kubernetes objects. ConfigMap data entries that hold a
YAML document are already parsed into maps. The static set comes from placeholders, so its
key paths print in full. A real key path can hold a Vault value, so the real set prints as a
count, and a path found only in the real set prints as a sha256 prefix.
Exit 0 when both key sets are equal, 1 otherwise.
"""
import hashlib
import json
import sys

HASH_PREFIX_LENGTH = 8


def leaf_paths(node, prefix):
    if isinstance(node, dict):
        for key, value in node.items():
            yield from leaf_paths(value, f"{prefix}.{key}" if prefix else str(key))
    elif isinstance(node, list):
        for index, value in enumerate(node):
            yield from leaf_paths(value, f"{prefix}.{index}")
    else:
        yield prefix


def key_paths(manifests):
    for manifest in manifests:
        if not isinstance(manifest, dict):
            continue
        kind = manifest.get("kind")
        name = (manifest.get("metadata") or {}).get("name")
        if kind == "ConfigMap":
            for file_name, content in (manifest.get("data") or {}).items():
                yield f"configmap/{name}/{file_name}"
                if isinstance(content, (dict, list)):
                    for leaf in leaf_paths(content, ""):
                        yield f"configmap/{name}/{file_name}:{leaf}"
        elif kind == "Secret":
            for section in ("data", "stringData"):
                for key in manifest.get(section) or {}:
                    yield f"secret/{name}/{section}/{key}"
        elif kind == "Deployment":
            for container in manifest["spec"]["template"]["spec"].get("containers") or []:
                for env in container.get("env") or []:
                    yield f"deployment/{name}/{container['name']}/env/{env['name']}"


def load_keys(path):
    with open(path) as manifests_file:
        return sorted(set(key_paths(json.load(manifests_file))))


def main():
    static_keys = load_keys(sys.argv[1])
    real_keys = load_keys(sys.argv[2])
    print(f"static keys: {len(static_keys)}")
    for key in static_keys:
        print(f"  {key}")
    print(f"real keys: {len(real_keys)}")
    only_static = sorted(set(static_keys) - set(real_keys))
    only_real = sorted(set(real_keys) - set(static_keys))
    if not only_static and not only_real:
        print("compare: same")
        return 0
    print(f"compare: differ ({len(only_static)} only in static, {len(only_real)} only in real)")
    for key in only_static:
        print(f"  only in static: {key}")
    for key in only_real:
        print(f"  only in real: sha256 {hashlib.sha256(key.encode()).hexdigest()[:HASH_PREFIX_LENGTH]}")
    return 1


if __name__ == "__main__":
    sys.exit(main())
