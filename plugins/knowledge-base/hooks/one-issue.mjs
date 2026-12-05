// Keeps the assistant and the business analyst to one issue in each reply. Runs as a
// Stop hook, with the hook's input on stdin as Claude Code gives it. For those agents, it counts the sentences
// ending in a question mark in the reply's own prose: outside fenced code, block quotes and table rows, so a quoted
// reply, a drafted message or a table of records is not counted. More than one, with `stop_hook_active` false, sends
// the reply back once to be rewritten with the first question only. A second try stands, and every other session's
// reply goes ahead. The reply is `last_assistant_message`, or the last agent turn of `transcript_path` on a Claude
// Code that gives none.
//
// In a session whose tool list holds the desktop app's wrap_up, a turn that drew a question card with the connector's
// show_card, and carried out no wrap_up call, is sent back once to ask the card's question there.
import { readFileSync, realpathSync } from "node:fs";
import { argv, stdin, stdout } from "node:process";
import { fileURLToPath } from "node:url";
import { AGENTS, REAL_AGENT_LISTED } from "./agent-tools.mjs";
import { readSession } from "./session-copy.mjs";

// The business analyst's agent_type, which agent-tools.mjs holds once setup has finished in its folder.
export const ANALYST = "business-analyst:business-analyst";

/** The agents the hook keeps to one issue. */
export const KEPT = [...new Set([...Object.keys(AGENTS), ANALYST])];

export const REASON = "Your reply asks more than one question. Ask the first one only, and stop.";

/** The questions a reply asks in its own prose: each sentence ending in a question mark, outside fenced
 * code, block quotes and table rows. A fence closes only on the marker that opened it. */
export function questions(reply) {
  let fence = null, count = 0;
  for (const line of String(reply ?? "").split("\n")) {
    const opens = line.match(/^\s*(```|~~~)/)?.[1];
    if (fence) { if (opens === fence) fence = null; continue; }
    if (opens) { fence = opens; continue; }
    if (/^\s*(>|\|)/.test(line)) continue;
    count += (line.replace(/`[^`]*`/g, "").match(/\?(?=\s|$|["')\]*_])/g) ?? []).length;
  }
  return count;
}

/** The reply the hook judges: `last_assistant_message`, or the transcript's last agent turn without it. */
export function reply(input) {
  if (typeof input?.last_assistant_message === "string") return input.last_assistant_message;
  if (!input?.transcript_path) return "";
  return readSession(input.transcript_path).turns.filter(turn => turn.who === "Agent").at(-1)?.text ?? "";
}

export const WRAP_UP = "mcp__ccd_turn__wrap_up";
export const CARD_REASON = `You showed a question card with show_card, and asked its question nowhere. Ask it word for word with ${WRAP_UP}, ` +
  "as the turn's one question, and leave it out of the reply.";

/** The transcript's lines since the person's last message: a user line with text of its own, not a tool's result. */
function turnLines(text) {
  const parsed = [];
  for (const line of String(text ?? "").split("\n")) { try { if (line.trim()) parsed.push(JSON.parse(line)); } catch {} }
  const personal = (l) => l?.type === "user" && !l.isMeta && (typeof l.message?.content === "string"
    || (Array.isArray(l.message?.content) && l.message.content.some((b) => b?.type === "text") && !l.message.content.some((b) => b?.type === "tool_result")));
  let from = 0;
  parsed.forEach((l, i) => { if (personal(l)) from = i + 1; });
  return parsed.slice(from);
}

/** Whether a call in the turn whose name and input pass the test was carried out: its result is there, and no refusal. */
function carried(lines, test) {
  const ids = lines.filter((l) => l.type === "assistant").flatMap((l) => Array.isArray(l.message?.content) ? l.message.content : [])
    .filter((b) => b?.type === "tool_use" && test(String(b.name ?? ""), b.input ?? {})).map((b) => b.id);
  return lines.filter((l) => l.type === "user").flatMap((l) => Array.isArray(l.message?.content) ? l.message.content : [])
    .some((b) => b?.type === "tool_result" && ids.includes(b.tool_use_id) && !b.is_error);
}

/** Whether the turn drew a question card and asked no question in the next-step box, in a session that has the box. */
export function cardUnasked(text) {
  if (!String(text ?? "").includes(`"name":"${WRAP_UP}"`)) return false;
  const lines = turnLines(text);
  // Only Real Agent's connector's show_card, known by its own tools in the session's tool list: another connector may
  // have a tool of that name.
  const realAgent = (name) => {
    const server = /^mcp__(.+)__show_card$/.exec(name)?.[1];
    return !!server && REAL_AGENT_LISTED.every((t) => text.includes(`"mcp__${server}__${t}"`));
  };
  return carried(lines, (name, input) => realAgent(name) && input.kind === "question") && !carried(lines, (name) => name === WRAP_UP);
}

/** The hook's answer for one input: the block with its reason, or null when the reply goes ahead. The transcript's text
 * is read from transcript_path unless given. */
export function decide(input, transcript) {
  if (!KEPT.includes(input?.agent_type) || input?.stop_hook_active) return null;
  if (questions(reply(input)) > 1) return { decision: "block", reason: REASON };
  let text = transcript;
  if (text === undefined && input?.transcript_path) { try { text = readFileSync(input.transcript_path, "utf8"); } catch { text = ""; } }
  return cardUnasked(text) ? { decision: "block", reason: CARD_REASON } : null;
}

const real = file => { try { return realpathSync(file); } catch { return file; } };
// Any failure here lets the reply go ahead: the hook guards the reply's shape, and nothing else.
if (argv[1] && real(fileURLToPath(import.meta.url)) === real(argv[1])) {
  try {
    let text = "";
    for await (const chunk of stdin) text += chunk;
    const block = decide(JSON.parse(text));
    if (block) stdout.write(JSON.stringify(block));
  } catch {}
  process.exit(0);
}
