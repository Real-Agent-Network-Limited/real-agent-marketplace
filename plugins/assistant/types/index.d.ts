// The values the assistant plugin's hooks module keeps in the session's state: how many jobs real-agent work is helping
// with, which the Dashboard row draws from.
export type HelpingWith = number

declare module 'claude-code' {
  interface PluginState {
    assistant: { helpingWith: HelpingWith }
  }
}
