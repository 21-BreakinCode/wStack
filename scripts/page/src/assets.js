// Static assets needed at run time, in one place, read from disk next to this file.
// wStack: the video, math-font, Bangers-font, and update-notice assets of answer-me-with-html are left out. A `$` formula stays plain text.
import { readFileSync } from 'node:fs';
import { composeRuntime } from './runtime/compose.js';

const read = (path) => readFileSync(new URL(path, import.meta.url), 'utf8');

// The answer-me-with-html release this copy comes from (scripts/page/README.md).
export const VERSION = '0.6.4';
export const BASE_CSS = read('./themes/base.css');
export const RUNTIME_JS = composeRuntime((file) => read(`./runtime/${file}`));
export const TABLE_JS = read('./runtime/table.js');
export const TABLE_CSS = read('./themes/table.css');
export const DIFF_CSS = read('./themes/diff.css');
export const DELTA_CSS = read('./themes/delta.css');
export const RTL_CSS = read('./themes/rtl.css');
export const CHART_CSS = read('./themes/chart.css');
export const MATH_CSS = '';
export const FONT_CSS = {};
export const DELTA_JS = read('./runtime/delta.js');
export const STEPS_CSS = read('./themes/steps.css');
export const STEPS_JS = read('./runtime/steps.js');
export const UPDATE_CSS = '';
export const UPDATE_JS = '';
export const LIVE_JS = read('./runtime/live.js');
export const CLOSE_AFTER_CSS = read('./themes/close-after-reply.css');
export const CLOSE_AFTER_JS = read('./runtime/close-after-reply.js');
export const VIDEO_CSS = '';
