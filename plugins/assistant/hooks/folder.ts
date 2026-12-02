// Whether the session's folder is a Real Agent folder. The Dashboard row and Real Agent's look are drawn only there:
// Real Agent's plugins are installed at user scope, so they load in every folder on the computer.
//
// A folder is Real Agent's when all three hold:
//   - its .claude/settings.json names one of Real Agent's agents;
//   - its actor file, .okb-actor.json, names a project;
//   - its folder mark, .real-agent-folder.json, names that same project.
// The agent's name alone cannot decide it: another product built on OKB uses the same agent names and the same actor
// file. The mark is written by Real Agent's sign-in and by real-agent sync, as the knowledge-base plugin's
// mcp/lib/actor-file.mjs says.
// Each hook reads the files with $.fs.read itself: Claude Code's validator refuses $ passed to a function in another file.
const AGENTS = ['assistant:assistant', 'real-agent:database-operator', 'business-analyst:business-analyst']

const PROJECT_REF = /^[a-z0-9]{20}$/

/** The three files of the session's folder, cwd, that decide it. */
export function folderFiles(cwd: string): { settings: string; actor: string; mark: string } {
  const root = cwd.replace(/\/$/, '')

  return { settings: `${root}/.claude/settings.json`, actor: `${root}/.okb-actor.json`, mark: `${root}/.real-agent-folder.json` }
}

function parse(text: unknown): Record<string, unknown> | null {
  try {
    const value = JSON.parse(String(text))

    return value && typeof value === 'object' && !Array.isArray(value) ? value : null
  } catch {
    return null
  }
}

/**
 * True when the three files' texts make a Real Agent folder. A file that is missing (null) or is not JSON gives false.
 */
export function isRealAgentFolder(settings: unknown, actor: unknown, mark: unknown): boolean {
  if (settings == null || actor == null || mark == null) {
    return false
  }
  const agent = parse(settings)?.agent
  const ref = parse(actor)?.project_ref

  return typeof agent === 'string' && AGENTS.includes(agent.trim())
    && typeof ref === 'string' && PROJECT_REF.test(ref)
    && parse(mark)?.project_ref === ref
}
