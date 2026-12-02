---
task_id: 2026-11-30-ship-deliver
work_type: code
repo: acme/demo-api
mobile: false
status: verifying
workspace_cwd:
task_branch: wstack/ship-deliver
session_ids: []
approved_at: 2026-11-30T15:10:00Z
retro_read:
created_at: 2026-11-30T23:10:00+08:00
---

## Goal

Add a GET /health route to the demo API. It answers 200 with the body ok.

## Scope

In: the route and its test. Out: any other route.

## Moves and renames

None

## Verification plan

1. health route: `go test ./api/...` passes, and the test calls GET /health. Pass: exit 0. Evidence: the test output.

## Non-undoable steps

- deploy to the staging environment

## Deliver targets

- open a pull request
- deploy to the staging environment

## Contract changes

None

## Decisions

None
