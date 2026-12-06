---
name: capture-evidence
description: Use only inside a wStack task session, to capture and publish evidence.
user-invocable: false
---

# Evidence

Record one evidence set for each check in the spec's verification plan. Do this during Verify.

## Working folder

Save all files in `/tmp/wstack-evidence/<task_id>/`. Run `mkdir -p` on it and on its `raw/` folder first. Never save media in the Obsidian vault.

Name each file after its check, for example `check-1` or `check-2-flow`.

Capture raw screenshots and videos into `/tmp/wstack-evidence/<task_id>/raw/`. `compress-media.sh` exits 1 when its output path equals its input path, so never compress a file into its own folder.

## Capture by check kind

### API check

1. Run the request with `curl -v` and pipe the log through the redactor.

   ```bash
   curl -v "$url" 2>&1 | bash "${CLAUDE_PLUGIN_ROOT}/scripts/redact-log.sh" /dev/stdin "/tmp/wstack-evidence/<task_id>/check-1.log"
   ```

2. Run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/redact-log.sh" --check "/tmp/wstack-evidence/<task_id>/check-1.log"`. Exit 0 means the redactor finds nothing more to remove. Exit 1 prints the numbers of the lines that still hold a secret name with a value: delete the log and stop. The script knows only the listed secret names, so also read the log once for any other token, cookie, or key.

The text log is the main evidence. The user reads the exact data from it.

### Web check

1. Pick a free port and print it: `python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'`. Use that number as `<port>` in every later command, because a shell variable does not carry over between commands. Serve a local page with `python3 -m http.server --bind 127.0.0.1 <port>` in the build folder. Run it in the background. When the check ends, stop it. Playwright CLI blocks `file://` URLs, so never open a file path directly.
2. Open the page: `cd "/tmp/wstack-evidence/<task_id>" && playwright-cli -s <slug> open <url>`.
3. When the plan asks for phone width, run `cd "/tmp/wstack-evidence/<task_id>" && playwright-cli -s <slug> resize 375 800`.
4. Start the video: `cd "/tmp/wstack-evidence/<task_id>" && playwright-cli -s <slug> video-start /tmp/wstack-evidence/<task_id>/raw/<name>.webm`.
5. Take the screenshot: `cd "/tmp/wstack-evidence/<task_id>" && playwright-cli -s <slug> screenshot --filename=/tmp/wstack-evidence/<task_id>/raw/<name>.webp`.
6. Stop the video: `cd "/tmp/wstack-evidence/<task_id>" && playwright-cli -s <slug> video-stop`.
7. Close the session: `cd "/tmp/wstack-evidence/<task_id>" && playwright-cli -s <slug> close`.

Use the task slug for `<slug>`, so parallel tasks do not share a browser. To read the page width, run `cd "/tmp/wstack-evidence/<task_id>" && playwright-cli -s <slug> --raw eval "() => document.documentElement.scrollWidth"`. It prints the bare number.

`video-start` needs the Playwright ffmpeg build. If it fails with "Executable doesn't exist ... ffmpeg", tell the user to run `playwright-cli install-browser ffmpeg`. Do not run it yourself.

### UI rubric check

A check that names `rubric: ui` is a web check that the reviewer scores from the captures. Capture it as a web check, with two more rules:

- Take one screenshot at 375 px and one at 1280 px wide. Name them `<check>-375.webp` and `<check>-1280.webp`.
- Take one screenshot after each step of the main flow that the Goal names. Name them `<check>-step-<n>.webp`. The reviewer reads images, not videos.

Give each capture its own evidence line. The reviewer reads only the captures, so a missing capture is a blocking finding.

### Terminal check

Record the session with VHS. Save the recording as `.webm` or `.mp4` in the `raw/` folder. Never save it as `.gif`, because `compress-media.sh` rejects GIF files.

### Stack check

A check of kind `stack` runs the scenarios on a local stack. `<stack id>` is the id that `stack-build.sh` printed in "Order" step 1 of `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/verify.md`. Run the script, not the `run-stack` skill:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-run.sh" <stack id> --bundle "/tmp/wstack-evidence/<task_id>/stack" --fresh-bundle --task <task_id> --task-dir "$task_dir"
```

If the check names a feature file or a scenario, add `--feature <file>` or `--scenario <name>`. `--fresh-bundle` deletes the bundle of an earlier try. Exit 0 is a pass. Exit 1 is a fail. The evidence line points at the report: `- [check:<id>] <check> → stack/report.html → pass|fail`. The other exit codes are in "Order" step 1 of `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/verify.md`.

## Compress

Make one compressed copy of each image and video. Compress from `raw/` into the working folder.

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/compress-media.sh" --target r2 <input> /tmp/wstack-evidence/<task_id>
```

The command prints the output path. Images become WebP. Videos become H.265 MP4.

In Deliver, `pr-attach.sh` makes the GitHub copies from the top-level files of the working folder and attaches them to the pull request. Text logs go in the pull request body as text.

## Record in review.md

List every evidence file under `## Evidence` in `review.md`. Use one line for each file:

```
- [check:<id>] <check> → <file> → pass|fail
```

`<id>` is the id of the check in `checks[]` of `$task_dir/state.json`, for example `c1`. The tag goes in the first field, before the check name. Every check has at least one line. A failed check keeps its line with `fail`.

After you write a `pass` line, mark the check as passed:

```bash
python3 "${CLAUDE_PLUGIN_ROOT}/scripts/task-state.py" pass "$task_dir" <id>
```

The script refuses when an evidence file of the check is missing. A refusal is a failed check: write the line with `fail`, and show the stderr text to the user. Read `checks[]` to find the id. Never edit `state.json` by hand. Only the script writes it.

An old task has no `state.json`. For an old task, write the line with no `[check:<id>]` tag, and do not run the script.

Done when each check in the verification plan has a file in the working folder and a line in `review.md`.
