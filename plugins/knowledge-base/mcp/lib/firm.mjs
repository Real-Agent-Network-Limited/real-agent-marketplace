// A firm's project address and publishable key, found by its short name, its slug, from Real Agent's connector. The
// connector's sign-in page for the firm, https://mcp.realagent.network/<slug>/sign-in/, already publishes both, with the
// firm's name, in its config.js, for the page's own sign-in form: they are public values, and the publishable key opens
// nothing without a person's password. So a person signing in on a new computer gives only their email and the firm's
// short name, and types their password at the sign-in's hidden prompt.
import process from "node:process";
import { projectUrl } from "./session.mjs";

/**
 * Real Agent's connector. REAL_AGENT_CONNECTOR names a stand-in on this computer for a test, at 127.0.0.1 or localhost,
 * or the connector itself: the project address it gives is where the person's password goes, so no setting points it elsewhere.
 */
export const CONNECTOR = "https://mcp.realagent.network";
export function connectorBase(env = process.env) {
  const given = env.REAL_AGENT_CONNECTOR;
  if (!given) return CONNECTOR;
  let url;
  try { url = new URL(given); } catch { url = null; }
  if (url?.origin === CONNECTOR) return CONNECTOR;
  const local = url && (url.hostname === "127.0.0.1" || url.hostname === "localhost") && (url.protocol === "http:" || url.protocol === "https:");
  if (!local) throw new Error(`REAL_AGENT_CONNECTOR names ${given}, which is not a stand-in on this computer. Remove it, and run it again.`);
  return url.origin;
}

// The connector's rule for a slug, as workers/connector/src/slug.ts holds it.
const SLUG = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
const RESERVED = ["api", "start", "chat", "slack"];

/**
 * The slug a person typed, which may be the short name alone, or the connector's address for the firm with it, such as
 * https://mcp.realagent.network/acme or that address's sign-in page. Null when it is neither.
 */
export function firmSlug(typed) {
  let text = String(typed ?? "").trim();
  const address = /^(?:https?:\/\/)?mcp\.realagent\.network\/([^/?#]+)/i.exec(text);
  if (address) text = address[1];
  text = text.toLowerCase();
  return text.length >= 2 && text.length <= 40 && SLUG.test(text) && !RESERVED.includes(text) ? text : null;
}

/** The firm's details from the sign-in page's config.js, as the connector writes it: window.REAL_AGENT = {...}; */
export function parseConfig(text) {
  const found = /^window\.REAL_AGENT = (\{.*\});\s*$/s.exec(String(text));
  if (!found) return null;
  let config;
  try { config = JSON.parse(found[1]); } catch { return null; }
  const url = projectUrl(config?.url);
  if (!url || typeof config.key !== "string" || !config.key || typeof config.name !== "string") return null;
  return { url, key: config.key, name: config.name };
}

/**
 * The firm's project address, publishable key and name, read from the connector. Throws one sentence the person can act
 * on: no firm with that short name, or the connector could not be reached.
 */
export async function findFirm(typed, { env = process.env, fetchImpl = fetch } = {}) {
  const slug = firmSlug(typed);
  if (!slug) throw new Error(`${typed} is not a firm's short name. It is the last part of your firm's Real Agent address, https://mcp.realagent.network/<short name>. An administrator can tell you it.`);
  const address = `${connectorBase(env)}/${slug}/sign-in/config.js`;
  let res;
  try { res = await fetchImpl(address, { redirect: "error", signal: AbortSignal.timeout(15_000) }); }
  catch (err) { throw new Error(`Real Agent's connector could not be reached at ${connectorBase(env)}: ${err?.cause?.code ?? err?.message ?? err}. Check this computer is online, and run it again.`); }
  if (res.status === 404) throw new Error(`No firm uses Real Agent under the short name ${slug}. Check it with an administrator.`);
  if (!res.ok) throw new Error(`Real Agent's connector answered ${res.status} for ${slug}. Run it again in a minute, or email support@realagent.network.`);
  const firm = parseConfig(await res.text());
  if (!firm) throw new Error(`Real Agent's connector gave no project for ${slug}. Email support@realagent.network.`);
  return { slug, ...firm };
}
