#!/usr/bin/env node
// wStack page CLI: render a Markdown draft into one HTML page, serve pages to a phone, or print the syntax of a component.
// The renderer in src/ comes from answer-me-with-html 0.6.4 (MIT, see README.md and LICENSE in this folder).
//
//   node page.mjs render <draft.md> -o <page.html> [--theme-file <theme.json>] [--template doc|sheet] [--mode light|dark|auto]
//   node page.mjs serve [--port 8765] [--tailscale] [--secret-file <path>]
//   node page.mjs help [<component>]
//
// render: exit 0 page written, 1 the draft has errors (each on stderr with its line), 2 a bad call, a missing draft or theme file, or a failed write.
// serve: runs in the foreground. Its home is WSTACK_SERVE_HOME, else ~/.wstack/serve. It serves <home>/pages/*.html.
import { parseArgs } from 'node:util';
import { readFileSync, writeFileSync, mkdirSync, existsSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { homedir } from 'node:os';
import { renderDoc, RenderError, LintError } from './src/render.js';
import { ParseError, DraftErrors, CHOICES } from './src/parse.js';
import { formatWarning } from './src/lint/ste.js';
import { COMPONENTS } from './src/components/index.js';
import { loadThemes } from './src/themes/registry.js';
import { runServe, DEFAULT_PORT } from './src/serve.js';

const MAX_LISTED = 20;
const USAGE = `usage:
  page.mjs render <draft.md> -o <page.html> [--theme-file <theme.json>] [--template doc|sheet] [--mode light|dark|auto]
  page.mjs serve [--port ${DEFAULT_PORT}] [--tailscale] [--secret-file <path>]
  page.mjs help [${[...COMPONENTS.keys()].join('|')}]`;

const out = (line = '') => process.stdout.write(`${line}\n`);
const err = (line = '') => process.stderr.write(`${line}\n`);
const count = (n, noun) => `${n} ${noun}${n === 1 ? '' : 's'}`;

function listNotes(label, notes, format) {
  if (!notes.length) return;
  out(`  ${label} ${count(notes.length, 'warning')}:`);
  notes.slice(0, MAX_LISTED).forEach((note) => out(`  ${format(note)}`));
  if (notes.length > MAX_LISTED) out(`  … ${notes.length - MAX_LISTED} more`);
}

// One draft error with its line and a correct example; false when e is not a draft error.
function reportItem(e) {
  if (e instanceof RenderError) {
    err(`✗ L${e.line} [${e.component}] ${e.message}`);
    if (e.example) err(`  Correct example:\n${e.example.replace(/^/gm, '    ')}`);
    err(`  Full syntax: ${COMPONENTS.has(e.component) ? `page.mjs help ${e.component}` : 'templates/page-format.md'}`);
    return true;
  }
  if (e instanceof ParseError) {
    err(`✗ ${e.line ? `L${e.line} ` : ''}Cannot parse the draft: ${e.message}`);
    if (e.example) err(`  Correct example:\n${e.example.replace(/^/gm, '    ')}`);
    return true;
  }
  return false;
}

function reportError(e) {
  if (e instanceof DraftErrors) {
    e.errors.slice(0, MAX_LISTED).forEach(reportItem);
    if (e.errors.length > MAX_LISTED) err(`  … ${e.errors.length - MAX_LISTED} more`);
    err(`✗ ${e.errors.length} errors in the draft; no page was written`);
    return 1;
  }
  if (reportItem(e)) return 1;
  if (e instanceof LintError) {
    err(`✗ ${e.message}; no page was written:`);
    e.warnings.forEach((w) => err(`  ${formatWarning(w)}`));
    return 1;
  }
  throw e;
}

function render(draftPath, opts) {
  if (!draftPath || !opts.out) return err(`✗ render needs a draft and -o <page.html>\n${USAGE}`), 2;
  let source;
  try {
    source = readFileSync(draftPath, 'utf8');
  } catch (e) {
    return err(`✗ Cannot read the draft: ${e.message}`), 2;
  }
  if (!source.trim()) return err('✗ The draft is empty'), 2;
  for (const key of ['template', 'mode']) {
    if (opts[key] !== undefined && !CHOICES[key].includes(opts[key])) return err(`✗ --${key} takes ${CHOICES[key].join('|')}, not "${opts[key]}"`), 2;
  }
  if (opts['theme-file'] && !existsSync(opts['theme-file'])) return err(`✗ Theme file not found: ${opts['theme-file']}`), 2;
  const themes = loadThemes(null, opts['theme-file'] ? { extra: resolve(opts['theme-file']) } : {});
  const themeName = opts['theme-file'] ? opts['theme-file'].replace(/^.*\//, '').replace(/\.json$/i, '') : undefined;
  let result;
  try {
    result = renderDoc(source, { theme: themeName, template: opts.template, mode: opts.mode }, {}, {
      themes, baseDir: dirname(resolve(draftPath)), codeDir: process.cwd(), colophon: false,
    });
  } catch (e) {
    return reportError(e);
  }
  const pagePath = resolve(opts.out);
  try {
    mkdirSync(dirname(pagePath), { recursive: true });
    writeFileSync(pagePath, result.html);
  } catch (e) {
    return err(`✗ Cannot write the page ${pagePath}: ${e.message}`), 2;
  }
  const { meta, stats } = result;
  const components = Object.entries(stats.components).map(([name, n]) => `${name}×${n}`).join(' ');
  out(`✓ ${pagePath}`);
  out(`  ${meta.template} · ${meta.theme} · ${count(stats.panels, 'panel')}${components ? ` · ${components}` : ''}`);
  if (stats.code?.length) out(`  code embedded from: ${stats.code.join(', ')}`);
  listNotes('code', stats.codeWarnings ?? [], (w) => `L${w.line} [${w.rule}] ${w.message}`);
  listNotes('refs', stats.refWarnings ?? [], (w) => `L${w.line} [${w.rule}] ${w.message}`);
  listNotes('diagram', [...(stats.componentWarnings ?? [])].sort((a, b) => a.line - b.line), (w) => `L${w.line} [${w.component}] ${w.message}`);
  listNotes('html', [...(stats.htmlWarnings ?? [])].sort((a, b) => a.line - b.line), (w) => `L${w.line} [html] ${w.message}`);
  listNotes('STE', result.warnings, formatWarning);
  return 0;
}

function serve(opts) {
  if (opts.port !== undefined && !(/^\d+$/.test(opts.port.trim()) && Number(opts.port) <= 65535)) {
    return err('✗ --port needs a number from 0 to 65535 (0 picks a free port)'), 2;
  }
  const home = process.env.WSTACK_SERVE_HOME || join(homedir(), '.wstack', 'serve');
  // Private to the user, as answer-me-with-html makes its own home: the pages can hold private code.
  mkdirSync(join(home, 'pages'), { recursive: true, mode: 0o700 });
  return runServe({
    home,
    port: opts.port === undefined ? DEFAULT_PORT : Number(opts.port),
    tailscale: Boolean(opts.tailscale),
    secretFile: opts['secret-file'] === undefined ? undefined : resolve(opts['secret-file']),
    pagesDir: join(home, 'pages'),
    print: out,
    fail: err,
  });
}

function help(name) {
  if (!name) return out(USAGE), 0;
  const component = COMPONENTS.get(name);
  if (!component) return err(`✗ No component named "${name}". Available: ${[...COMPONENTS.keys()].join(', ')}`), 2;
  out(`${component.name} — ${component.summary}\n\n${component.syntax}\n\nExample:\n${component.specimen ?? component.example}`);
  return 0;
}

async function main(argv) {
  let parsed;
  try {
    parsed = parseArgs({
      args: argv,
      allowPositionals: true,
      options: {
        out: { type: 'string', short: 'o' },
        'theme-file': { type: 'string' },
        template: { type: 'string' },
        mode: { type: 'string' },
        port: { type: 'string' },
        tailscale: { type: 'boolean' },
        'secret-file': { type: 'string' },
      },
    });
  } catch (e) {
    return err(`✗ ${e.message}\n${USAGE}`), 2;
  }
  const { values: opts, positionals: [command, arg] } = parsed;
  switch (command) {
    case 'render': return render(arg, opts);
    case 'serve': return serve(opts);
    case 'help': return help(arg);
    default: return err(USAGE), 2;
  }
}

process.exitCode = await main(process.argv.slice(2));
