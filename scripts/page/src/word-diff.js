// Word marks inside a - / + pair of a diff block: wordDiff splits both lines into words and finds the words that changed.
// wStack: ported from the answer-me-with-html 0.6.4 release build (scripts/am.mjs), which has this module and the public source does not.

// One Han, Hiragana, or Katakana character is one token. A run of letters, marks, digits, or _ is one word. Spaces and each other sign stand alone.
const CJK = '\\p{Script=Han}\\p{Script=Hiragana}\\p{Script=Katakana}';
const TOKEN = new RegExp(`[${CJK}]|(?:(?![${CJK}])[\\p{L}\\p{M}\\p{N}_])+|\\s+|[^\\s\\p{L}\\p{M}\\p{N}_]`, 'gu');
// The table below has one cell for each pair of tokens, so very long lines get no marks.
const MAX_TOKEN_PAIRS = 250000;
// Two lines that share less than half of their text are a different line, not an edited one: they get no marks.
const MIN_SHARED = 0.5;

const nonSpaceLength = (text) => text.replace(/\s+/g, '').length;

// The steps from token list a to token list b: same, ins, or del, from the longest common subsequence.
function tokenSteps(a, b) {
  const width = b.length + 1;
  const common = new Uint32Array((a.length + 1) * width);
  for (let i = a.length - 1; i >= 0; i--) {
    for (let j = b.length - 1; j >= 0; j--) {
      common[i * width + j] = a[i] === b[j] ? common[(i + 1) * width + j + 1] + 1 : Math.max(common[(i + 1) * width + j], common[i * width + j + 1]);
    }
  }
  const steps = [];
  let i = 0;
  let j = 0;
  while (i < a.length || j < b.length) {
    if (i < a.length && j < b.length && a[i] === b[j]) {
      steps.push(['same', a[i]]);
      i++;
      j++;
    } else if (j < b.length && (i === a.length || common[i * width + j + 1] >= common[(i + 1) * width + j])) steps.push(['ins', b[j++]]);
    else steps.push(['del', a[i++]]);
  }
  return steps;
}

// The steps as parts: { text } for text both lines share, { del, ins } for a change. A space between two changes joins them into one.
function partsOf(steps) {
  const runs = [];
  for (const [kind, token] of steps) {
    const last = runs[runs.length - 1];
    const same = kind === 'same';
    if (last && (last.text !== undefined) === same) {
      runs[runs.length - 1] = same ? { text: last.text + token } : { ...last, [kind]: last[kind] + token };
    } else {
      runs.push(same ? { text: token } : { del: '', ins: '', [kind]: token });
    }
  }
  return runs.reduce((parts, run, k) => {
    const prev = parts[parts.length - 1];
    const joinsNext = prev?.del !== undefined && run.text !== undefined && /^\s+$/.test(run.text) && runs[k + 1]?.del !== undefined;
    if (joinsNext) return [...parts.slice(0, -1), { del: prev.del + run.text, ins: prev.ins + run.text }];
    if (prev?.del !== undefined && run.del !== undefined) return [...parts.slice(0, -1), { del: prev.del + run.del, ins: prev.ins + run.ins }];
    return [...parts, run];
  }, []);
}

// The parts of the change from before to after, or null when the lines are too long or share too little to mark words.
export function wordDiff(before, after) {
  const a = before.match(TOKEN) ?? [];
  const b = after.match(TOKEN) ?? [];
  if (a.length * b.length > MAX_TOKEN_PAIRS) return null;
  const parts = partsOf(tokenSteps(a, b));
  const shared = parts.reduce((n, p) => n + (p.text === undefined ? 0 : nonSpaceLength(p.text)), 0);
  const total = nonSpaceLength(before) + nonSpaceLength(after);
  return total > 0 && (2 * shared) / total < MIN_SHARED ? null : parts;
}
