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
    'audience: me',
    'queue: 2',
    'allow: push-main, deploy',
    'guard: on',
    'errors: 0',
    'settings: /repo/wStack.yaml',
    ...extra,
    'enforce: off',
    'task: 2026-12-03-band-task',
  ].join('\n')
const NIGHT = statusOf('mode: night (window 22:00-08:00)')
const DAY_FLIPPED = statusOf('mode: day (flip until 22:00)')

test('status lines become the view', OPTIONS, async () => {
  expect(parseStatus(NIGHT)).toEqual({
    file: '/repo/wStack.yaml',
    mode: 'night',
    modeSource: 'window 22:00-08:00',
    audience: 'me',
    queue: 2,
    allow: ['push-main', 'deploy'],
    task: '2026-12-03-band-task',
    guard: true,
    errors: 0,
    enforce: false,
    settingErrors: [],
    notes: [],
  })
  const noFile = parseStatus('mode: day (no wStack.yaml)\naudience: team\nqueue: 0\nallow: none\nsettings: none\ntask: none')
  expect(noFile).toMatchObject({ file: null, mode: 'day', allow: [], task: null, queue: 0, audience: 'team' })
  expect(parseStatus('settings: none').guard).toBe(true)
  expect(parseStatus('settings: none\nguard: off').guard).toBe(false)
  expect(parseStatus('settings: none\nenforce: on').enforce).toBe(true)
})

test('the button label names the mode, a flip, and when it ends', OPTIONS, async () => {
  expect(buttonLabel(parseStatus(NIGHT))).toBe('night · until 08:00')
  expect(buttonLabel(parseStatus(statusOf('mode: day (window 22:00-08:00)')))).toBe('day · until 22:00')
  expect(buttonLabel(parseStatus(DAY_FLIPPED))).toBe('day (flipped) · until 22:00')
  expect(buttonLabel(parseStatus(statusOf('mode: night (flip until 08:00)')))).toBe('night (flipped) · until 08:00')
  expect(otherMode(parseStatus(NIGHT))).toBe('day')
  expect(otherMode(parseStatus(DAY_FLIPPED))).toBe('night')
})

test('warnings list only what applies: guard, errors, gone keys and bad values in red, notes in yellow', OPTIONS, async () => {
  const gone = 'error: decision in wStack.yaml is gone since 0.27.0: delete the line, and use night: and /wstack:mode night|day|auto'
  const badWindow = 'error: night: 23:00-7:00 is not HH:MM-HH:MM: uses 22:00-08:00'
  const notes = [
    'note: device in wStack.yaml is unused since 0.26.3: delete that line',
    'note: personal-repos.txt is gone since 0.27.0: add audience: me to wStack.yaml of /p',
    'note: the away file in ~/.wstack is gone since 0.27.0: delete it',
  ]
  const alert = statusOf('mode: night (window 22:00-08:00)', gone, badWindow, ...notes).replace('guard: on', 'guard: off').replace('errors: 0', 'errors: 3')
  expect(warnings(parseStatus(alert))).toEqual([
    { label: 'GUARD OFF', color: 'error' },
    { label: 'errors: 3', color: 'error' },
    { label: 'decision is gone: see /wstack:mode', color: 'error' },
    { label: 'night: 23:00-7:00 is not HH:MM-HH:MM: uses 22:00-08:00', color: 'error' },
    { label: 'device is unused', color: 'warning' },
    { label: 'personal-repos.txt is gone', color: 'warning' },
    { label: 'old mode file is gone', color: 'warning' },
  ])
  expect(warnings(parseStatus(NIGHT))).toEqual([])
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

test('the band shows mode, audience, queue, and task, and a press runs the other mode', OPTIONS, async ($, on) => {
  let current = 'night'
  const runs: string[] = []
  on('session.root', () => ({ value: '/repo' }))
  on('process.hookEnv', hookEnv('session-0'))
  on('process.run', (_, e) => {
    const [, , action] = e.argv
    if (action === 'night' || action === 'day') {
      runs.push(action)
      current = action
      return ran(`mode: ${action} (flip until ${action === 'day' ? '22:00' : '08:00'})\n`)
    }
    return ran(current === 'night' ? NIGHT : DAY_FLIPPED)
  })
  on('ui.toast', () => ({ value: undefined }))
  await $.command.run(SHOW)
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect((await ui.find({ key: 'mode' }))?.text).toContain('night · until 08:00')
  expect((await ui.find({ type: 'Text', text: /audience me/ }))?.text).toContain('audience me · queue 2 · task: 2026-12-03-band-task')

  await ui.press({ key: 'mode' })
  expect((await ui.find({ key: 'mode' }))?.text).toContain('day (flipped) · until 22:00')
  await ui.press({ key: 'mode' })

  expect(runs).toEqual(['day', 'night'])
  await ui.unmount()
})

test('/wstack-set maps its words to the mode script and answers its line or error', OPTIONS, async ($, on) => {
  const calls: string[][] = []
  on('session.root', () => ({ value: '/repo' }))
  on('process.hookEnv', hookEnv('session-0'))
  on('process.run', (_, e) => {
    calls.push([...e.argv, `cwd=${e.init?.cwd ?? ''}`])
    if (e.argv[2] === 'auto') return failed('wstack-mode.sh: no wStack.yaml here')
    if (e.argv[2] === 'status') return ran(NIGHT)
    return ran('done\n')
  })
  const text = async (args: string) => JSON.stringify(await $.command.run(runCommand(args)))
  expect(await text('night')).toContain('done')
  expect(calls).toContainEqual(['bash', '/w/scripts/wstack-mode.sh', 'night', 'cwd=/repo'])
  await text('audience team')
  expect(calls).toContainEqual(['bash', '/w/scripts/wstack-mode.sh', 'set', 'audience', 'team', 'cwd=/repo'])
  await text('night-window 21:00-07:00')
  expect(calls).toContainEqual(['bash', '/w/scripts/wstack-mode.sh', 'set', 'night', '21:00-07:00', 'cwd=/repo'])
  expect(await text('auto')).toContain('no wStack.yaml here')
  const before = calls.length
  const usage = await text('audience bob')
  expect(usage).toContain('usage: /wstack-set night|day|auto|audience <me|team>|night-window <HH:MM-HH:MM>')
  expect(calls.length).toBe(before)
  for (const oldWord of ['away', 'quiet', 'sleep', 'interact', 'to_remote', 'only_local', 'held']) expect(usage).not.toContain(oldWord)
})

test('a project without wStack.yaml still shows the band, with the init hint and a found task', OPTIONS, async ($, on) => {
  let taskLine = 'task: 2026-12-03-thinking-task'
  on('session.root', () => ({ value: '/elsewhere' }))
  on('process.hookEnv', hookEnv('session-0'))
  on('process.run', () => ran(`mode: day (no wStack.yaml)\naudience: team\nqueue: 0\nallow: none\nsettings: none\n${taskLine}\n`))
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
    return ran(NIGHT.replace('task: 2026-12-03-band-task', 'task: none'))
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

test('the band shows night enforced and the warnings, with and without a settings file', OPTIONS, async ($, on) => {
  let statusText = NIGHT.replace('enforce: off', 'enforce: on')
  on('session.root', () => ({ value: '/repo' }))
  on('process.hookEnv', hookEnv('session-1'))
  on('process.run', () => ran(statusText))
  await $.command.run(SHOW)
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect(await ui.find({ type: 'Text', text: /night enforced/ })).toBeTruthy()
  expect(await ui.find({ type: 'Text', text: /GUARD OFF/ })).toBeFalsy()
  await ui.unmount()

  statusText = 'mode: day (no wStack.yaml)\nsettings: none\nguard: off\nerrors: 3\nerror: decision in wStack.yaml is gone since 0.27.0: x'
  await $.command.run(SHOW)
  const alertUi = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect(await alertUi.find({ type: 'Text', text: /GUARD OFF/ })).toBeTruthy()
  expect(await alertUi.find({ type: 'Text', text: /decision is gone: see \/wstack:mode/ })).toBeTruthy()
  expect(await alertUi.find({ type: 'Text', text: /night enforced/ })).toBeFalsy()
  await alertUi.unmount()
})

test('/wstack-set with no words answers the file, label, audience, queue, task, and usage', OPTIONS, async ($, on) => {
  on('session.root', () => ({ value: '/repo' }))
  on('process.hookEnv', hookEnv('session-0'))
  on('process.run', () => ran(NIGHT))
  const answer = JSON.stringify(await $.command.run(SHOW))
  for (const part of ['/repo/wStack.yaml', 'night · until 08:00', 'audience: me', 'queue: 2', 'task: 2026-12-03-band-task', 'usage: /wstack-set night|day|auto']) {
    expect(answer).toContain(part)
  }
})

test('a press toasts the script line, or its stderr when the script fails', OPTIONS, async ($, on) => {
  let flipFails = false
  const toasts: string[] = []
  on('session.root', () => ({ value: '/repo' }))
  on('process.hookEnv', hookEnv('session-0'))
  on('process.run', (_, e) => {
    if (e.argv[2] === 'day') return flipFails ? failed('mode script: no wStack.yaml here') : ran('mode: day (flip until 22:00)\n')
    return ran(NIGHT)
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
  expect(toasts).toEqual(['mode: day (flip until 22:00)', 'mode script: no wStack.yaml here'])
  await ui.unmount()
})

test('repeated warning labels each show, and a failed status shows a red line with the first stderr line', OPTIONS, async ($, on) => {
  let status = ran(statusOf('mode: night (window 22:00-08:00)', 'note: personal-repos.txt is gone since 0.27.0: a', 'note: personal-repos.txt is gone since 0.27.0: b'))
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
