/**
 * The night and day state of the session's project. `file` is null when the project has no wStack.yaml. `modeSource` is the text in
 * the brackets of the mode line, such as "window 22:00-08:00" or "flip until 22:00". `task` is the id of the session's open wStack
 * task, null for none. `guard` is false when the kill switch is on. `enforce` is true when the night hooks act. `settingErrors` holds
 * the error lines of wStack.yaml (an old key, a bad value or entry), `notes` the leftover files and lines.
 */
export type SettingsView = {
  file: string | null
  mode: string
  modeSource: string
  audience: string
  queue: number
  allow: string[]
  task: string | null
  guard: boolean
  errors: number
  enforce: boolean
  settingErrors: string[]
  notes: string[]
}

/** One state the band shows in color, only while it applies. */
export type BandWarning = { label: string; color: 'error' | 'warning' }

declare module 'claude-code' {
  interface PluginState {
    'wstack': { view: SettingsView | null; statusError: string | null }
  }
}
