import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register } from 'claude-code'

import type { BandWarning, SettingKey, SettingRow, SettingsView } from '../types'

const COMMAND = 'wstack-set'
const view = atom({ plugin: 'wstack', key: 'view' } as const, null as SettingsView | null)
const CHOICES: Record<SettingKey, readonly [string, string]> = {
  device: ['laptop', 'mobile'],
  dev_mode: ['to_remote', 'only_local'],
  decision: ['interact', 'sleep'],
}
const KEYS = Object.keys(CHOICES) as SettingKey[]
const FILE_SOURCE = 'wStack.yaml'  // an old dev_mode name adds ", old name <name>: rename it" after it
const USAGE = `usage: /${COMMAND} [<key> <value>]. Keys: device laptop|mobile, dev_mode to_remote|only_local, decision interact|sleep. The value default uses the time default.`

/** The wstack options that `status` reads to find the session's task, named as the wstack command hooks get them. */
type OptionEnv = Record<string, string>

/** Parses `wstack-mode.sh status`: "settings: <path>|none", "<key>: <value> (<source>)", and "task: <task_id>|none" lines. */
export function parseStatus(stdout: string): SettingsView {
  const lines = stdout.split('\n')
  const fileLine = lines.find(line => line.startsWith('settings: '))
  const file = fileLine && fileLine !== 'settings: none' ? fileLine.slice('settings: '.length) : null
  const rows: SettingRow[] = []
  for (const key of KEYS) {
    const match = lines.map(line => line.match(new RegExp(`^${key}: (\\S+) \\((.+)\\)$`))).find(Boolean)
    const [, value, source] = match ?? []
    if (value && source) rows.push({ key, value, source })
  }
  const taskLine = lines.find(line => line.startsWith('task: '))
  const task = taskLine && taskLine !== 'task: none' ? taskLine.slice('task: '.length) : null
  const has = (line: string) => lines.includes(line)
  const heldLine = lines.find(line => line.startsWith('held: '))
  const errorsLine = lines.find(line => line.startsWith('errors: '))
  return {
    file,
    rows,
    task,
    away: has('away: on'),
    quiet: has('quiet: on'),
    held: Number(heldLine?.slice('held: '.length)) || 0,
    guard: !has('guard: off'),  // an older status prints no guard line
    errors: Number(errorsLine?.slice('errors: '.length)) || 0,
    enforce: has('enforce: on'),
  }
}

/** The states the band shows in color, the kill switch first. A normal session has none. */
export function warnings(settings: SettingsView): BandWarning[] {
  return [
    ...(settings.guard ? [] : [{ label: 'GUARD OFF', color: 'error' as const }]),
    ...(settings.errors > 0 ? [{ label: `errors: ${settings.errors}`, color: 'error' as const }] : []),
    ...(settings.away ? [{ label: 'away: on', color: 'warning' as const }] : []),
    ...(settings.quiet ? [{ label: 'quiet: on', color: 'warning' as const }] : []),
    ...(settings.held > 0 ? [{ label: `held: ${settings.held}`, color: 'warning' as const }] : []),
  ]
}

/** The value after a click: always the other choice, written to the file. Only `/wstack-set <key> default` brings the time default back. */
export function nextValue(row: SettingRow): string {
  const [first, second] = CHOICES[row.key]
  return row.value === first ? second : first
}

export function buttonLabel(row: SettingRow): string {
  if (row.source === 'default') return `${row.key}: ${row.value} (auto)`
  if (row.source.startsWith(FILE_SOURCE)) return `${row.key}: ${row.value}`
  return `${row.key}: ${row.value} (${row.source})`
}

/** Runs this plugin's wstack-mode.sh in the session's project, with the plugin root and session id a command hook gets. */
async function runMode($: EngineInterface, optionEnv: OptionEnv, args: string[]) {
  const pluginEnv = await $.process.hookEnv()
  const modeScript = `${pluginEnv.CLAUDE_PLUGIN_ROOT}/scripts/wstack-mode.sh`
  return $.process.run(['bash', modeScript, ...args], { cwd: await $.session.root(), env: { ...pluginEnv, ...optionEnv } })
}

async function refresh($: EngineInterface, optionEnv: OptionEnv): Promise<SettingsView | null> {
  const status = await runMode($, optionEnv, ['status'])
  const settings = status.exitCode === 0 ? parseStatus(status.stdout) : null
  await update($, view, () => settings)
  return settings
}

async function setValue($: EngineInterface, optionEnv: OptionEnv, key: string, value: string): Promise<string> {
  const result = await runMode($, optionEnv, ['set', key, value])
  await refresh($, optionEnv)
  return result.exitCode === 0 ? result.stdout.trim() : result.stderr.trim() || USAGE
}

async function clickSetting($: EngineInterface, optionEnv: OptionEnv, shownRow: SettingRow): Promise<void> {
  // The other value of what the person saw, even when the file or the time default changed after the draw.
  $.ui.toast(await setValue($, optionEnv, shownRow.key, nextValue(shownRow)))
}

export const register: Register = (on, options) => {
  const optionEnv: OptionEnv = {
    ...(typeof options.vault_path === 'string' && { CLAUDE_PLUGIN_OPTION_VAULT_PATH: options.vault_path }),
    ...(typeof options.tasks_dir === 'string' && { CLAUDE_PLUGIN_OPTION_TASKS_DIR: options.tasks_dir }),
  }

  on('session.start', async ($, e, next) => {
    await $.command.register({ name: COMMAND, description: 'Show or set the wStack.yaml settings of this project' })
    await refresh($, optionEnv)
    return next(e)
  })

  on('turn.complete', async ($, e, next) => {
    await refresh($, optionEnv)  // the time defaults change over the day, and the file can change by hand
    return next(e)
  })

  on('command.run', { command: COMMAND }, async ($, e) => {
    const [key, value, ...rest] = e.args.trim().split(/\s+/).filter(Boolean)
    if (key && value && rest.length === 0) return { text: await setValue($, optionEnv, key, value) }
    if (key) return { text: USAGE }
    const settings = await refresh($, optionEnv)
    if (!settings?.file) return { text: 'This project has no wStack.yaml. Run /wstack:align-contract first.' }
    const shown = settings.rows.map(row => `${row.key}: ${row.value} (${row.source})`).join('\n')
    return { text: `${settings.file}\n${shown}\ntask: ${settings.task ?? 'none'}\n${USAGE}` }
  })

  on('ui.render', { component: 'AbovePrompt' }, async ($, e, next) => {
    const settings = await read($, view)
    if (e.props.hasSurvey || !settings) return next(e)  // null until wstack-mode.sh status answers
    const { Box, Button, Text } = $.ui.resolve(e)
    // What the hooks enforce, then each state that needs a look: the kill switch, the global flags, the held steps.
    const states = [
      ...(settings.enforce ? [<Text key="enforce" color="success">{' sleep enforced'}</Text>] : []),
      ...warnings(settings).map(warning => <Text key={warning.label} color={warning.color}>{` ${warning.label}`}</Text>),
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
        {settings.rows.map(row => (
          <Button key={row.key} label={buttonLabel(row)} onPress={() => clickSetting($, optionEnv, row)} />
        ))}
        <Text dimColor>{` task: ${settings.task ?? 'none'}`}</Text>
        {states}
      </Box>
    )
  })
}
