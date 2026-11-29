#!/usr/bin/env bash
# Live test of stack_tap.py against the pinned Pub/Sub emulator image. Not run by run-all. Needs Docker, no Vault.
# The tap runs with the stack-up.sh command line in the pinned python:3.9-slim image, and starts before the emulator
# is ready. The test publishes 3 made-up messages: the JSONL gets 3 lines and a real subscriber still gets 3
# messages. Every name it creates starts with wstack-test-tap-.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$repo_root/tests/_assert.sh"
docker info >/dev/null 2>&1 || { echo "SKIP: Docker is not running"; exit 0; }

stack_dir="$repo_root/scripts/stack"
run_id="$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
name="wstack-test-tap-$run_id"
network="$name" emulator="$name-pubsub" tap="$name-tap"
labels=(--label "wstack.test=$run_id")
image_of() { python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$stack_dir/images.json" "$1"; }
emulator_image="$(image_of pubsub-emulator)"
python_image="$(image_of python)"

work_dir="$(mktemp -d)"
work_dir="$(cd "$work_dir" && pwd -P)"
leftovers() { docker ps -aq --filter "name=$name"; docker network ls -q --filter "name=$name"; }
cleanup() {
  docker rm -f "$tap" "$emulator" >/dev/null 2>&1 || true
  docker network rm "$network" >/dev/null 2>&1 || true
  rm -rf "$work_dir"
}
trap cleanup EXIT

echo "== the emulator and the tap"
docker network create "${labels[@]}" "$network" >/dev/null
docker run -d --name "$emulator" "${labels[@]}" --network "$network" --network-alias pubsub -p 127.0.0.1::8085 \
  "$emulator_image" gcloud beta emulators pubsub start --host-port=0.0.0.0:8085 --project=wstack-local >/dev/null
port="$(docker port "$emulator" 8085 | head -1 | sed 's/.*://')"
mkdir -p "$work_dir/render/taps"
docker run -d --name "$tap" "${labels[@]}" --network "$network" -v "$work_dir/render:/render" \
  -v "$stack_dir:/scripts:ro" "$python_image" python3 /scripts/stack_tap.py --emulator pubsub:8085 \
  --project wstack-local --out /render/taps/messages.jsonl --interval 5 >/dev/null
assert "the tap runs on Python 3.9" '[[ "$(docker exec "$tap" python3 --version)" == "Python 3.9."* ]]'

cat > "$work_dir/driver.py" <<'PY'
"""Publisher and real subscriber on the host. Prints one '<PASS|FAIL><TAB><label>' line per check."""
import base64, json, os, sys, time, urllib.request
port, out = sys.argv[1:3]
base = f"http://127.0.0.1:{port}/v1/projects/wstack-local"
TOPIC = "projects/wstack-local/topics/orders-created"
PAYLOADS = [b"made-up order one", b"made-up order two", b"made-up order three"]


def check(label, condition):
    try:
        ok = bool(condition())
    except Exception as error:  # a check that raises is a failed check, with the reason in its label
        ok, label = False, f"{label} (raised {type(error).__name__}: {error})"
    print(f"{'PASS' if ok else 'FAIL'}\t{label}", flush=True)


def call(path, method="GET", body=None):
    data = None if body is None else json.dumps(body).encode()
    request = urllib.request.Request(base + path, data=data, method=method, headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(request, timeout=10) as response:
        return json.loads(response.read() or b"{}")


def wait(condition, timeout):
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            if condition():
                return True
        except (OSError, ValueError):  # the emulator is not up yet, or the subscription does not exist yet
            pass
        time.sleep(0.5)
    return False


def lines():
    if not os.path.exists(out):
        return []
    with open(out, encoding="utf-8") as handle:
        return [json.loads(line) for line in handle]


received = []


def pull_real():
    path = "/subscriptions/worker-a-orders"
    batch = call(f"{path}:pull", "POST", {"maxMessages": 10, "returnImmediately": True}).get("receivedMessages", [])
    if batch:
        call(f"{path}:acknowledge", "POST", {"ackIds": [item["ackId"] for item in batch]})
    received.extend(base64.b64decode(item["message"]["data"]) for item in batch)
    return len(received) >= 3


check("the emulator is up", lambda: wait(lambda: call("/topics") is not None, 90))
call("/topics/orders-created", "PUT")
call("/subscriptions/worker-a-orders", "PUT", {"topic": TOPIC})
check("the tap subscribes to a topic made after it started",
      lambda: wait(lambda: call("/subscriptions/wstack-tap-orders-created")["topic"] == TOPIC, 30))
call("/topics/orders-created:publish", "POST",
     {"messages": [{"data": base64.b64encode(p).decode(), "attributes": {"source": "client-c", "number": str(i)}}
                   for i, p in enumerate(PAYLOADS)]})
check("the JSONL has 3 lines", lambda: wait(lambda: len(lines()) == 3, 30))
check("the real subscriber also receives the 3 messages",
      lambda: wait(pull_real, 30) and sorted(received) == sorted(PAYLOADS))
check("each line holds the topic, the data, the attributes, and both times",
      lambda: sorted((row["topic"], base64.b64decode(row["data_b64"]), row["attributes"]["number"]) for row in lines())
      == sorted(("orders-created", p, str(i)) for i, p in enumerate(PAYLOADS))
      and all(row["tap_started"] <= row["received"] for row in lines()))
time.sleep(17)  # the ack deadline (10 s) plus one tap interval: a message the tap did not ack comes back by then
check("the tap acked: no line comes back after the ack deadline", lambda: len(lines()) == 3)
PY

echo "== publish 3 messages"
check_out="$(python3 -I "$work_dir/driver.py" "$port" "$work_dir/render/taps/messages.jsonl" 2>&1)" || true
while IFS= read -r line; do
  case "$line" in
    PASS$'\t'*) assert "${line#*$'\t'}" true ;;
    FAIL$'\t'*) assert "${line#*$'\t'}" false ;;
    *) echo "$line" ;;
  esac
done <<< "$check_out"
assert "the driver ran 6 checks" '[ "$(printf "%s\n" "$check_out" | grep -c "^PASS\|^FAIL")" = 6 ]'
assert "the tap is still running" '[ "$(docker inspect -f "{{.State.Running}}" "$tap")" = true ]'
tap_log="$(docker logs "$tap" 2>&1)"
echo "  tap output: $(printf '%s' "$tap_log" | tr '\n' '|')"
assert "the tap output holds no message data" '[[ "$tap_log" != *made-up* ]] && [[ "$tap_log" != *bWFkZS11cC*  ]]'

echo "== cleanup"
cleanup
assert "no container or network of the test is left" '[ -z "$(leftovers)" ]'
finish
