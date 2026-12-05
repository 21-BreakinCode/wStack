export type SettingKey = 'device' | 'dev_mode' | 'decision'

/** One line of `wstack-mode.sh status`: the value and where it comes from (wStack.yaml, default, or invalid). */
export type SettingRow = { key: SettingKey; value: string; source: string }

/**
 * The settings of the session's project. `file` is null when the project has no wStack.yaml. `task` is the id of the session's
 * open wStack task, null for none. `guard` is false when the kill switch is on. `enforce` is true when the sleep hooks act.
 */
export type SettingsView = {
  file: string | null
  rows: SettingRow[]
  task: string | null
  away: boolean
  quiet: boolean
  held: number
  guard: boolean
  errors: number
  enforce: boolean
}

/** One state the band shows in color, only while it applies. */
export type BandWarning = { label: string; color: 'error' | 'warning' }

declare module 'claude-code' {
  interface PluginState {
    'wstack': { view: SettingsView | null }
  }
}
