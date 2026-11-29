# Write a stack slice

A slice is the folder that tells `/wstack:build-stack` how to run one service. You write it by hand in the vault, at `Services/<app>/stack/`, next to the service's contract. The scripts check it and stop with a reason on each problem. Read this file, then copy the example slices in `${CLAUDE_PLUGIN_ROOT}/tests/fixtures/stack/vault/01Project/Acme/Services/`.

## Which services need a slice

Every service in the stack needs a slice: the root and each neighbor. A neighbor with no slice stops the plan with `stack: no slice: <path> does not exist`. Write the slice of a neighbor first, or ask its owner for it. To build without a neighbor, list it under `outside:` in the root slice's `stack.yaml`. A neighbor folder with neither `stack.yaml` nor `compose.yml` counts as no slice.

A repository that runs nothing in a container gets no slice. Examples are a static bundle library and a package that other services import. The local stack does not cover it.

## Layout

```
Services/<app>/stack/
  stack.yaml    env source, key classification, gaps, stubs
  compose.yml   this app's containers
  stubs/        canned responses for edges to apps outside the stack
  features/     one Python file per scenario scope
```

## stack.yaml

```yaml
env_source:
  app: env-repo                          # the env repo app in the Service Mapping
  chart: packages/example-service
  values: packages/example-service/values-development.yml.tpl
  compare_ref: origin/development        # the branch that this values file deploys from
keys:
  example-config/config.yaml:            # <ConfigMap or Secret name>/<data key>
    storage.bucket_name: { swap: example-local }
    "*.timeout": { allow: "a number, no resource" }
  env:                                   # container env vars
    STORAGE_EMULATOR_HOST: { swap: "${WSTACK_GCS_HOST}" }
gaps:
  postgres: "development database version: 14.x"
render:
  values: { image.tag: wstack-local }
stubs:
  legacy-d: stubs/legacy-d.json
```

- `env_source`: all slices of one stack use the same env repo. If the service has no development values file, use the closest values file that is not production. Set `compare_ref` to the branch that file deploys from. Add a `gaps` line that names the environment you used. If exactly one env repo tree is on its `origin/HEAD` branch, clean, and at `origin/<branch>`, the build picks it with no question. A new values key or Vault path changes the substitution table, so the build asks again.
- `keys`: every rendered key must match one entry. `swap: <value>` replaces the value. `allow: <reason>` keeps a plain value. `allow_real: <reason>` keeps a value that reaches a real resource. Globs are allowed.
- A marked value needs `swap` or `allow_real`, because `allow` is not enough. The gate marks each value from Vault. It also marks each value that looks like a URL, host, bucket, topic, project ID, email, or chat channel.
- A marker can come from the key name or the value form alone, for example an empty `PUBSUB_SUBSCRIPTION_ID` or `ext://sys.stderr`. If the value reaches no real resource, swap the key to its own value.
- A Vault value needs `swap` or an `allow_real` entry with its exact key path. An `allow_real` glob such as `"*"` never covers a Vault value, so the gate lists that key as unclassified.
- A ConfigMap file in YAML or JSON gives one key per leaf, in dot form. So does a Secret file whose key ends in `.yml`, `.yaml`, or `.json`. Any other Secret file is one key, named after itself: `edgerc/edgerc: { edgerc: { swap: ... } }`.
- If the code picks its behavior from an environment name, for example `NODE_ENV`, check what that name selects in the code. Swap the values that it points at a real resource.
- `gaps`: what the local run does not reproduce for this app.
- `render`: values and template functions that the deploy tool adds at deploy time.
- `stubs`: one stub file for each edge to an app outside the stack.
- `outside`: a list of apps that never join the stack, at any depth, for example `outside: [worker-b]`. Only the root slice's list counts. A call from the stack to such an app is a stub edge, and a call from it into the stack is an outside edge. The report shows both as not proved, and coverage does not count them.
- A values template can loop over a Vault list field: `{{ range .Data.data.<field> }}` directly inside the `with secret` block, with a bare `{{ . }}` for each item. List keys come out as `<key>[0]`, `<key>[1]`, and so on.
- A values template can read a nested field, for example `{{ .Data.data.mongo.uri }}`. The gate marks list items and nested leaves as Vault values, so they need `swap` or `allow_real`.
- An env var with `valueFrom.secretKeyRef` or `valueFrom.configMapKeyRef` gets its value from the Secret or ConfigMap of the same name in the same chart. Classify it once, under `env`. A ref to an object that the chart does not render, `fieldRef`, and `resourceFieldRef` get no value.

You do not have to classify every key before the first build. Write `env_source` and the keys that you know. `/wstack:build-stack` renders the template, and the key gate lists every key that has no entry and stops. Add those keys and run it again. The gate prints key paths only, never values.

## compose.yml

```yaml
services:
  api:
    build: ${WSTACK_TREE_EXAMPLE_SERVICE}
    image: python:3.9-slim@sha256:<64 hex digits>
    platform: linux/amd64
    labels:
      wstack.app: example-service
    ports:
      - "8000"
    entrypoint: ["sh", "-c", ". /render/example-service/env && exec python -m app"]
    volumes:
      - ${WSTACK_RENDER_VOLUME}:/render:ro
      - type: volume
        source: ${WSTACK_RENDER_VOLUME}
        target: /app/config/config.yaml
        read_only: true
        volume: { subpath: example-service/files/example-config/config.yaml }
```

- The rendered configuration is in the render volume, after the swaps. Each file is at `/render/<app>/files/<ConfigMap or Secret name>/<data key>`. The env vars are in `/render/<app>/env`, as `export NAME='value'` lines.
- wStack does not put them into your container. Mount each file where the code reads it, with a `subpath` volume mount. Source the env file in the entrypoint, then start the service command of the Dockerfile. If the command or entrypoint does not hold the image CMD text, `stack-up` prints a warning that names the CMD. Copy the new CMD into the slice. A worker or init container that runs its own command on purpose gets the label `wstack.cmd: own`, and the warning skips it.

- Build each service from `${WSTACK_TREE_<APP>}` with the repository's own Dockerfile. `<APP>` is the app name in upper case, with `_` for `-`.
- Label each container `wstack.app: <app>`.
- Publish the container port only, never a fixed host port. Never set `container_name`.
- Pin every image with a tag and a digest. `docker buildx imagetools inspect <image>:<tag>` prints the digest.
- If the base image or the Dockerfile has no arm64 build, set `platform: linux/amd64`.
- If an amd64 Chrome crashes with "No usable sandbox", give the service `cap_add: [SYS_ADMIN]`, `security_opt: ["seccomp=unconfined"]`, and the env `CHROME_DEVEL_SANDBOX: ""`. Under emulation the setuid sandbox helper fails, but the namespace sandbox works.
- Use the wStack variables for every local address: `WSTACK_NETWORK`, `WSTACK_PROJECT`, `WSTACK_PUBSUB_HOST`, `WSTACK_GCS_HOST`, `WSTACK_RENDER_VOLUME`, `WSTACK_TREE_<APP>`, and `WSTACK_URL_<APP>`. A stack with a cdn also has `WSTACK_CDN_HOST`.

### The fake CDN

If a service builds public file addresses as `https://<cdn domain>/<object path>`, and another service downloads them, use the fake CDN. Declare the bucket in `stack.yaml`:

```yaml
cdn: { bucket: example-bucket }
keys:
  env:
    CDN_DOMAIN: { swap: "${WSTACK_CDN_HOST}" }
```

- The stack then starts a `cdn` service. It serves `https://${WSTACK_CDN_HOST}/<object path>` from that bucket in the storage emulator. A missing object gets status 404.
- All slices of one stack must name the same bucket. Two different buckets stop `stack-up` with one line.
- The cdn uses a throwaway local CA. To trust it, mount `${WSTACK_RENDER_VOLUME}:/render:ro` and set these env vars on each service that downloads from it:

```yaml
    environment:
      SSL_CERT_FILE: /render/cdn/ca-bundle.pem
      REQUESTS_CA_BUNDLE: /render/cdn/ca-bundle.pem
      NODE_EXTRA_CA_CERTS: /render/cdn/ca.pem
```

- `ca-bundle.pem` holds the system CAs and the cdn CA, so other HTTPS calls still work.

## stubs/

If an edge's app is not in the stack, `WSTACK_URL_<APP>` points at the recorder stub route. A call to `${WSTACK_URL_<APP>}/<path>` reads `stubs/<app>/<path>`, then `stubs/<app>/<path>.json`. A call to the bare URL reads `stubs/<app>.json`. A path with no file gets status 404. The report lists each stub edge as "stubbed, not proved".

## features/

```python
from wstack_stack import stack


def round_trip_completes():
    """
    Given: one video folder in the storage substitute
    When:  the client posts it to /folders
    Then:  the task reaches done within 300 s
    Edges: example-service -> worker-a
    Kind:  happy
    """
    stack.http("example-service", "POST", "/folders")
```

- Each top-level function with all five header lines is one scenario. A partial header stops the build.
- `Kind` is `happy` or `failure`. `Edges` names app pairs in the call direction. In a stack of one app, write `Edges: none` and nothing else on that line.
- The helper calls are `stack.http`, `stack.publish`, `stack.wait_message`, `stack.calls`, `stack.inject`, `stack.wait_until`, and `stack.run_id`.
- The helper also has `stack.storage_list`, `stack.storage_put`, `stack.run`, and `stack.stub`.
- `stack.run(app, command, timeout=600, service=None, env=None)` starts a one-shot job of a slice service, for example a CronJob command such as `["yarn", "op:gen"]`. It returns the exit code and the last 200 lines of redacted output. If the app has more than one compose service, pass `service`. `env` is a dict of names to one-line values, at most 20, and no name can start with `WSTACK_`. The report shows the env names, never the values.
- `stack.storage_put(bucket, path, data)` uploads bytes to the storage emulator. If the bucket does not exist, it creates the bucket first.
- `stack.stub(to_app, path, body, status=200)` makes the recorder answer `${WSTACK_URL_<TO_APP>}/<path>` with `body` for the current scenario only. It comes before the `stubs/` files. The path is relative and has no `..`. A scenario that calls it is not marked injected, because the stub stands in for an app outside the stack.
- Each real edge needs a passing happy scenario and a passing failure scenario. A real edge is an edge between two apps that both run in the stack. Otherwise `/wstack:run-stack` writes no pass stamp.
- A stack with no real edge can still get a pass stamp. The output and the report then say that the run proved no cross-service call.
## The org deny list

`stack-deny.txt` in the org folder, next to `Services/`, lists the hosts that no container can resolve. Write one host per line. A host blocks its subdomains too. A line that starts with `#` is a comment. If the file does not exist, no host is blocked, so write it before the first build. List the real hosts of your development resources.
