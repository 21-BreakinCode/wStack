# Spike results

Each section records one fact that the plan did not know. Later tasks read the Result lines.
Spike helper files live in `tests/spikes/`. Run every `claude` and `herdr` spike command through `tests/spikes/clean-env.sh`, which removes the `HERDR_*` variables.

## S1: Does a PreToolUse hook `ask` prompt in bypassPermissions mode?

Command: `claude --plugin-dir tests/spikes/guard-ask --permission-mode bypassPermissions` in a tmux pane (own socket `-L wstack-test`), then the prompt `run: echo WSTACK_SPIKE`.

Output:
```
Bash(echo WSTACK_SPIKE)
 Hook PreToolUse:Bash requires confirmation for this command:
 spike [plugin:guard-ask]
 Do you want to proceed?
 > 1. Yes   2. No
```

Result: `ask-prompts`. The status bar showed `bypass permissions on`. `--permission-mode bypassPermissions` works alone. It does not need `--allow-dangerously-skip-permissions`.

Effect on plan: A guard hook can use `ask` to stop a dangerous command even in bypass mode.

Note: the first start in a new folder shows a trust prompt ("Is this a project you trust?"). Accepting it writes a trust entry to `~/.claude.json` for that folder.

## S-h: Does the `ask` prompt show a long reason in full?

Command: `tests/spikes/clean-env.sh claude --plugin-dir tests/spikes/guard-long-reason --permission-mode bypassPermissions` in a tmux pane (own socket `-L wstack-test`), then the prompt `run: echo WSTACK_SPIKE`. The hook `ask.sh` asks with a reason of 41 lines: a title line and 40 table rows, numbered 01 to 40, with 5 columns each. I answered No, so the echo never ran.

Output:
```
 │ Hook PreToolUse:Bash requires confirmation for this command:
 │ Substitution table:
 │ 01 | svc-01 | resource-01 | substitute-01 | gap-01
 │ ...
 │ 09 | svc-09 | resource-09 | substitute-09 | gap-09
 │ … (+30 more lines)
 Do you want to proceed?
 ❯ 1. Yes
   2. No
```

Result: `reason-truncated`. The prompt shows the title line and rows 01 to 09. Then it shows the marker `… (+30 more lines)`. Rows 10 to 40 are not visible. PageDown and Down did nothing to the reason (Down only moved the Yes/No cursor). Ctrl+O did not expand it either.

Effect on plan: A long table does not fit in the prompt. Tasks 15 and 16 use the fallback of spec section 8, gate step 7: the reason carries a short summary and the path of a file that holds the full table.

## S-e: Does a resolver container work behind Docker's embedded DNS?

Command: `tests/spikes/stack-dns/run.sh` (Docker Compose v5.5.0 on OrbStack 29.8.2, project `wstack-spike-dns`). The compose file has a CoreDNS resolver and a busybox probe on one user-defined network. The probe has `dns: 172.29.53.2`. The Corefile has `log`, a `template ANY ANY deny.example` block with `rcode NXDOMAIN`, and `forward . 1.1.1.1`. The script starts the resolver and reads its IP with `docker inspect`. Then it starts the probe. The probe runs `nslookup` for `resolver`, `deny.example`, and `example.com`. The script runs `docker compose down -v` on exit.

Output (trimmed):
```
resolver ip: 172.29.53.2
--- nslookup resolver
Server:		127.0.0.11
Name:	resolver
Address: 172.29.53.2
--- nslookup deny.example
** server can't find deny.example: NXDOMAIN
--- nslookup example.com
Name:	example.com
Address: 172.66.147.243
--- resolver log
[INFO] 172.29.53.3:36495 - 34244 "A IN deny.example. udp 30 false 512" NXDOMAIN qr,aa,rd 30 0.000329661s
[INFO] 172.29.53.3:55301 - 34245 "AAAA IN deny.example. udp 30 false 512" NXDOMAIN qr,aa,rd 30 0.000284329s
[INFO] 172.29.53.3:34754 - 38638 "A IN example.com. udp 29 false 512" NOERROR qr,rd,ra 83 0.009370845s
```

Result: `resolver-works`. CoreDNS passed, so dnsmasq was not tried.
- The probe still has `nameserver 127.0.0.11` (Docker's embedded DNS). The `dns:` IP is its upstream.
- The container name `resolver` resolves to `172.29.53.2` through the embedded DNS.
- `deny.example` gets NXDOMAIN, for both A and AAAA.
- `example.com` resolves through the forward.
- The resolver log shows A and AAAA queries for `deny.example` and `example.com`. The source is the probe IP, `172.29.53.3`. So the log tells which service asked.
- The CoreDNS image has no shell, so the Corefile comes from a read-only bind mount.

Pinned images (a later task builds `images.json` from these):
- `coredns/coredns:1.12.0@sha256:40384aa1f5ea6bfdc77997d243aec73da05f27aed0c5e9d65bfa98933c519d97`
- `busybox:1.37@sha256:a7dbc319b1438115a207e11930dc4bb3e643dcb3ec0bdd694bb36cd8fad289ec`

Effect on plan:
- The fixed subnet (`172.29.53.0/24`) and the fixed resolver IP (`172.29.53.2`) are spike scaffolding only. The real stack does not use them.
- Proven: a `dns:` upstream on a user-defined network works behind the embedded DNS, and the resolver log shows which container asked.
- Not proven: the real flow of spec section 9. Each stack gets a Docker-chosen subnet, so two stacks do not collide (spec section 3). `up` starts the infra and reads the resolver IP with `docker inspect`. Then it starts the services with that IP, for example `dns: ${RESOLVER_IP}`. The builder tests this with two stacks side by side.
- The `template` pattern in the Corefile is a plain regex that is not anchored. It also matches `deny.example.com`. The real deny list needs anchored patterns.

## S-b: Does one mitmproxy process record, stub, and fault-inject on several listeners?

Command: `tests/spikes/stack-recorder/run.sh` (Docker Compose v5.5.0 on OrbStack 29.8.2, project `wstack-spike-recorder`). The compose file has three backends `a`, `b`, and `c`. Each runs a 12-line Python script on `python:3.9-slim` that answers 200 with its name. It also has one mitmproxy container. The control file holds `{"9002": {"status": 503, "count": 1}}`. The script calls ports 9001, 9002, and 9003 twice each, then calls `/stub/orders` on 9001. Then it runs `docker compose stop -t 30 recorder` and reads the HAR. A `/stub/..%2Fx` call goes to 9001 before a recorder restart, so the restart drops it from the HAR. The script runs `docker compose down -v` on exit.

mitmproxy flags (the compose `command`):
```
mitmdump --mode reverse:http://a:8000@9001 --mode reverse:http://b:8000@9002 --mode reverse:http://c:8000@9003 -s /addon.py --set hardump=/out/http.har
```

Output (trimmed):
```
codes: 9001=200 9001=200 9002=503 9002=200 9003=200 9003=200
stub body: {"stub":"orders-sample","total":3}
traversal status: 400
fault file after: {"9002": {"status": 503, "count": 0}}
har entries: 7
PASS: all criteria met
```

Result: `recorder-works`.
- Repeating `--mode reverse:<url>@<port>` gives one listener per backend. All three work in one process.
- The addon reads the listener port from `flow.client_conn.sockname[1]`. It is the proxy-side port of the client connection. The 503 hit only port 9002, so the value is right.
- The addon reads `/control/fault.json` on each request. The first call to 9002 got 503. It wrote back `count: 0`. The second call got 200.
- `--set hardump=/out/http.har` works in 12.3.1. The HAR file appears only after a graceful stop. `docker compose stop -t 30` (SIGTERM) is enough. The HAR holds 7 entries: 6 proxied calls and 1 stub call.
- A stub answered by the addon (`flow.response` set in the `request` hook) never reaches a backend, and it still gets a HAR entry.
- The addon serves `/stub/<name>` from `/stubs/<name>.json`. It refuses a name that holds `..` or `/` with 400.
- The container user cannot write a bind mount that the host user owns, unless the folder is world-writable. The script makes the control and out folders `chmod 777` in a temp folder.
- A `restart` keeps the old container log. Here `mitmdump` printed no log lines to the container log at all, so a wait on log lines never works. The script waits with a bare socket connect to each listener from inside the container. A bare connect makes no HAR entry.

Pinned images (a later task builds `images.json` from these):
- `mitmproxy/mitmproxy:12.3.1@sha256:2711066c855659b5af8b1dbb84494ed3eff69b42ece439c60b4fe09a2db829d4`
- `python:3.9-slim@sha256:2d97f6910b16bd338d3060f261f53f144965f755599aab1acda1e13cf1731b1b`

Effect on plan:
- The recorder design of the spec holds. One mitmproxy container gives one listener per connection, stubs from files, faults from a control file, and a HAR.
- The stack must stop the recorder with a grace time before it reads the HAR. A kill loses the file.
- Spike-only shortcuts, which the real stack does not copy: the fixed host ports 9001 to 9003, the bind-mounted control and out folders, and the recorder restart that drops the readiness calls from the HAR. The real stack publishes container ports only (spec section 3). It writes the HAR into the per-stack tmpfs volume.
- Not run: `delay` and `drop` faults. Only the status fault ran.
- Not proven: HTTPS, request bodies, and many parallel calls. The fault file has no lock, so two parallel requests to one port race on the count.

## S-a: Does a container render a values template against the real Vault, then helm, into a tmpfs volume?

Command: `tests/spikes/stack-render/run.sh <env-repo> packages/example-service packages/example-service/values-development.yml.tpl` (OrbStack 29.8.2, arm64). `VAULT_ADDR` was set, and `~/.vault-token` held a real token. The user approved this real Vault read on 2026-11-28. The script does these steps:
1. It creates a tmpfs volume (`--opt type=tmpfs --opt device=tmpfs --opt o=size=64m`) and a holder container that keeps the volume mounted.
2. Static pass: it starts `vault server -dev` on an internal network. It scans the template for `secret (print "<path>")` and the `.Data.data.<field>` names in each block. It seeds the value `wstack-placeholder` at each path and field. Then consul-template renders the template, and `helm template` renders the chart, into `/render/static`.
3. Real pass: consul-template renders against the real Vault into `/render/real`. Then `helm template` runs.
4. yq turns each manifest set into JSON and parses each ConfigMap data entry as YAML. `keys.py` lists the key paths of both passes and compares them. The paths are ConfigMap entries and the leaf paths inside them, Secret `data` and `stringData` key names, and Deployment env var names. The static pass holds placeholders only, so `keys.py` prints its key paths in full. A real key path can hold a Vault value, so the real pass prints only its count. A path that only the real pass has prints as an 8-character sha256 prefix.
5. `leaks.py` reads every value of every Vault path that the template reads. It counts the values of 8 or more characters that occur in the script's terminal log. It also checks their base64, JSON-escaped, and URL-encoded forms, each line of a multi-line value, and the token.
6. If a step fails, the script prints the exit code and a fixed label only. The labels are `permission denied`, `secret missing`, `vault unreachable`, `template error`, `unknown error`, `helm error`, and `yq error`. A container gets the render label with `grep -q` on known phrases in the error file. No line of tool output reaches the terminal.
7. A trap removes the containers, the network, the volume, and the log.

The real consul-template container gets the token only as a read-only file mount: `-v ~/.vault-token:/vault-token:ro` and the flag `-vault-agent-token-file=/vault-token`. It gets `VAULT_ADDR` as an env var. It runs with `-once -log-level=warn -vault-renew-token=false -vault-retry=false`.

Output (trimmed, made-up names):
```
vault blocks: 17, unique paths: 11
volume /render: tmpfs tmpfs
seeded 11 paths
static render: ok, unresolved <no value> lines: 1
static helm template: ok, 18 objects
real render: ok, unresolved <no value> lines: 1
real helm template: ok, 18 objects
static keys: 62
  configmap/example-service-config/config.yaml
  configmap/example-service-config/config.yaml:db.user
  ...
real keys: 62
compare: same
leak check: start
leak check: 34 values checked, 6 skipped because the values template holds them, 0 found in log
PASS: real key set equals static key set, no Vault value in the log
```

Result: `container-render-works`.
- The consul-template container reached the real Vault from OrbStack. The host fallback of spec section 6 was not needed, so the script does not have it.
- The token file mount works. consul-template needs only command-line flags. The address comes from `VAULT_ADDR`.
- The real key set equals the static key set: 62 key paths in each pass, 0 differ. The ConfigMap gives 52 paths: 1 file entry and 51 leaf paths inside that file. The 4 Secrets give 5 key names. The Deployments give 5 env var names.
- The token read all 11 paths. No block failed.
- Leak check: 40 values have 8 or more characters, counting the token. 0 of them occur in the log. The values template text also holds 6 of the 40 values, for example a project ID and a service account type. These 6 are already in the values template, so they are not Vault-only, and the check skips them. In the first run the check had no skip rule. It counted 3 of those 6 as found, because they occur inside key names.
- The tmpfs volume lived in the OrbStack Linux VM memory. OrbStack runs containers in a Linux VM, as Docker Desktop does. `/proc/mounts` in a container shows `tmpfs` at `/render`. No step wrote a rendered file to a host path. ASSUME: macOS can page the VM memory to its swap file. Not checked.
- Error path, checked against a local fake Vault and fake templates: each failure printed one line with the exit code and a label. The runs gave `template error`, `helm error`, `secret missing`, `permission denied`, and `vault unreachable`. A fake value shaped as a YAML map gave `compare: differ`, and the real-only path printed as `sha256 9eb995ae`. A fake value that holds `: ` made the real `config.yaml` invalid YAML, and the run stopped with `yq error`.
- After the last container that mounts a tmpfs volume stops, the volume loses its files. A probe wrote a file in one container and listed it in a second container. Output: `without holder: missing`, `with holder: /render/f`, `after holder removed: missing`. So the script runs a holder container for the whole run.
- The values template is not plain consul-template text. It pipes values to `b64enc` and `toJson`. consul-template 0.43.1 stops with `function "b64enc" not defined`. It has these Sprig functions only as `sprig_b64enc` and `sprig_toJson`. So the script renames the two in a copy of the template inside the volume. One action reads a variable of the env repo's deploy tool, `$.<Tool>.Namespace`. consul-template renders it as `<no value>`.
- The chart needs `image.tag`, and the values template does not set it. The script passes `--set image.tag=wstack-spike`. ASSUME: the deploy tool sets it from the version file beside the chart.
- One block reads a whole secret map (`.Data.data | toJson`) into a Secret entry. The static pass seeds one placeholder field there. The key listing compares only the Secret key name, not the JSON keys inside it.

Pinned images (a later task builds `images.json` from these):
- `hashicorp/consul-template:0.43.1@sha256:59228ff7d5b1273fc1a6ddfcd07f85abf442be0445cdb2fc0f0331bace797135`
- `hashicorp/vault:2.2.2@sha256:dfa48c2fa2b0099ccb47681ec5c4804bf5aec9d6879ecfee07ad4b92a5427ad6`
- `alpine/helm:4.3.2@sha256:a3b9d617c0c30a6c488cebb429c4ba83995a26dc2184599af5fd408a361b2e67`
- `mikefarah/yq:4.30.8@sha256:cf6de587e3bf4e80e4395d82a6892e7897f5b5fb402e8243854d0bd7e0fa5bd1`
- `python:3.9-slim@sha256:2d97f6910b16bd338d3060f261f53f144965f755599aab1acda1e13cf1731b1b`

Effect on plan:
- The render of spec section 6 works in containers. The plan keeps the container path and drops the host pipe until a service needs it.
- The stack needs a holder container that mounts the tmpfs volume from render until `--down`. Without it, the rendered files are gone before the services start.
- The render needs a function map from the deploy tool's template names to consul-template names. This template needs 2 names. Other values templates can need more.
- The render needs the values that the deploy tool adds, such as `image.tag`. The rollout note of each service lists them.
- The render needs the deploy tool's template data, for example the namespace. If a `<no value>` line remains, the stack fails the render.
- A dev Vault with placeholders gives the expected key set without the cluster and without real secrets. The key gate (spec section 7) can use it.
- The skip of values that the values template holds is a rule of this spike's leak check only. Redaction (spec section 12) replaces every Vault value, also a value that the values template text holds. The env repo is private, so a value in its template is not public. Redaction then also masks the part of a key name that holds such a value.
- The render and the key listing print an exit code and a fixed label on a failure, never tool output. consul-template, helm, and yq errors can quote a value. The real key set prints only as a count, because a key path can hold a value.
- yq 4.30.8 does not scope `as $x` bindings per node. In a probe, `.name as $c | .env[]` listed the env var of one container under both container names. So the key listing runs in `python:3.9-slim`, and yq only converts YAML to JSON.
- Not proven: the compare with the development ConfigMap in the cluster. Ruling R2 replaced it with the static key set. Also not run against the real Vault: a path that the token cannot read, and the host fallback pipe.
- Spike-only shortcuts, which the real stack does not copy: the fixed `image.tag`, and the full-text rename of `b64enc` and `toJson`.

## S2: Playwright CLI basics

Command (every call used the named session `s2`, with PATH set to Node 26.13.1):
```
playwright-cli -s s2 open file://$PWD/tests/spikes/page.html
python3 -m http.server --bind 127.0.0.1 18771 --directory tests/spikes
playwright-cli -s s2 goto http://127.0.0.1:18771/page.html
playwright-cli -s s2 resize 375 800
playwright-cli -s s2 --raw eval "() => document.documentElement.scrollWidth"
playwright-cli -s s2 screenshot --filename=tests/tmp/s2/s.webp
playwright-cli -s s2 video-start tests/tmp/s2/v.webm
playwright-cli -s s2 video-stop
playwright-cli -s s2 close
```

Output (trimmed):
```
open file://...      ### Error  Access to "file:" protocol is blocked. Attempted URL: "file:///.../page.html"
--raw eval           375
screenshot           - [Screenshot of viewport](tests/tmp/s2/s.webp)     (file is RIFF WebP, 37 KB)
video-start (cache)  ### Error  Executable doesn't exist at ~/Library/Caches/ms-playwright/ffmpeg-1013/ffmpeg-mac
                     Video rendering requires ffmpeg binary. ... Please run: playwright-cli install-browser ffmpeg
video-start (temp cache with ffmpeg-1013 linked to system ffmpeg)
                     Video recording started.  ->  video-stop: - [Video](tests/tmp/s2/v.webm)   (VP9, 11 KB)
```

Result:
- `file://` fails. Playwright CLI blocks the `file:` protocol. Serve the page with `python3 -m http.server --bind 127.0.0.1 <port>`.
- No browser download happened, and the browser is not the cached Chromium. `playwright-cli` launched the system Google Chrome. Evidence: `navigator.userAgent` was `HeadlessChrome/157.0.0.0`, and `ps` showed `/Applications/Google Chrome.app/Contents/MacOS/Google Chrome` (version 157.0.8103.79) running headless for the session. The bundled playwright-core wants chromium revision 1254, and the cache never held it. So the later tasks need Google Chrome installed, not a Playwright Chromium. Preflight does not check for Chrome.
- `--raw eval` prints the bare number `375` and exits 0. I ran `--raw` before the command name only.
- `screenshot --filename=<path>` writes a real WebP file at the path. The extension picks the format.
- `video-start <path>` and `video-stop` write the video exactly at the path you gave. The path may be relative to the folder where you run the command.
- `video-start` needs `ffmpeg-1013` in `~/Library/Caches/ms-playwright`. At first only `ffmpeg-1011` was cached, and `video-start` failed with the error shown above. The controller then ran `playwright-cli install-browser ffmpeg`, and the video steps work with the real cache. `playwright-cli install-browser ffmpeg --dry-run` downloads nothing and prints `Install location:` with the path to check.
- Do not install ffmpeg through npx. It can fetch another Playwright version with another ffmpeg revision. Before the install, a temp `PLAYWRIGHT_BROWSERS_PATH` that linked the system ffmpeg as `ffmpeg-1013` also worked, and linking `ffmpeg-1011` did not. The tests no longer use that shim.
- Each page load of a fixture without a favicon logs one console error (404 for `/favicon.ico`). It is harmless.

Effect on plan: Tasks 6 to 10 serve pages over `http://127.0.0.1` and never open `file://`. Task 10 reads the page width with `--raw eval` and compares it to the number 375. Video capture needs `playwright-cli install-browser ffmpeg` once. `scripts/preflight.sh plan web` checks for it and prints `MISSING playwright ffmpeg: playwright-cli install-browser ffmpeg` when it is absent. Without it, evidence capture falls back to screenshots.

## S3: Excalidraw to SVG

Command: `bash tests/spikes/render-excalidraw.sh tests/spikes/sample.excalidraw tests/tmp/s3/sample.svg http://127.0.0.1:18772/page.html` (a local http server serves `tests/spikes/`). The script runs:
```
playwright-cli -s excalidraw-spike open <page url>
playwright-cli -s excalidraw-spike --raw run-code "<async (page) => { page.addScriptTag(...); page.evaluate(...) }>" | jq -r . > out.svg
playwright-cli -s excalidraw-spike close
```
The injected module script is `import * as U from 'https://cdn.jsdelivr.net/npm/@excalidraw/utils@0.1.8/dist/prod/index.js'; window.__U = U`. The evaluate step calls `window.__U.exportScene({ type: 'svg', data: { elements, appState, files } })` and returns `svg.outerHTML`.

Output: an SVG of 4347 bytes: `viewBox="0 0 400 125"`, 1 `<rect>`, 5 `<path>`, 7 `<g>`, and `<text ...>wStack</text>`. `xmllint --noout` reports it valid.

Result:
- Bundle source: `https://cdn.jsdelivr.net/npm/@excalidraw/utils@0.1.8/dist/prod/index.js` (`@excalidraw/utils` 0.1.8, `latest` on jsDelivr on 2026-11-18). It is an ES module of 19 MB, so I did not vendor it. Load it with `addScriptTag({type: 'module', content: "import ..."})` on a page served over http.
- The 0.1.8 API has no `exportToSvg`. Its exports are `MIME_TYPES, elementsOverlappingBBox, exportScene, exportToClipboard, getCommonBounds`. Use `exportScene({type: 'svg', ...})`.
- The SVG contains the text label as a real `<text>` element. The Virgil font is embedded as a base64 `@font-face`.
- `run-code` runs in a sandbox with no `require`, so it cannot read files. Pass the scene as inline JSON in the code string. `--raw` prints the result as a JSON string, so pipe it through `jq -r .`.
- The render needs network access to cdn.jsdelivr.net at build time. The sample scene has 4 elements.

Effect on plan: Task 10 renders `diagram.excalidraw` with `tests/spikes/render-excalidraw.sh` as the model: open any local page, inject the pinned module, call `exportScene`, decode with `jq -r .`. It pins version 0.1.8 in the URL. It treats a missing network as a build error.

## S4: cf R2 object commands

Command (PATH set to Node 26.13.1, cf 1.0.0-rc.1, not logged in):
```
cf r2 objects --help
cf schema r2 objects put
cf schema r2 objects bulk-delete
cf cli search "delete objects by prefix"
cf r2 objects put|delete|bulk-delete|list --help
cf r2 buckets --help ; cf r2 buckets delete --help ; cf r2 buckets jobs create --help
cf schema r2 objects list ; cf schema r2 buckets jobs create
cf auth whoami
```

Output (trimmed):
```
cf r2 objects: bulk-delete | delete <object-key> | get <object-key> | list | put <object-key>
put options:   --bucket-name (required) --content-type --content-length --cf-r2-storage-class --cf-r2-jurisdiction --body <string> --file <path> --dry-run
put schema:    PUT /accounts/{account_id}/r2/buckets/{bucket_name}/objects/{object_key}   (object-key is positional)
bulk-delete:   DELETE .../objects   options: --bucket-name --prefix (deprecated) --force --dry-run; body = JSON array of 1 to 1000 keys
list schema:   GET .../objects   query: --prefix --delimiter --per-page --cursor --start-after
cf cli search: cf r2 objects bulk-delete "Delete Objects" is the first match
cf auth whoami (logged out): exit 0, stdout {"authenticated": false, "error": "Not logged in", "profile": {...}}
cf r2 object ...        -> Error Unknown command: r2 object
cf r2 bucket delete ... -> Error Unknown command: r2 bucket delete
cf r2 objects rm|remove -> Error Unknown command
```

Result:
- Upload: `cf r2 objects put <object-key> --bucket-name <bucket> --file <path> --content-type <mime>`. The key is positional and may hold slashes. `--body <string>` is the inline alternative. `--dry-run` validates without sending.
- List by prefix: `cf r2 objects list --bucket-name <bucket> --prefix <prefix>`. Page with `--per-page`, `--cursor`, `--start-after`.
- `bulk-delete` takes a list of keys (a JSON array of 1 to 1000 keys in the request body). It does not take a prefix. Its `--prefix` flag is deprecated. With `--prefix`, the body is ignored and a prefix-delete job starts. An empty prefix empties the bucket.
- Prefix delete, the supported way: `cf r2 buckets jobs create <bucket> --job-type prefixDelete --prefix <prefix>/`. A non-empty prefix must end in `/`. An empty prefix empties the bucket. `cf r2 buckets jobs get <job-id>` polls it.
- `cf auth whoami` exits 0 in both states. Only the JSON field `.authenticated` tells the state. When logged in, it prints `"authenticated": true` (confirmed in Task 12).
- `cf r2 buckets create` takes the bucket name as `--name`, not as a positional argument (confirmed in Task 12).
- `cf r2 objects bulk-delete --bucket-name <bucket> --body '<JSON array of keys>'` sends the key list (confirmed with `--dry-run`). `cf r2 objects list` prints a JSON array, and `[]` when the prefix is empty.
- Non-interactive `bulk-delete` aborts at a confirm prompt unless it gets `--force` (confirmed in a live run in Task 12).
- `cf r2 objects list --per-page 1000` is accepted as a flag (confirmed with `--dry-run`). A real listing of 1000 keys is not confirmed. The live run listed one object.
- cf real command words are plural only: `objects`, `buckets`. The singular forms `cf r2 object` and `cf r2 bucket` do not exist. cf has no `rm` or `remove` alias and no raw API command.
- cf accepts global flags between command words, for example `cf --profile p r2 buckets delete --help` and `cf r2 --profile p buckets delete --help`.

Real cf commands that delete R2 data:
1. `cf r2 objects delete <object-key> --bucket-name <bucket>` deletes one object.
2. `cf r2 objects bulk-delete --bucket-name <bucket>` deletes up to 1000 listed keys. With `--prefix` it deletes by prefix.
3. `cf r2 buckets jobs create <bucket> --job-type prefixDelete --prefix <prefix>` deletes by prefix or empties the bucket.
4. `cf r2 buckets delete <bucket-name>` deletes an empty bucket.
`cf r2 buckets lifecycle update` can set expiry rules. It is not a direct delete and the guard does not cover it.

Guard coverage: before this task `scripts/guard.sh` covered forms 1, 2, and 4 when the words were adjacent. It missed form 3, and it missed global flags between words (`cf --profile p r2 buckets delete b`). I added both, with tests in `tests/test_guard.sh`. I added no singular forms, because cf rejects them.

Preflight bug (R13): `scripts/preflight.sh` treated exit 0 from `cf auth whoami` as logged in, so it never printed `MISSING cf auth`. It now counts cf as logged in only when stdout parses with jq and `.authenticated` is `true`. The fake `tests/fixtures/bin/cf` prints either state with `FAKE_CF_AUTH=loggedin|loggedout`.

Effect on plan: Task 12 uploads with `cf r2 objects put <key> --bucket-name <bucket> --file <path> --content-type <mime>`. It deletes one object with `objects delete` and a prefix with `buckets jobs create ... --job-type prefixDelete --prefix <prefix>/`. It never uses `bulk-delete --prefix`, which is deprecated. Every delete form asks the user first through the guard.

## S5: herdr launch sequence

Command (every call used `--session wstack-test`, started with `herdr --session wstack-test server` in the background):
```
herdr --session wstack-test worktree create --cwd $REPO --branch wstack/spike --label spike --no-focus
herdr --session wstack-test agent start spike --kind claude --pane w2:p1 -- --name spike
herdr --session wstack-test agent prompt spike "reply with OK" --wait --timeout 120000
herdr --session wstack-test agent read spike --source recent-unwrapped --lines 40
herdr --session wstack-test workspace create --cwd $DIR --label spike2 --env WSTACK_TASK_ID=x --no-focus
herdr --session wstack-test agent start rc --kind claude --pane w4:p1 -- --remote-control wstack-rc-spike
```

Output (trimmed):
```
worktree create: .result.workspace.workspace_id = "w2"
                 .result.root_pane.pane_id      = "w2:p1"
                 .result.tab.tab_id             = "w2:t1"
                 .result.worktree.path          = ".../.herdr/worktrees/spike-repo/wstack-spike"
                 .result.worktree.branch        = "wstack/spike"
workspace create: .result.workspace.workspace_id = "w3", .result.root_pane.pane_id = "w3:p1"
                  (keys: root_pane, tab, type, workspace)
agent prompt: .result.agent.agent_status = "done", and the pane showed "OK"
agent start --remote-control: argv ["claude","--remote-control","wstack-rc-spike"], pane showed "/remote-control is active"
pane run w3:p1 'echo TASK=$WSTACK_TASK_ID'  ->  TASK=x
```

Trust prompt, from the first `agent start spike --kind claude --pane w2:p1 -- --name spike` in the new worktree:
```
{"error":{"code":"agent_not_ready","message":"agent spike is blocked during startup and is not ready for prompts"},"id":"cli:agent:start"}
herdr agent read spike --source recent-unwrapped --lines 40   ->   "Is this a project you created or one you trust?"  "> No, exit"  "Yes, I trust this folder"
herdr pane send-keys w2:p1 Down Enter
herdr agent list   ->   "agent_status":"idle","interactive_ready":true,"name":"spike"   (about 6 seconds later)
```
The agent name stays registered after the error.

Result:
- Ids: workspace `.result.workspace.workspace_id`, root pane `.result.root_pane.pane_id`, worktree path `.result.worktree.path` (also `.result.workspace.worktree.checkout_path`). Both `worktree create` and `workspace create` return `root_pane`.
- `--env WSTACK_TASK_ID=x` reaches the pane shell.
- `agent start` accepts `--remote-control <name>` after `--`. The flag passes through to claude.
- `--session wstack-test` works for the workspace, worktree, agent, and pane subcommands.
- Surprise 1: the worktree lands in `~/.herdr/worktrees/<repo>/<branch-with-dash>`, not next to the repo.
- Surprise 2: the first `agent start` in an untrusted folder fails. See the trust prompt block in Output.
- `herdr worktree remove --workspace <id> --force` removed the worktree. It only accepts the worktree workspace (the workspace made by `workspace create` gives `not_linked_worktree`).
- A fresh named session lists no workspace. The first TUI attach adds `w1`.

Effect on plan: Launch scripts take ids from the JSON paths above. Scripts call herdr through a wrapper that adds `--session "$WSTACK_HERDR_SESSION"` when that variable is set. launch-task.sh: after `agent start` returns `agent_not_ready`, run `herdr agent read <name> --source recent-unwrapped --lines 40`. If the text shows "Yes, I trust this folder", run `herdr pane send-keys <pane> Down Enter`, then poll `herdr agent list` until the agent shows `"interactive_ready":true`. I did not test `herdr agent wait` for the polling step.

## S6: herdr persistence

Command: start `sleep 600` in pane `w3:p1`. Attach a TUI client (`herdr session attach wstack-test` inside tmux), then kill the tmux server (this kills the client). Then run `herdr --session wstack-test pane list` and `pgrep -fl "sleep 600"`.

Output:
```
{"pane_id":"w1:p1"} {"pane_id":"w2:p1"} {"pane_id":"w3:p1"}   (all listed after client kill)
365 sleep 600
```

Result: `survives-client-close`. The headless server keeps panes and their processes after the client dies.

Effect on plan: Background task panes live on when the user closes the herdr window.

## S7: answer-me-with-html

Command (answer-me-with-html 0.6.1, PATH set to Node 26.13.1):
```
AMJS=~/.claude/plugins/cache/answer-me-with-html/answer-me-with-html/0.6.1/answer-me-with-html/scripts/am.mjs
node $AMJS --help
node $AMJS config
AM_HOME=$PWD/tests/tmp/s7/am-home node $AMJS render tests/spikes/review-sample.md -o tests/tmp/s7/page2.html --no-open
AM_HOME=$PWD/tests/tmp/s7/am-home node $AMJS render tests/spikes/review-sample.md --template doc -o tests/tmp/s7/doc.html --no-open
playwright-cli -s s7 open http://127.0.0.1:18773/<page>.html ; resize 375 800 ; --raw eval "() => document.documentElement.scrollWidth"
```
`tests/spikes/review-sample.md` has the five headings (`## Findings`, `## Decisions`, `## Evidence`, `## Diagram`, `## Guided diff`), a `<!-- wstack:diagram -->` line, and an `<svg>`.

Output (trimmed):
```
am config: open on, theme auto, mode auto, style 80, scale 1, ... (no value changed; config file ~/.answer-me-with-html/config.json does not exist yet)
render with a bare <svg> line in the draft:
  html 5 warnings: "<svg> is shown as text; raw markup belongs in an html fence"
render with the svg inside a ```svg fence:  ✓ .../tests/tmp/s7/page2.html   sheet · blueprint · 5 panels   STE ✓ 0 warnings
page2.html: scrollWidth at 375 px = 452     doc.html (--template doc): scrollWidth at 375 px = 375
```

Result:
- Render command: `node "$AMJS" render <draft.md> -o <path>.html --no-open [--template doc]`. `-o` names an HTML file and the CLI creates missing parent folders. It writes to the chosen path.
- A bare inline `<svg>` in the draft does not survive. It shows as text. Put the SVG inside a fenced ```` ```svg ```` block. Then it is embedded as a real `<svg>`.
- The HTML comment `<!-- wstack:diagram -->` survives as a real comment inside the panel body (`<div class="am-md"><!-- wstack:diagram --></div>`). It also sits escaped in the hidden source copy. Note that the comment ends up before the svg's own container, not inside it. Task 10 should replace the fenced svg block in the draft with the rendered SVG, or replace the comment in the page after the render. Replacing in the draft before render is the tested path.
- No sticky top navbar. Both templates have a fixed floating toolbar (Theme, Mode, Reply and similar buttons, `position: fixed; top: 12px`). The `doc` template with 3 or more sections adds a sticky outline rail (`nav.am-toc`, `top: 72px`) that shows as small ticks on the right. It has no heading text at 375 px.
- Width at 375 px: the default `sheet` template overflows (`scrollWidth` 452, over 375). The overflow comes from `.am-col` and `.am-panel` at 452 px. The `doc` template fits (375).
- Default output folder is `~/.answer-me-with-html/pages/`. With `-o`, the page goes to the chosen path. The CLI still wrote `state.json` into the data directory. I set `AM_HOME` to a temp folder (`tests/tmp/s7/am-home`) so nothing was written under `~/.answer-me-with-html`. I ran no `config set`.

Effect on plan: Task 10 renders with `--template doc -o <task-dir>/review.html --no-open`, puts the diagram in a ```` ```svg ```` fence, and checks `scrollWidth` at 375 px with S2's method. `doc` passes at 375 without extra CSS. If a real page still overflows (a wide table, a wide diagram), Task 10 writes `templates/mobile.css`. The sheet template needs that CSS.

## S8: Session token count

Command: the transcript path is `~/.claude/projects/<encoded cwd>/$CLAUDE_CODE_SESSION_ID.jsonl`. The environment variable `CLAUDE_CODE_SESSION_ID` holds the session id. A hook payload also carries `transcript_path`.

The transcript repeats each assistant message (one line per content block), so group by `message.id` first.

```
jq -s '[.[]|select(.message.usage!=null)]|group_by(.message.id)|map(.[-1].message.usage)|map(.input_tokens+.cache_creation_input_tokens+.cache_read_input_tokens+.output_tokens)|add' "$TRANSCRIPT"
```

Output: a test run on this session's transcript gave `50` messages and a total of `8531732` tokens. Cache reads dominate this total. For output only, sum `.output_tokens`.

Result: available from the transcript JSONL with the one-line jq above.

Effect on plan: Token reports read the transcript. They must dedupe by `message.id`.

## S9: userConfig in test runs

Command:
```
tests/spikes/clean-env.sh claude -p "/start-task" --plugin-dir tests/spikes/cfg-plugin \
  --settings '{"pluginConfigs":{"wstack":{"options":{"vault_path":"/tmp/vault-A"}}}}'
tests/spikes/clean-env.sh claude plugin eval tests/spikes/cfg-plugin --runs 1 --no-publish --trust-plugin --ablation none --json eval1.json
CLAUDE_PLUGIN_OPTION_vault_path=/tmp/envv tests/spikes/clean-env.sh claude plugin eval tests/spikes/cfg-plugin --runs 1 --no-publish --trust-plugin --ablation none --json eval2.json
tests/spikes/clean-env.sh claude -p "/start-task" --plugin-dir tests/spikes/cfg-plugin </dev/null
tests/spikes/clean-env.sh claude plugin eval --help   (lists no --settings option)
```
The eval case (`tests/spikes/cfg-plugin/evals/s9`) sends `/start-task`. I read the reply from the `--json` file. Line 3 of the output below came from the `-p` command with no settings. Lines 4 and 5 came from the first and second eval commands.

Output:
```
with --settings: VAULT=/tmp/vault-A
                 ROOT=/Users/.../tests/spikes/cfg-plugin
without settings (-p): VAULT=${user_config.vault_path}
plugin eval, no settings flag exists (first eval command): VAULT=${user_config.vault_path}
plugin eval with env CLAUDE_PLUGIN_OPTION_vault_path=/tmp/envv (second eval command): VAULT=${user_config.vault_path}
```

Result:
- `claude -p --plugin-dir`: `--settings '{"pluginConfigs":{"<plugin name>":{"options":{...}}}}'` works. It writes nothing to the user's settings.
- `${user_config.vault_path}` is replaced in skill text when a value is set. It stays literal when no value is set.
- `${CLAUDE_PLUGIN_ROOT}` is replaced in skill text.
- `claude plugin eval` has no `--settings` flag and ignored the env var `CLAUDE_PLUGIN_OPTION_vault_path`. No mechanism found for plugin config in eval.
- Env route for eval: see the two runs below.

Env test: plugin `tests/spikes/eval-env`, skill `probe` runs `echo "WSTACK=$WSTACK_VAULT_PATH EVAL=$EVAL_WSTACK_VAULT_PATH"` with Bash and replies with the line. Two committed cases: `shell-env` (no `env:` key) and `case-env` (`prompt.md` has `env: {EVAL_WSTACK_VAULT_PATH: /tmp/wstack-env-probe}`).

Run 1, operator shell sets the variable:
```
tests/spikes/clean-env.sh env WSTACK_VAULT_PATH=/tmp/wstack-env-probe claude plugin eval tests/spikes/eval-env --case shell-env --runs 1 --trust-plugin --no-publish --ablation none --allow-tools Bash --json out.json
-> reply "WSTACK= EVAL=", score 0
```
Run 2, case `env:` key sets the variable:
```
tests/spikes/clean-env.sh claude plugin eval tests/spikes/eval-env --case case-env --runs 1 --trust-plugin --no-publish --ablation none --allow-tools Bash --json out.json
-> reply "WSTACK= EVAL=/tmp/wstack-env-probe", score 1
```
An earlier attempt to put `WSTACK_VAULT_PATH` in the case `env:` key failed with: `execution.env key "WSTACK_VAULT_PATH" is not allowed - only EVAL_* keys can be set from case.yaml`.

Result: `env-blocked` for a `WSTACK_*` variable set in the operator shell (run 1). The `EVAL_WSTACK_VAULT_PATH` name set in the case `env:` key reaches the eval child (run 2). I ran no `EVAL_WSTACK_TASKS_DIR` case.

Effect on plan: Eval cases set `EVAL_WSTACK_VAULT_PATH` in the case `env:` block. Skills read `WSTACK_VAULT_PATH` first, then `EVAL_WSTACK_VAULT_PATH`. For `WSTACK_TASKS_DIR`, the same `EVAL_WSTACK_TASKS_DIR` route is untested. The first eval that needs it must confirm it.

## S10: Bare skill name

Command: `tests/spikes/clean-env.sh claude -p "/start-task" --plugin-dir tests/spikes/cfg-plugin` and the same with `/wstack:start-task`.

Output: both printed the skill's lines.

Result: `bare-works`. I tested in `-p` mode only, not in an interactive session. A bare name can clash with another plugin's skill of the same name.

Effect on plan: Docs can show `/start-task`. The `wstack:` prefix stays valid.

## S11: Cloudflare Zero Trust free plan user limit

Command: WebFetch of cloudflare.com/plans/zero-trust-services, developers.cloudflare.com/cloudflare-one/account-limits, and a web search.

Output: the fetched Cloudflare pages state no user count. The search summary says Cloudflare's pricing page lists Zero Trust free for up to 50 users. The page `https://en-us.www.cloudflare.com/teams-pricing/` returned 403 to me, so I did not read it directly. Third-party sources disagree on what happens at user 51.

Result: 50 users. Source: https://www.cloudflare.com/plans/zero-trust-services/ (the pricing page, confirmed only through a search summary, not read directly). ASSUME: the limit is still 50 today. Confirm in the Cloudflare dashboard before relying on it.

Effect on plan: Spec section 17 item 7 reads "50 users (unconfirmed: from a search summary, the pricing page returned 403)".

## S12: Is the Artifact tool available in claude -p and in the eval sandbox?

Command: `claude -p "say ok" --output-format stream-json --verbose` (HERDR variables unset), then `jq` on the `init` event tool list. Then `claude -p "Call ToolSearch with query select:Artifact. Do nothing else."`. Then `bash tests/run-evals.sh --case 'mobile-*'` and a search of its kept trace.

Output: the `init` event lists 45 tools, `ToolSearch` among them and no `Artifact`. The ToolSearch call returned `No matching deferred tools found`. In the eval run (allowlist without Artifact) the session wrote `Artifact tool is not available, so spec.html was not published` into run-log.md and made no Artifact call.

Result: plain `claude -p` has no Artifact tool (one run). The `mobile-publish` case sets `allowed_tools` without `Artifact` and `ToolSearch`, so the eval run had no Artifact tool by its own configuration. I did not check whether the sandbox itself offers one, and I did not test an interactive session.

Effect on plan: The `mobile-publish` eval takes the `stop` line branch because its allowlist excludes `Artifact`. It cannot test a real publish. A real publish needs an interactive session with the Artifact tool.

## D-FM: Frontmatter format

Decision: every task file starts with frontmatter between two `---` lines. Each line is `key: value`. A line has no inline comment. A list value is one-line JSON, for example `stopped_for_user: []` and `targets: [{"target":"pr","url":"...","undo":"..."}]`.

Reason: this format is valid YAML, and jq parses it. Bash scripts read and write it with `scripts/lib/frontmatter.sh`, with no YAML library.

Effect on plan: the spec section 6.1 examples show `# ...` comments. The template files leave them out. Scripts reject nothing else, so a status change goes through `scripts/frontmatter-set.sh`, which accepts only the eight status values.

## D-NAV: Sticky top navbar and diagram render

Decision: `scripts/build-review-page.sh` adds the sticky top navbar after the render. It gives each section heading an `id`, inserts a `<nav class="wstack-nav">` after `<body>`, and inserts `templates/mobile.css` as a `<style>` before `</head>`. It then runs `check-page-width.sh` at 375 px on the final page.

Reason: answer-me-with-html has no sticky top navbar (decision S7), and `references/settings.md` of that plugin lists no setting that adds CSS or HTML. Spec section 10.1 requires the navbar.

Diagram render: `scripts/render-excalidraw.sh` opens `about:blank`. The module import of `@excalidraw/utils` 0.1.8 works there, so it needs no local server. It exits 1 for a broken scene and 2 for a network or browser failure. On exit 2 the build writes `Diagram not rendered: <reason>` in the Diagram section, prints a warning, and still builds the page. `WSTACK_EXCALIDRAW_BUNDLE_URL` points the bundle at another URL. Tests use it to simulate a network failure.

## D-DOCS: README diagrams and the R2 lifecycle command

Decision 1: `tests/test_docs.sh` does not compare file times of an `.excalidraw` file and its `.svg`. Git keeps no file times, so on a fresh clone the times are random. The test renders each `.excalidraw` to a temporary SVG with `scripts/render-excalidraw.sh` and checks for exit 0. It then checks that the committed `.svg` exists and holds every text label of its source. It reads the labels with `jq -r '.elements[] | select(.type=="text") | .text'`. If the render exits 2 (CDN or network down), the check prints `SKIP` with the cause and does not fail.

Decision 2: the test does not scan `docs/superpowers/` for the removed diagram tool. The design document and the plan there are historical and still name that tool. The test scans `README.md`, `CHANGELOG.md`, and `docs/` without `docs/spec.md` and `docs/superpowers/`.

Decision 3: the README names no company and no email address. Setup to-do 6 tells the user to check their company policy and to list work repositories in `local_evidence_only_repos`.

R2 lifecycle command (setup to-do 3). Found with `cf r2 buckets lifecycle update --help`, `cf schema r2 buckets lifecycle update`, and `cf docs search`. PATH had Node 26.13.1. I ran it with `--dry-run` only and never ran it for real:
```
cf r2 buckets lifecycle update my-bucket --rules '[{"id":"expire-evidence","enabled":true,"conditions":{"prefix":"evidence/"},"deleteObjectsTransition":{"condition":{"type":"Age","maxAge":2592000}}}]' --dry-run
```
Output:
```
{
  "command": "cf r2 buckets lifecycle update",
  "method": "PUT",
  "url": "https://api.cloudflare.com/client/v4/accounts/<account-id>/r2/buckets/my-bucket/lifecycle",
  "pathParams": { "bucket-name": "my-bucket" },
  "bodyKind": "json",
  "body": { "rules": [ { "id": "expire-evidence", "enabled": true, "conditions": { "prefix": "evidence/" },
    "deleteObjectsTransition": { "condition": { "type": "Age", "maxAge": 2592000 } } } ] }
}
```
`update` replaces all lifecycle rules of the bucket (`PUT .../lifecycle`). `maxAge` is in seconds: 2592000 is 30 days, the `evidence_retention_days` default. On 2026-11-19, `cf r2 buckets lifecycle get wstack-evidence` returned both rules in this shape after the real update, so the shape works on a live bucket.

Checked on a real bucket on 2026-11-19, two facts:
1. A new R2 bucket already has the rule `{"id":"Default Multipart Abort Rule","enabled":true,"conditions":{},"abortMultipartUploadsTransition":{"condition":{"type":"Age","maxAge":604800}}}`. `update` replaces every rule, so the command in the first version of setup to-do 3 deleted this rule. Without it, incomplete multipart uploads never expire.
2. Without a terminal, `cf r2 buckets lifecycle update` prints a confirmation prompt and `Aborted.` unless `--force` is given.

Setup to-do 3 now runs `lifecycle get` first, then a `--dry-run` update with both rules, then the real update. It names `--force` for scripts.

Effect on plan: the user runs the command after approving the bucket change. Nothing in the plugin calls it.

## E2E: first real task run (2026-11-19)

Run: `/wstack:start-task --mobile compare R2 and S3 lifecycle rules in one short note` from the main herdr session, with wStack 0.1.0 installed from GitHub. Task `2026-11-19-r2-s3-lifecycle`, work type `thinking`. `launch-task.sh` exited 0 and opened herdr workspace `wT` with agent `r2-s3-lifecycle`.

In the new session: Confirmation, user approval at 2026-11-19T14:58:55Z, Execute, Verify, Deliver (`new Obsidian note`) at 15:11:48Z. The reviewer found one correctness finding. The session fixed it, and the second review had 0 findings. `retries` was 1.

Both pages were published as Claude artifacts (spec and review). This was the first test of the real artifact publish, because `claude -p` has no Artifact tool (S12). `report.md` had the undo step and the cleanup command `herdr workspace close wT`.

`tokens_used` was 14729229. It counts cache reads, as S8 says.

Defect: the launched session did not get the idea text. Version 0.1.1 fixes it: `new-task-folder.sh --idea` writes the idea under `## Goal` in `spec.md`.

Spec section 17 item 5 (open the review page on the phone through Remote Control): the user asked the `r2-s3-lifecycle` session through Remote Control to show `review.html`. The session opened the published review artifact. The phone showed the artifact viewer. The local `review.html` file does not reach the phone.
Result: on a phone, the review page needs mobile mode.

Spec section 17 item 4 (edit a note on the phone while Obsidian is closed on the Mac): the Obsidian app on the Mac was not running (checked at 00:47:19, and every 5 seconds from 00:49:14 to 00:51:15, local time 2026-11-20). The phone edit reached the file on the Mac disk at 00:48:55. The cause: a LaunchAgent `com.obsidian.headless-sync` runs `obsidian-headless` 0.0.14 with `sync --path <vault> --continuous`.
Result: a wStack session reads phone edits without the Obsidian app, while that agent runs. If the agent stops, phone edits wait until a sync client runs.

Effect on plan: none beyond the 0.1.1 fix.

## S-EW: EnterWorktree limits

Command: `bash tests/spikes/enter-worktree-probe.sh`. It makes two temp repos, A and B, each with one commit and one linked worktree (`wt-a` and `wt-b`) outside the repo folder. It runs three `claude -p` cases from the folder of A, with HERDR variables unset and `--permission-mode bypassPermissions`.

Output:
- Case 1, `EnterWorktree` with path `wt-a` (a worktree of A, outside `<repo>/.claude/worktrees/`): entered. `pwd` printed the `wt-a` path.
- Case 2, `EnterWorktree` with path `wt-b` (a worktree of B): refused with `Cannot enter worktree: <wt-b> is not a registered worktree of <repo-a>`.
- Case 3, enter `wt-a`, `ExitWorktree` with `action: "keep"`, enter `wt-a` again: the second enter worked. `pwd` printed the `wt-a` path.

Result: `limits-confirmed`. I ran each case once. I saw no sign of the WorktreeCreate hook in the output. I did not test an interactive session.

Effect on plan: `/start-task` can enter a task worktree of its own repository from any folder, and can enter it again after `ExitWorktree` keep. It cannot enter a worktree of another repository. The design needs no change.

## D-CMD: Fewer commands (0.22.0, 2026-12-04)

wStack had 15 commands that the user typed. Seven steps stopped and named another command to run first, for example "run /wstack:init-service in the repository first". The user asked for fewer commands, and for wStack to run a missing step itself.

Decision: 8 skills that the user starts. Each merged skill keeps the steps of each old command, unchanged, in its `references/` folder. A reference file cannot read `${user_config.*}` values, so the skill file resolves them and passes them on.

- `align-contract` takes `init-org`, `init-service`, `mode init`, and the redraw of stale deep dives. It is safe to run again.
- `contract` takes `open-contract` and `draw-contract`. It is the one skill that Claude can start from plain words, because it only reads, except for a draw on request.
- `start-task` takes `continue-work` (`--continue`) and `audit-review` (`--task <id>` on an `in-review` task).
- `stack` takes `build-stack` and `run-stack`. `handover` takes `create-handover` and `wrap-up-handovers`. `mode` takes `phone-link` (`mode phone`).

Options the user turned down: thin aliases of the old names for one version, and a merge of the contract and setup skills only.

A step that writes still asks the user once. With `decision: sleep`, a question with options does not ask, and the contract gate goes on without a missing contract.

Page links print as `file://` URLs from `scripts/page-url.sh`, because the Herdr terminal opens a `file://` link on Cmd-click but not a plain path with `#anchor`.

Follow-up: the skill text is 248 KB, about 62k tokens. A code task loads about 116 KB of it: start-task, its confirmation, execute, verify, and decisions steps, deliver-task, build-task-page, and capture-evidence. A later task sets a size budget and rewrites the skills to fit it.

## S-inbox: Can the Plannotator Inbox replace the page server, the phone link, the pasted Reply, and R2?

Command: plannotator 0.29.19 (`plannotator-darwin-arm64` from the GitHub release, sha256 checked) in a throwaway HOME and data folder, with `PLANNOTATOR_INBOX_CONNECT=0`, `PLANNOTATOR_INBOX_NOTES=0`, and `PLANNOTATOR_BROWSER=none`. `plannotator inbox call send_message -` posted a wStack task page as an attachment with one `:::question` card. `playwright-cli` opened the thread at 390 px, picked Approve, and pressed Send. `plannotator inbox call read_thread -` read the thread back.

Output (trimmed):
```
{"thread_id":"msg_…","questions":[{"key":"q-3630a993","prompt":"Approve this spec? (v1234)"}],"attachments":[{"kind":"html",…}],"url":"http://localhost:63961/#thread=msg_…"}
"state": "sent", "answer": {"prompt": "Approve this spec? (v1234)", "selected": ["Approve"]}
```

Result: `inbox-carries-it`. The page renders inside the Inbox at phone width. The answer keeps the exact question text, so the version tag still rejects an answer to an older page. `supersedes` closes the open cards of the thread. An Inbox that was never turned on answers `inbox_not_running:` with exit 1.

Other facts from the plannotator docs (2026-12-06):

- The share link is a deprecated flow. An HTML share uploads to plannotator.ai, expires after 7 days, and comes back only through a manual "Import Review". It never wakes the agent, so it is no R2 replacement.
- The Inbox binds 127.0.0.1. `plannotator inbox --tailscale` publishes it over the tailnet for the owner's Tailscale account only.
- A reply wakes a Claude Code session only with the plannotator Claude Code plugin. Without it, the agent reads the thread with `read_thread`.

Effect on plan: 0.26.0 asks every task question in the Inbox (`inbox-post.sh`, `inbox-read.sh`) and removes `phone-link.sh`, the page server, the pasted Reply of the task page, and the R2 evidence scripts. The retro page keeps its pasted Reply until the retro work in another branch lands.

## S-review-surface: Which Plannotator surface carries the review of a task?

Source: plannotator 0.29.19 help text and source (`apps/hook/server/annotate-output.ts`, `review-output.ts`, `inbox-cf-access-command.ts`), and the demo video of plannotator plan review (2026-12-06).

Result:

- Base64 share link: not used. The link holds the plan, compressed, so a static site shows it with no server. The colleague's annotations come back as another link that you import by hand, and nothing wakes the agent. A task page with images does not fit in a link.
- `plannotator annotate --gate` per page: not used. It blocks a process until a decision, and the Inbox attachment already takes page annotations.
- `plannotator review --gate`: not used, for the same reason.
- Guided code review in the Inbox (`submit_guide`): used. `inbox-guide.sh` sends the task branch diff to the task thread before the ship ask. Line comments come back in the Inbox reply, and the reply wakes the session.
- Phone access: Tailscale or Cloudflare Access, both set up by the user. `docs/runbook-inbox-remote.md` lists the steps.
- Theme: `themes/plannotator-night-shift.json` (id `wstack-night-shift`) takes each color from `themes/night-shift.json`. A Plannotator theme cannot set fonts.

## D-RENAME: work_mode away|here and scope solo|team (0.29.0, 2026-12-06)

The band read `night (flipped) · until 22:00` in the afternoon. The key `audience` read as "push or not", but it decides every risky step that others see. The user picked new names.

Decision: the mode is `work_mode` with the values `away` and `here`. The window key `night` is `away_window`, with the same `HH:MM-HH:MM` format. The key `audience` is `scope`, and its value `me` is `solo`. What each value does stays the same.

- Rename reach: every name that a person sees. That covers the keys, the `status` lines `work_mode:` and `scope:`, the band words, the flip line, the guard deny text, and `away-decisions.md`. Internal function names such as `night_on` stay. The inside mode words `night|day` of `mode_with_source` stay too.
- The old keys, the value `me`, and the words `night` and `day` work for one release. `status` prints a `note:` line for each one. The band reads the old `mode:` and `audience:` lines too, for a session on an older install.
- `settings_set` writes only the new keys. A new key replaces the first line of either name, and it drops every later line of either name. So a file never holds both names.
- The risk record keeps `--source night`, because old records in the risk contract hold it.

Known clash: `scope` also names the `## Scope` section of every spec, and the retro scope (`owner/repo` or `all`). Text that names the setting says "the scope setting (solo|team)" in full.
