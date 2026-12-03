---
template: doc
title: Page renderer fixture
lang: en
---
## Design {meta="the approval"}

```callout warn Goal
Show every block kind that wStack pages use.
```

```kv
task: 2026-12-03-own-page-renderer
repo: 21-BreakinCode/wStack
```

| Check | Result |
|---|---|
| render | ok |
| width | warn 380 px |

{table sort filter}

```flow LR
User -> Page: reads
+ Page -> Reply: copies
- Page -> Server: posts
```

```ask
Approve this spec? (v1a2b3c)
* Approve | build it
- Change
- Stop
```

## Develop details

```diff file=scripts/render-page.sh
@@ -1,3 +1,3 @@
 set -euo pipefail
-node "$amjs" render "$draft"
+node "$page_cli" render "$draft"
 echo done
```

```diff view=inline
-The task page needs the answer-me-with-html plugin to render.
+The task page needs only Node.js to render.
```

```tree
scripts/
  page/
    + page.mjs
    src/
```

```sequence
Claude -> Page: render
Page --> Claude: ok
```

```state
[*] -> drafting
drafting -> executing: approve
executing -> [*]
```
