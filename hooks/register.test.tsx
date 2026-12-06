import { expect, test } from 'claude-code/testing'

import { buttonLabel, otherMode, parseStatus, warnings } from './register'

const ran = (stdout: string) => ({
  value: { exitCode: 0, stdout, stderr: '', isStdoutTruncated: false, isStderrTruncated: false },
})
const failed = (stderr: string) => ({
  value: { exitCode: 1, stdout: '', stderr, isStdoutTruncated: false, isStderrTruncated: false },
})
/** The wstack userConfig values: vault_path is required, so every test that loads the plugin passes it. */
const OPTIONS = { options: { vault_path: '/vault', tasks_dir: 'wStack/Tasks' } }
/** What `$.process.hookEnv()` gives the band: this plugin's root and the session id. */
const hookEnv = (sessionId: string) => () => ({ value: { CLAUDE_PLUGIN_ROOT: '/w', CLAUDE_CODE_SESSION_ID: sessionId } })

const statusOf = (modeLine: string, ...extra: string[]) =>
  [
    modeLine,
    'scope: solo',
    'queue: 2',
    'allow: push-main, deploy',
    'guard: on',
    'errors: 0',
    'settings: /repo/wStack.yaml',
    ...extra,
    'enforce: off',
    'task: 2026-12-03-band-task',
  ].join('\n')
const AWAY = statusOf('work_mode: away (window 22:00-08:00)')
const HERE_FLIPPED = statusOf('work_mode: here (flip until 22:00)')
/** The status lines of an install before 0.29.0: "mode: night|day" and "audience: me|team". */
const OLD_LINES = AWAY.replace('work_mode: away', 'mode: night').replace('scope: solo', 'audience: me')

test('status lines become the view', OPTIONS, async () => {
  expect(parseStatus(AWAY)).toEqual({
    file: '/repo/wStack.yaml',
    mode: 'away',
    modeSource: 'window 22:00-08:00',
    scope: 'solo',
    queue: 2,
    task: '2026-12-03-band-task',
    guard: true,
    errors: 0,
    enforce: false,
    settingErrors: [],
    notes: [],
  })
  const noFile = parseStatus('work_mode: here (no wStack.yaml)\nscope: team\nqueue: 0\nallow: none\nsettings: none\ntask: none')
  expect(noFile).toMatchObject({ file: null, mode: 'here', task: null, queue: 0, scope: 'team' })
  expect(parseStatus('settings: none')).toMatchObject({ mode: 'here', scope: 'team' })
  expect(parseStatus('settings: none').guard).toBe(true)
  expect(parseStatus('settings: none\nguard: off').guard).toBe(false)
  expect(parseStatus('settings: none\nenforce: on').enforce).toBe(true)
})

test('the old status lines of an install before 0.29.0 read as the new words', OPTIONS, async () => {
  expect(parseStatus(OLD_LINES)).toEqual(parseStatus(AWAY))
  expect(parseStatus('mode: day (flip until 22:00)\naudience: team')).toMatchObject({ mode: 'here', modeSource: 'flip until 22:00', scope: 'team' })
  expect(buttonLabel(parseStatus(OLD_LINES))).toBe('away · until 08:00')
  expect(otherMode(parseStatus(OLD_LINES))).toBe('here')
})

test('the button label names the mode, a flip, and when it ends', OPTIONS, async () => {
  expect(buttonLabel(parseStatus(AWAY))).toBe('away · until 08:00')
  expect(buttonLabel(parseStatus(statusOf('work_mode: here (window 22:00-08:00)')))).toBe('here · until 22:00')
  expect(buttonLabel(parseStatus(HERE_FLIPPED))).toBe('here (flipped) · until 22:00')
  expect(buttonLabel(parseStatus(statusOf('work_mode: away (flip until 08:00)')))).toBe('away (flipped) · until 08:00')
  expect(otherMode(parseStatus(AWAY))).toBe('here')
  expect(otherMode(parseStatus(HERE_FLIPPED))).toBe('away')
})

test('warnings list only what applies: guard, errors, gone keys and bad values in red, notes in yellow', OPTIONS, async () => {
  const gone = 'error: decision in wStack.yaml is gone since 0.27.0: delete the line, and use away_window: and /wstack:mode away|here|auto'
  const badWindow = 'error: away_window: 23:00-7:00 is not HH:MM-HH:MM: uses 22:00-08:00'
  const notes = [
    'note: device in wStack.yaml is unused since 0.26.3: delete that line',
    'note: personal-repos.txt is gone since 0.27.0: add scope: solo to wStack.yaml of /p',
    'note: wstack: audience is renamed to scope (solo|team)',
    'note: the away file in ~/.wstack is gone since 0.27.0: delete it',
  ]
  const alert = statusOf('work_mode: away (window 22:00-08:00)', gone, badWindow, ...notes).replace('guard: on', 'guard: off').replace('errors: 0', 'errors: 3')
  expect(warnings(parseStatus(alert))).toEqual([
    { label: 'GUARD OFF', color: 'error' },
    { label: 'errors: 3', color: 'error' },
    { label: 'decision is gone: see /wstack:mode', color: 'error' },
    { label: 'away_window: 23:00-7:00 is not HH:MM-HH:MM: uses 22:00-08:00', color: 'error' },
    { label: 'device is unused', color: 'warning' },
    { label: 'personal-repos.txt is gone', color: 'warning' },
    { label: 'wstack: audience is renamed to scope (solo|team)', color: 'warning' },
    { label: 'old mode file is gone', color: 'warning' },
  ])
  expect(warnings(parseStatus(AWAY))).toEqual([])
})

const BAND = {
  plugin: 'wstack',
  component: 'AbovePrompt',
  props: {
    hasSurvey: false,
    isCollapsed: false,
    isWorking: false,
    maxRows: 5,
    bodyColumns: 120,
    scroll: { offset: 0, bodyRows: 5 },
    view: {},
  },
} as const

const SHOW = { command: 'wstack-set', args: '', origin: { kind: 'composer' }, presentation: { isFullscreen: false, columns: 120 } } as const
const runCommand = (args: string) => ({ ...SHOW, args })

test('the band shows work_mode, scope, queue, and task, and a press runs the other mode', OPTIONS, async ($, on) => {
  let current = 'away'
  const runs: string[] = []
  on('session.root', () => ({ value: '/repo' }))
  on('process.hookEnv', hookEnv('session-0'))
  on('process.run', (_, e) => {
    const [, , action] = e.argv
    if (action === 'away' || action === 'here') {
      runs.push(action)
      current = action
      return ran(`work_mode: ${action} (flip until ${action === 'here' ? '22:00' : '08:00'})\n`)
    }
    return ran(current === 'away' ? AWAY : HERE_FLIPPED)
  })
  on('ui.toast', () => ({ value: undefined }))
  await $.command.run(SHOW)
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect((await ui.find({ key: 'mode' }))?.text).toContain('away · until 08:00')
  expect((await ui.find({ type: 'Text', text: /solo/ }))?.text).toContain(' · solo · queue 2 · task: 2026-12-03-band-task')

  await ui.press({ key: 'mode' })
  expect((await ui.find({ key: 'mode' }))?.text).toContain('here (flipped) · until 22:00')
  await ui.press({ key: 'mode' })

  expect(runs).toEqual(['here', 'away'])
  await ui.unmount()
})

test('/wstack-set maps its words to the mode script and answers its line or error', OPTIONS, async ($, on) => {
  const calls: string[][] = []
  on('session.root', () => ({ value: '/repo' }))
  on('process.hookEnv', hookEnv('session-0'))
  on('process.run', (_, e) => {
    calls.push([...e.argv, `cwd=${e.init?.cwd ?? ''}`])
    if (e.argv[2] === 'auto') return failed('wstack-mode.sh: no wStack.yaml here')
    if (e.argv[2] === 'status') return ran(AWAY)
    return ran('done\n')
  })
  const text = async (args: string) => JSON.stringify(await $.command.run(runCommand(args)))
  expect(await text('away')).toContain('done')
  expect(calls).toContainEqual(['bash', '/w/scripts/wstack-mode.sh', 'away', 'cwd=/repo'])
  await text('scope team')
  expect(calls).toContainEqual(['bash', '/w/scripts/wstack-mode.sh', 'set', 'scope', 'team', 'cwd=/repo'])
  await text('away-window 21:00-07:00')
  expect(calls).toContainEqual(['bash', '/w/scripts/wstack-mode.sh', 'set', 'away_window', '21:00-07:00', 'cwd=/repo'])
  expect(await text('auto')).toContain('no wStack.yaml here')
  const before = calls.length
  const usage = await text('scope bob')
  expect(usage).toContain('usage: /wstack-set away|here|auto|scope <solo|team>|away-window <HH:MM-HH:MM>')
  expect(calls.length).toBe(before)
  for (const oldWord of ['night', 'audience', 'quiet', 'sleep', 'interact', 'to_remote', 'only_local', 'held']) expect(usage).not.toContain(oldWord)
})

test('a project without wStack.yaml still shows the band, with the init hint and a found task', OPTIONS, async ($, on) => {
  let taskLine = 'task: 2026-12-03-thinking-task'
  on('session.root', () => ({ value: '/elsewhere' }))
  on('process.hookEnv', hookEnv('session-0'))
  on('process.run', () => ran(`work_mode: here (no wStack.yaml)\nscope: team\nqueue: 0\nallow: none\nsettings: none\n${taskLine}\n`))
  await $.command.run(SHOW)
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect((await ui.find({ type: 'Text', text: /no wStack\.yaml/ }))?.text).toContain('/wstack:align-contract')
  expect((await ui.find({ type: 'Text', text: /no wStack\.yaml/ }))?.text).toContain('task: 2026-12-03-thinking-task')
  await ui.unmount()

  taskLine = 'task: none'
  await $.command.run(SHOW)
  const noTaskUi = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect((await noTaskUi.find({ type: 'Text', text: /no wStack\.yaml/ }))?.text).not.toContain('task:')
  await noTaskUi.unmount()
})

test('the status call carries the session id and the plugin options, and an unset tasks_dir passes its default', { options: { vault_path: '/vault' } }, async ($, on) => {
  const statusEnvs: (Record<string, string> | undefined)[] = []
  on('session.root', () => ({ value: '/repo' }))
  on('process.hookEnv', hookEnv('session-1'))
  on('process.run', (_, e) => {
    statusEnvs.push(e.init?.env)
    return ran(AWAY.replace('task: 2026-12-03-band-task', 'task: none'))
  })
  await $.command.run(SHOW)
  expect(statusEnvs.at(-1)).toEqual({
    CLAUDE_PLUGIN_ROOT: '/w',
    CLAUDE_CODE_SESSION_ID: 'session-1',
    CLAUDE_PLUGIN_OPTION_VAULT_PATH: '/vault',
    CLAUDE_PLUGIN_OPTION_TASKS_DIR: 'Workflow/Tasks',
  })
  const ui = await $.ui.mount({ ...BAND, surface: 'desktop' })
  expect((await ui.find({ type: 'Text', text: /task:/ }))?.text).toContain('task: none')
  await ui.unmount()
})

test('the band shows away enforced and the warnings, with and without a settings file', OPTIONS, async ($, on) => {
  let statusText = AWAY.replace('enforce: off', 'enforce: on')
  on('session.root', () => ({ value: '/repo' }))
  on('process.hookEnv', hookEnv('session-1'))
  on('process.run', () => ran(statusText))
  await $.command.run(SHOW)
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect(await ui.find({ type: 'Text', text: /away enforced/ })).toBeTruthy()
  expect(await ui.find({ type: 'Text', text: /GUARD OFF/ })).toBeFalsy()
  await ui.unmount()

  statusText = 'work_mode: here (no wStack.yaml)\nsettings: none\nguard: off\nerrors: 3\nerror: decision in wStack.yaml is gone since 0.27.0: x'
  await $.command.run(SHOW)
  const alertUi = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect(await alertUi.find({ type: 'Text', text: /GUARD OFF/ })).toBeTruthy()
  expect(await alertUi.find({ type: 'Text', text: /decision is gone: see \/wstack:mode/ })).toBeTruthy()
  expect(await alertUi.find({ type: 'Text', text: /away enforced/ })).toBeFalsy()
  await alertUi.unmount()
})

test('/wstack-set with no words answers the file, label, scope, queue, task, and usage', OPTIONS, async ($, on) => {
  on('session.root', () => ({ value: '/repo' }))
  on('process.hookEnv', hookEnv('session-0'))
  on('process.run', () => ran(AWAY))
  const answer = JSON.stringify(await $.command.run(SHOW))
  for (const part of ['/repo/wStack.yaml', 'away · until 08:00', 'scope: solo', 'queue: 2', 'task: 2026-12-03-band-task', 'usage: /wstack-set away|here|auto']) {
    expect(answer).toContain(part)
  }
})

test('a press toasts the script line, or its stderr when the script fails', OPTIONS, async ($, on) => {
  let flipFails = false
  const toasts: string[] = []
  on('session.root', () => ({ value: '/repo' }))
  on('process.hookEnv', hookEnv('session-0'))
  on('process.run', (_, e) => {
    if (e.argv[2] === 'here') return flipFails ? failed('mode script: no wStack.yaml here') : ran('work_mode: here (flip until 22:00)\n')
    return ran(AWAY)
  })
  on('ui.toast', (_, e) => {
    toasts.push(e.text)
    return { value: undefined }
  })
  await $.command.run(SHOW)
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
  await ui.press({ key: 'mode' })
  flipFails = true
  await ui.press({ key: 'mode' })
  expect(toasts).toEqual(['work_mode: here (flip until 22:00)', 'mode script: no wStack.yaml here'])
  await ui.unmount()
})

test('repeated warning labels each show, and a failed status shows a red line with the first stderr line', OPTIONS, async ($, on) => {
  let status = ran(statusOf('work_mode: away (window 22:00-08:00)', 'note: personal-repos.txt is gone since 0.27.0: a', 'note: personal-repos.txt is gone since 0.27.0: b'))
  on('session.root', () => ({ value: '/repo' }))
  on('process.hookEnv', hookEnv('session-0'))
  on('process.run', () => status)
  await $.command.run(SHOW)
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect(await ui.find({ type: 'Text', text: /personal-repos\.txt is gone/ })).toBeTruthy()
  await ui.unmount()

  status = failed('python3 not found\nsecond line')
  await $.command.run(SHOW)
  const failedUi = await $.ui.mount({ ...BAND, surface: 'terminal' })
  const line = await failedUi.find({ type: 'Text', text: /wStack status failed/ })
  expect(line?.text).toContain('wStack status failed: python3 not found')
  expect(line?.text).not.toContain('second line')
  await failedUi.unmount()
})
