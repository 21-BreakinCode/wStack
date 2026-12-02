import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register } from 'claude-code'

import type { SettingKey, SettingRow, SettingsView } from '../types'

const COMMAND = 'wstack-set'
const view = atom({ plugin: 'wstack-settings', key: 'view' } as const, null as SettingsView | null)
const CHOICES: Record<SettingKey, readonly [string, string]> = {
  device: ['laptop', 'mobile'],
  dev_mode: ['to_remote', 'only_local'],
  decision: ['interact', 'sleep'],
}
const KEYS = Object.keys(CHOICES) as SettingKey[]
const FILE_SOURCE = 'wStack.yaml'  // an old dev_mode name adds ", old name <name>: rename it" after it
const USAGE = `usage: /${COMMAND} [<key> <value>]. Keys: device laptop|mobile, dev_mode to_remote|only_local, decision interact|sleep. The value default uses the time default.`

let modeScript: string | null = null  // the installed wstack-mode.sh, found once per load

/** Parses `wstack-mode.sh status`: "settings: <path>|none" and "<key>: <value> (<source>)" lines. */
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
  return { file, rows }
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

async function findModeScript($: EngineInterface): Promise<string | null> {
  const listed = await $.process.run(['claude', 'plugin', 'list', '--json'], { timeoutMs: 20000 })
  if (listed.exitCode !== 0) return null
  const plugins = JSON.parse(listed.stdout) as { id: string; enabled: boolean; installPath: string }[]
  const wstack = plugins.find(plugin => plugin.id === 'wstack@wstack' && plugin.enabled)
  return wstack ? `${wstack.installPath}/scripts/wstack-mode.sh` : null
}

async function runMode($: EngineInterface, args: string[]) {
  if (!modeScript) modeScript = await findModeScript($)
  if (!modeScript) return { exitCode: 1, stdout: '', stderr: 'the wstack plugin is not installed and enabled' }
  const result = await $.process.run(['bash', modeScript, ...args], { cwd: await $.session.root() })
  if (result.exitCode !== 0) modeScript = null  // a plugin update moves the script: look it up again next time
  return result
}

async function refresh($: EngineInterface): Promise<SettingsView | null> {
  const status = await runMode($, ['status'])
  const settings = status.exitCode === 0 ? parseStatus(status.stdout) : null
  await update($, view, () => settings)
  return settings
}

async function setValue($: EngineInterface, key: string, value: string): Promise<string> {
  const result = await runMode($, ['set', key, value])
  await refresh($)
  return result.exitCode === 0 ? result.stdout.trim() : result.stderr.trim() || USAGE
}

async function clickSetting($: EngineInterface, key: SettingKey): Promise<void> {
  const current = (await refresh($))?.rows.find(row => row.key === key)  // the drawn row can be older than the file
  if (!current) return $.ui.toast(`wStack: cannot read ${key}. Run /${COMMAND} to see why.`)
  $.ui.toast(await setValue($, key, nextValue(current)))
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    await $.command.register({ name: COMMAND, description: 'Show or set the wStack.yaml settings of this project' })
    await refresh($)
    return next(e)
  })

  on('turn.complete', async ($, e, next) => {
    await refresh($)  // the time defaults change over the day, and the file can change by hand
    return next(e)
  })

  on('command.run', { command: COMMAND }, async ($, e) => {
    const [key, value, ...rest] = e.args.trim().split(/\s+/).filter(Boolean)
    if (key && value && rest.length === 0) return { text: await setValue($, key, value) }
    if (key) return { text: USAGE }
    const settings = await refresh($)
    if (!settings?.file) return { text: 'This project has no wStack.yaml. Run /wstack:init-service first.' }
    const shown = settings.rows.map(row => `${row.key}: ${row.value} (${row.source})`).join('\n')
    return { text: `${settings.file}\n${shown}\n${USAGE}` }
  })

  on('ui.render', { component: 'AbovePrompt' }, async ($, e, next) => {
    const settings = await read($, view)
    if (e.props.hasSurvey || !settings) return next(e)  // null until wstack-mode.sh status answers
    const { Box, Button, Text } = $.ui.resolve(e)
    // Shown in every project: only the user or project settings.json turns the band off, by disabling this plugin.
    if (!settings.file) return <Text dimColor>wStack: no wStack.yaml here. Run /wstack:init-service to add one.</Text>
    return (
      <Box>
        <Text dimColor>wStack </Text>
        {settings.rows.map(row => (
          <Button key={row.key} label={buttonLabel(row)} onPress={() => clickSetting($, row.key)} />
        ))}
      </Box>
    )
  })
}
