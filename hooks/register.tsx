import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register } from 'claude-code'

import type { BandWarning, SettingsView } from '../types'

const COMMAND = 'wstack-set'
const view = atom({ plugin: 'wstack', key: 'view' } as const, null as SettingsView | null)
const statusError = atom({ plugin: 'wstack', key: 'statusError' } as const, null as string | null)
const USAGE = `usage: /${COMMAND} away|here|auto|scope <solo|team>|away-window <HH:MM-HH:MM>`
const TIME_WINDOW = /^\d\d:\d\d-\d\d:\d\d$/

/** The wstack options that `status` reads to find the session's task, named as the wstack command hooks get them. */
type OptionEnv = Record<string, string>

const valueOf = (lines: string[], key: string) => lines.find(line => line.startsWith(`${key}: `))?.slice(key.length + 2)

/** The old status words of the plugin before 0.29.0, which a session on an older install still prints. */
const OLD_WORDS: Record<string, string> = { night: 'away', day: 'here', me: 'solo' }
const newWord = (word: string) => OLD_WORDS[word] ?? word

/**
 * Parses the mode script `status`: "work_mode: <away|here> (<source>)", scope, queue, allow, guard, errors, settings, error,
 * note, enforce, and task lines. It also reads the old "mode: <night|day>" and "audience: <me|team>" lines of an older install.
 */
export function parseStatus(stdout: string): SettingsView {
  const lines = stdout.split('\n')
  const modeLine = valueOf(lines, 'work_mode') ?? valueOf(lines, 'mode')
  const [, mode = 'here', modeSource = ''] = modeLine?.match(/^(\S+) \((.*)\)$/) ?? []
  const settingsPath = valueOf(lines, 'settings')
  const task = valueOf(lines, 'task')
  return {
    file: settingsPath && settingsPath !== 'none' ? settingsPath : null,
    mode: newWord(mode),
    modeSource,
    scope: newWord(valueOf(lines, 'scope') ?? valueOf(lines, 'audience') ?? 'team'),
    queue: Number(valueOf(lines, 'queue')) || 0,
    task: task && task !== 'none' ? task : null,
    guard: !lines.includes('guard: off'),
    errors: Number(valueOf(lines, 'errors')) || 0,
    enforce: lines.includes('enforce: on'),
    settingErrors: lines.filter(line => line.startsWith('error: ')).map(line => line.slice('error: '.length)),
    notes: lines.filter(line => line.startsWith('note: ')).map(line => line.slice('note: '.length)),
  }
}

/** The short band label of a `note:` line: what is gone or unused, without the how-to-fix tail. */
function noteLabel(note: string): string {
  if (/^the \S+ file in /.test(note)) return 'old mode file is gone'
  if (note.startsWith('device ')) return 'device is unused'
  return note.split(' since ')[0]
}

/** The short band label of an `error:` line: an old key points to /wstack:mode, a bad value shows its own text. */
function settingErrorLabel(text: string): string {
  const goneKey = text.match(/^(\S+) in wStack\.yaml is gone/)
  return goneKey ? `${goneKey[1]} is gone: see /wstack:mode` : text
}

/** The time the mode lasts to: a flip names it, a window ends at its other edge. */
function untilTime(settings: SettingsView): string | null {
  const flipUntil = settings.modeSource.match(/^flip until (\S+)$/)
  if (flipUntil) return flipUntil[1]
  const window = settings.modeSource.match(/^window (\S+)-(\S+)$/)
  if (!window) return null
  return settings.mode === 'away' ? window[2] : window[1]
}

/** The states the band shows in color, the kill switch first. A normal session has none. */
export function warnings(settings: SettingsView): BandWarning[] {
  return [
    ...(settings.guard ? [] : [{ label: 'GUARD OFF', color: 'error' as const }]),
    ...(settings.errors > 0 ? [{ label: `errors: ${settings.errors}`, color: 'error' as const }] : []),
    ...settings.settingErrors.map(text => ({ label: settingErrorLabel(text), color: 'error' as const })),
    ...settings.notes.map(note => ({ label: noteLabel(note), color: 'warning' as const })),
  ]
}

/** The mode button: "away · until 08:00", and "away (flipped) · until 08:00" after a flip. */
export function buttonLabel(settings: SettingsView): string {
  const flipped = settings.modeSource.startsWith('flip') ? ' (flipped)' : ''
  const until = untilTime(settings)
  return `${settings.mode}${flipped}${until ? ` · until ${until}` : ''}`
}

/** The mode a press switches to. */
export const otherMode = (settings: SettingsView): 'away' | 'here' => (settings.mode === 'away' ? 'here' : 'away')

/** Runs this plugin's mode script in the session's project, with the plugin root and session id a command hook gets. */
async function runMode($: EngineInterface, optionEnv: OptionEnv, args: string[]) {
  const pluginEnv = await $.process.hookEnv()
  const modeScript = `${pluginEnv.CLAUDE_PLUGIN_ROOT}/scripts/wstack-mode.sh`
  return $.process.run(['bash', modeScript, ...args], { cwd: await $.session.root(), env: { ...pluginEnv, ...optionEnv } })
}

async function refresh($: EngineInterface, optionEnv: OptionEnv): Promise<SettingsView | null> {
  const status = await runMode($, optionEnv, ['status'])
  const settings = status.exitCode === 0 ? parseStatus(status.stdout) : null
  const failure = status.exitCode === 0 ? null : status.stderr.trim().split('\n')[0] || `exit ${status.exitCode}`
  await update($, view, () => settings)
  await update($, statusError, () => failure)
  return settings
}

/** Runs one mode script command, refreshes the band, and answers its line or its error text. */
async function runAndRefresh($: EngineInterface, optionEnv: OptionEnv, args: string[]): Promise<string> {
  const result = await runMode($, optionEnv, args)
  await refresh($, optionEnv)
  return result.exitCode === 0 ? result.stdout.trim() : result.stderr.trim() || USAGE
}

/** Maps the words of `/wstack-set` to mode script arguments; null when the words are not a command. */
function modeArgs(words: string[]): string[] | null {
  const [action, value] = words
  if (words.length === 1 && ['away', 'here', 'auto'].includes(action)) return [action]
  if (words.length === 2 && action === 'scope' && ['solo', 'team'].includes(value)) return ['set', 'scope', value]
  if (words.length === 2 && action === 'away-window' && TIME_WINDOW.test(value)) return ['set', 'away_window', value]
  return null
}

export const register: Register = (on, options) => {
  const optionEnv: OptionEnv = {
    ...(typeof options.vault_path === 'string' && { CLAUDE_PLUGIN_OPTION_VAULT_PATH: options.vault_path }),
    ...(typeof options.tasks_dir === 'string' && { CLAUDE_PLUGIN_OPTION_TASKS_DIR: options.tasks_dir }),
  }

  on('session.start', async ($, e, next) => {
    await $.command.register({ name: COMMAND, description: 'Show or flip the work_mode (away or here) of this project' })
    await refresh($, optionEnv)
    return next(e)
  })

  on('turn.complete', async ($, e, next) => {
    await refresh($, optionEnv)  // the window edges pass over the day, and the file can change by hand
    return next(e)
  })

  on('command.run', { command: COMMAND }, async ($, e) => {
    const words = e.args.trim().split(/\s+/).filter(Boolean)
    if (words.length > 0) {
      const args = modeArgs(words)
      return { text: args ? await runAndRefresh($, optionEnv, args) : USAGE }
    }
    const settings = await refresh($, optionEnv)
    if (!settings?.file) return { text: 'This project has no wStack.yaml. Run /wstack:align-contract first.' }
    return { text: `${settings.file}\n${buttonLabel(settings)}\nscope: ${settings.scope}\nqueue: ${settings.queue}\ntask: ${settings.task ?? 'none'}\n${USAGE}` }
  })

  on('ui.render', { component: 'AbovePrompt' }, async ($, e, next) => {
    const settings = await read($, view)
    const failure = await read($, statusError)
    if (e.props.hasSurvey || (!settings && !failure)) return next(e)  // both null until the status answers
    const { Box, Button, Text } = $.ui.resolve(e)
    if (!settings) return <Box><Text color="error">{`wStack status failed: ${failure}`}</Text></Box>
    const states = [
      ...(settings.enforce ? [<Text key="enforce" color="success">{' away enforced'}</Text>] : []),
      ...warnings(settings).map((warning, index) => <Text key={`${index}-${warning.label}`} color={warning.color}>{` ${warning.label}`}</Text>),
    ]
    // Shown in every project where the wstack plugin is on: the band is part of it.
    if (!settings.file) {
      const foundTask = settings.task ? ` task: ${settings.task}` : ''
      return (
        <Box>
          <Text dimColor>{`wStack: no wStack.yaml here. Run /wstack:align-contract to add one.${foundTask}`}</Text>
          {states}
        </Box>
      )
    }
    return (
      <Box>
        <Text dimColor>wStack </Text>
        <Button key="mode" label={buttonLabel(settings)} onPress={async () => $.ui.toast(await runAndRefresh($, optionEnv, [otherMode(settings)]))} />
        <Text dimColor>{` · ${settings.scope} · queue ${settings.queue} · task: ${settings.task ?? 'none'}`}</Text>
        {states}
      </Box>
    )
  })
}
