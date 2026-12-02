import { expect, test } from 'claude-code/testing'

import { buttonLabel, nextValue, parseStatus } from './register'

const ran = (stdout: string) => ({
  value: { exitCode: 0, stdout, stderr: '', isStdoutTruncated: false, isStderrTruncated: false },
})
const failed = (stderr: string) => ({
  value: { exitCode: 2, stdout: '', stderr, isStdoutTruncated: false, isStderrTruncated: false },
})
const PLUGIN_LIST = JSON.stringify([{ id: 'wstack@wstack', enabled: true, installPath: '/w' }])

const STATUS = [
  'away: off',
  'quiet: off',
  'held: 0',
  'settings: /repo/wStack.yaml',
  'device: laptop (default)',
  'dev_mode: to_remote (wStack.yaml, old name work: rename it)',
  'decision: sleep (wStack.yaml)',
].join('\n')

test('status lines become rows with their source', async () => {
  expect(parseStatus(STATUS)).toEqual({
    file: '/repo/wStack.yaml',
    rows: [
      { key: 'device', value: 'laptop', source: 'default' },
      { key: 'dev_mode', value: 'to_remote', source: 'wStack.yaml, old name work: rename it' },
      { key: 'decision', value: 'sleep', source: 'wStack.yaml' },
    ],
  })
  expect(parseStatus('settings: none\ndevice: not set').file).toBe(null)
})

test('a click always sets the other value in the file, never the time default', async () => {
  expect(nextValue({ key: 'device', value: 'laptop', source: 'default' })).toBe('mobile')
  expect(nextValue({ key: 'device', value: 'mobile', source: 'wStack.yaml' })).toBe('laptop')
  expect(nextValue({ key: 'dev_mode', value: 'to_remote', source: 'default' })).toBe('only_local')
  expect(nextValue({ key: 'dev_mode', value: 'only_local', source: 'wStack.yaml' })).toBe('to_remote')
  expect(nextValue({ key: 'dev_mode', value: 'to_remote', source: 'wStack.yaml, old name work: rename it' })).toBe('only_local')
  expect(nextValue({ key: 'decision', value: 'sleep', source: 'wStack.yaml' })).toBe('interact')
  expect(nextValue({ key: 'decision', value: 'interact', source: 'invalid' })).toBe('sleep')
})

test('only a time default is labeled auto', async () => {
  expect(buttonLabel({ key: 'device', value: 'laptop', source: 'default' })).toBe('device: laptop (auto)')
  expect(buttonLabel({ key: 'dev_mode', value: 'to_remote', source: 'wStack.yaml, old name work: rename it' })).toBe('dev_mode: to_remote')
  expect(buttonLabel({ key: 'decision', value: 'sleep', source: 'wStack.yaml' })).toBe('decision: sleep')
  expect(buttonLabel({ key: 'decision', value: 'interact', source: 'invalid' })).toBe('decision: interact (invalid)')
})

test('/wstack-set runs wstack-mode.sh set in the project and answers its line', async ($, on) => {
  const calls: string[][] = []
  on('session.root', () => ({ value: '/repo' }))
  on('process.run', (_, e) => {
    if (e.argv[0] === 'claude') return ran(PLUGIN_LIST)
    calls.push([...e.argv, `cwd=${e.init?.cwd ?? ''}`])
    if (e.argv[2] === 'set') return ran('dev_mode: only_local (wStack.yaml)\n')
    return ran(STATUS)
  })
  const answer = await $.command.run({
    command: 'wstack-set',
    args: 'dev_mode only_local',
    origin: { kind: 'composer' },
    presentation: { isFullscreen: false, columns: 120 },
  })
  expect(JSON.stringify(answer)).toContain('dev_mode: only_local (wStack.yaml)')
  expect(calls).toContainEqual(['bash', '/w/scripts/wstack-mode.sh', 'set', 'dev_mode', 'only_local', 'cwd=/repo'])
})

const BAND = {
  plugin: 'wstack-settings',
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

/** A fake wstack-mode.sh over one in-memory wStack.yaml. `file` holds the keys the file sets. */
function fakeModeScript(file: Record<string, string>, defaults: Record<string, string>) {
  const sets: string[] = []
  const line = (key: string) => (key in file ? `${key}: ${file[key]} (wStack.yaml)` : `${key}: ${defaults[key]} (default)`)
  const handler = (_: unknown, e: { argv: readonly string[] }) => {
    if (e.argv[0] === 'claude') return ran(PLUGIN_LIST)
    const [, , action = '', key = '', value = ''] = e.argv
    if (action === 'set') {
      sets.push(`${key} ${value}`)
      if (value === 'work' || value === 'quiet') return failed(`settings: dev_mode ${value} is now to_remote`)
      file[key] = value
      return ran(`${line(key)}\n`)
    }
    return ran(['settings: /repo/wStack.yaml', ...['device', 'dev_mode', 'decision'].map(line)].join('\n'))
  }
  return { sets, handler }
}

test('a click on the band writes the other value and the band drops (auto)', async ($, on) => {
  const fake = fakeModeScript({ decision: 'sleep' }, { device: 'laptop', dev_mode: 'to_remote', decision: 'sleep' })
  on('session.root', () => ({ value: '/repo' }))
  on('process.run', fake.handler)
  on('ui.toast', () => ({ value: undefined }))
  await $.command.run(SHOW)
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect((await ui.find({ key: 'dev_mode' }))?.text).toContain('dev_mode: to_remote (auto)')

  await ui.press({ key: 'dev_mode' })
  await ui.press({ key: 'decision' })
  await ui.press({ key: 'decision' })

  expect(fake.sets).toEqual(['dev_mode only_local', 'decision interact', 'decision sleep'])
  expect((await ui.find({ key: 'dev_mode' }))?.text).toContain('dev_mode: only_local')
  expect((await ui.find({ key: 'dev_mode' }))?.text).not.toContain('(auto)')
  expect((await ui.find({ key: 'decision' }))?.text).toContain('decision: sleep')
  expect((await ui.find({ key: 'decision' }))?.text).not.toContain('(auto)')
  await ui.unmount()
})

test('a click on a stale band writes the other value of what it shows', async ($, on) => {
  const file: Record<string, string> = {}
  const defaults = { device: 'laptop', dev_mode: 'to_remote', decision: 'sleep' }
  const fake = fakeModeScript(file, defaults)
  on('session.root', () => ({ value: '/repo' }))
  on('process.run', fake.handler)
  on('ui.toast', () => ({ value: undefined }))
  await $.command.run(SHOW)
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })

  defaults.decision = 'interact'  // 9:00 passed after the band showed sleep (auto)
  await ui.press({ key: 'decision' })
  file.device = 'mobile'  // a hand edit after the band showed laptop (auto)
  await ui.press({ key: 'device' })

  expect(fake.sets).toEqual(['decision interact', 'device mobile'])
  expect((await ui.find({ key: 'decision' }))?.text).toContain('decision: interact')
  await ui.unmount()
})

test('a project without wStack.yaml still shows the band, with the init hint', async ($, on) => {
  on('session.root', () => ({ value: '/elsewhere' }))
  on('process.run', (_, e) => {
    if (e.argv[0] === 'claude') return ran(PLUGIN_LIST)
    return ran('settings: none\ndevice: not set\ndev_mode: not set\ndecision: not set\n')
  })
  await $.command.run(SHOW)
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect((await ui.find({ type: 'Text', text: /no wStack\.yaml/ }))?.text).toContain('/wstack:init-service')
  await ui.unmount()
})
