// real-agent.mjs setup: sets up one person's folder from the Terminal. One folder works in one client's
// project as one person. It makes the folder, where the person puts files for their agent and the agent
// keeps its work, writes the folder's agent setting,
// installs the agent's plugin from the real-agent marketplace, and runs the sign-in with --folder, which
// writes the folder's actor file. Its last step, the first after a first sign-in, is real-agent sync in the
// folder, which installs the firm's own release of its plugins from OKB in place of the public copy.
//
//   node real-agent.mjs setup [--folder <folder>] --email <email> [--url <project URL> --key <publishable key>] [--agent <plugin>:<agent>] [--new-password]
//   node real-agent.mjs setup [--folder <folder>] --email <email> --url <project URL> --key <publishable key> --join [--agent <plugin>:<agent>]
//   node real-agent.mjs setup --owner --folder <folder>
//   node real-agent.mjs setup --owner [--folder <folder>] --folder-only
//   node real-agent.mjs setup --work-folder [--folder <setup folder>]
//
// --join is the first sign-in of a person their administrator added with a one-time invitation code: the sign-in asks
// the code and the password they choose, twice, in place of a password someone gave them. Every other step is the same.
//
// The folder is ~/real-agent unless --folder names another. A folder set up before under another name, such as
// ~/okb, keeps working: run setup again with --folder naming it.
//
// --owner is the firm's owner's setup of Real Agent, and needs --folder: it makes the folder, names the firm
// analyst as its agent and installs its plugin, then sets Real Agent up in one run through Supabase's Management API, as owner-setup.mjs describes,
// and ends with real-agent sync in the folder. With --folder-only, as the install script runs it before the owner has a Supabase
// account, it stops once the folder is made, and the owner then types "Set up Real Agent" in a session on the folder.
// The owner's folder, their setup folder, is ~/real-agent-admin when --folder-only is given no --folder.
//
// The owner has two folders, both signed in as them. The setup folder keeps the business analyst, for setup and
// administration. The work folder has the assistant, for routines and records, as every member of staff has: it is
// ~/real-agent, or ~/real-agent-work when ~/real-agent is the setup folder or another folder. Setup makes it once the
// setup folder is signed in, with --owner and with --agent business-analyst:business-analyst, the website setup's
// sign-in, from the same saved sign-in, with no second password. --work-folder makes it for an owner set up before,
// run with --folder naming the setup folder, or in it. It refuses a folder whose agent is not the business analyst,
// and a work folder already made.
//
// Each step prints what it did, or that it was already done, so running it again is safe. A failed step
// stops the run with Claude Code's or the sign-in's message, and every step before it stays done.
import process from "node:process";
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { accountEmail } from "../mcp/lib/session.mjs";
import { readActor, readActorFile, writeActorFile } from "../mcp/lib/actor-file.mjs";
import { agentSetting, chooseWorkFolder } from "../mcp/lib/session-folder.mjs";
import { nodeMismatch } from "./node-version.mjs";
import { osMismatch } from "./os-version.mjs";
import { ownerSetup } from "./owner-setup.mjs";

const HERE = dirname(fileURLToPath(import.meta.url));
/** The marketplace this command runs from, such as Claude Code's copy of the real-agent marketplace. */
export const MARKETPLACE = resolve(HERE, "../../..");
/** The marketplace's name in Claude Code, which each plugin's id ends with. */
export const MARKETPLACE_NAME = "real-agent";
export const DEFAULT_AGENT = "assistant:assistant";
/** The agent of the owner's folder while OKB is set up. */
export const OWNER_AGENT = "business-analyst:business-analyst";
/** The folder's name in the home folder when --folder is left out. */
export const DEFAULT_FOLDER = "real-agent";
/** The owner's setup folder's name in the home folder, when setup --owner --folder-only is given no --folder. */
export const OWNER_FOLDER = "real-agent-admin";
/** The owner's work folder's name in the home folder when ~/real-agent is taken, as by an owner's setup folder made before.
 * session-folder.mjs's WORK_FOLDERS holds both names, in the order they are tried. */
export const WORK_FOLDER_ELSE = "real-agent-work";
/** What the owner types in a session on their folder to start setup. */
export const OWNER_PHRASE = "Set up Real Agent";

export const SETUP_USAGE = `Usage: node real-agent.mjs setup [--folder <folder>] --email <email> [--url <project URL> --key <publishable key>] [--agent <plugin>:<agent>] [--new-password]
       node real-agent.mjs setup [--folder <folder>] --email <email> --url <project URL> --key <publishable key> --join [--agent <plugin>:<agent>]
       node real-agent.mjs setup --owner --folder <folder>
       node real-agent.mjs setup --owner [--folder <folder>] --folder-only
       node real-agent.mjs setup --work-folder [--folder <setup folder>]

setup sets up a folder for one person in their firm's OKB: the folder, ~/${DEFAULT_FOLDER} unless --folder
names another, where you put files for your agent and your agent keeps its work, the agent the folder works with, ${DEFAULT_AGENT} unless --agent names another, that agent's plugin
from the ${MARKETPLACE_NAME} marketplace, and the person's sign-in as --email. A session opened on the
folder then works as that person. Last, it runs real-agent sync in the folder, which installs the firm's own
release of its plugins from OKB's Plugins scope in place of the public copy. --url and --key give the project's address and publishable key,
from the Supabase dashboard's Connect button; without them the sign-in asks. --new-password replaces
the first password.

--join is for a person their administrator added with a one-time invitation code. The sign-in asks for the code
and a password you choose, twice, and needs --url and --key.

--owner is for the firm's owner. It makes the folder, names the business analyst, ${OWNER_AGENT}, as the
folder's agent, and installs its plugin. Then it sets Real Agent up in one run: it asks for a Supabase access token,
your firm's name, your name, your email and the password you choose, builds your Real Agent knowledge base in your
Supabase project, and makes the settings of Real Agent's connector. Run it again after a stop, and it carries on.
Once you are signed in, it makes your work folder, ~/${DEFAULT_FOLDER}, or ~/${WORK_FOLDER_ELSE} when ~/${DEFAULT_FOLDER} is taken,
with the assistant, ${DEFAULT_AGENT}, signed in as you too: the setup folder is for setup, staff, grants and
approvals, and the work folder for your routines and records. --folder-only stops once the folder is made,
~/${OWNER_FOLDER} unless --folder names another, with no sign-in and no real-agent sync. The owner then types
"${OWNER_PHRASE}" in a session opened on the folder.

--work-folder is for an owner set up before. Run with --folder naming your setup folder, the one your business analyst
works in, or in that folder, it makes your work folder from that folder's own sign-in, with no password. It refuses a
folder whose agent is not the business analyst, and a work folder already made.`;

const VALUED = ["--email", "--folder", "--agent", "--url", "--key"];

/** The command line's options. */
export function parseSetup(argv) {
  const out = { newPassword: false, owner: false, join: false, folderOnly: false, workFolder: false };
  for (let i = 0; i < argv.length; i++) {
    const word = argv[i];
    if (word === "--new-password") out.newPassword = true;
    else if (word === "--owner") out.owner = true;
    else if (word === "--join") out.join = true;
    else if (word === "--folder-only") out.folderOnly = true;
    else if (word === "--work-folder") out.workFolder = true;
    else if (VALUED.includes(word)) {
      if (argv[i + 1] === undefined || argv[i + 1].startsWith("--")) throw new Error(`${word} needs a value.`);
      out[word.slice(2)] = argv[++i];
    } else throw new Error(`${word} is not an option of setup.`);
  }
  if (out.workFolder) {
    const other = ["email", "url", "key", "agent"].filter(name => out[name] !== undefined).map(name => `--${name}`);
    for (const [flag, on] of [["--new-password", out.newPassword], ["--join", out.join], ["--owner", out.owner], ["--folder-only", out.folderOnly]]) if (on) other.push(flag);
    if (other.length) throw new Error(`--work-folder takes only --folder, your setup folder, since it signs in with that folder's own sign-in: leave out ${other.join(", ")}.`);
    return out;
  }
  if (out.folderOnly && !out.owner) throw new Error("--folder-only goes with --owner.");
  if (out.owner) {
    const other = ["email", "url", "key", "agent"].filter(name => out[name] !== undefined).map(name => `--${name}`);
    if (out.newPassword) other.push("--new-password");
    if (out.join) other.push("--join");
    if (other.length) throw new Error(`--owner takes only --folder, since there is no project to sign in to yet: leave out ${other.join(", ")}.`);
    if (!out.folderOnly && out.folder === undefined) throw new Error("--owner needs --folder, the folder setup keeps its files in.");
    out.agent = OWNER_AGENT;
    return out;
  }
  if (!out.email) throw new Error("--email is needed.");
  if (!accountEmail(out.email)) throw new Error(`${out.email} is not an email address.`);
  out.email = accountEmail(out.email);
  if ((out.url === undefined) !== (out.key === undefined)) throw new Error("--url and --key go together.");
  if (out.join && out.url === undefined) throw new Error("--join needs --url and --key, the project's address and publishable key.");
  if (out.join && out.newPassword) throw new Error("--join and --new-password do not go together: with --join you choose your password.");
  out.agent ??= DEFAULT_AGENT;
  return out;
}

/** Each agent in a plugin of the marketplace, as <plugin>:<agent>, from the plugins' agents folders. */
export function marketplaceAgents(marketplace = MARKETPLACE) {
  const listed = JSON.parse(readFileSync(join(marketplace, ".claude-plugin", "marketplace.json"), "utf-8")).plugins ?? [];
  const agents = [];
  for (const plugin of listed) {
    if (typeof plugin.source !== "string") continue;
    const folder = join(marketplace, plugin.source, "agents");
    let files = [];
    try { files = readdirSync(folder).filter(f => f.endsWith(".md")).sort(); } catch { continue; }
    for (const file of files) {
      const text = readFileSync(join(folder, file), "utf-8");
      const name = /^---\r?\n[\s\S]*?^name:\s*(\S+)\s*$/m.exec(text)?.[1] ?? file.slice(0, -3);
      agents.push(`${plugin.name}:${name}`);
    }
  }
  return agents;
}

// On Windows, claude may be a .cmd that only a shell runs, and a shell takes one command line.
const shellWord = word => /[\s"&|<>^]/.test(word) ? `"${word.replaceAll('"', '\\"')}"` : word;
const claude = args => process.platform === "win32"
  ? spawnSync(`claude ${args.map(shellWord).join(" ")}`, { encoding: "utf8", shell: true, stdio: ["ignore", "pipe", "pipe"] })
  : spawnSync("claude", args, { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] });

class StepFailed extends Error {}

/** Runs one claude command, prints its message, and stops the run when it fails. */
function runClaude(args, say) {
  const ran = claude(args);
  const text = `${ran.stdout ?? ""}${ran.stderr ?? ""}`.trim();
  if (ran.error || ran.status !== 0) {
    const why = ran.error?.code === "ENOENT" || process.platform === "win32" && /is not recognized/.test(text)
      ? "The claude command was not found. Install Claude Code's command-line tool, then run setup again."
      : text || `claude ${args.join(" ")} stopped with exit code ${ran.status}.`;
    throw new StepFailed(why);
  }
  // A folder signed in with --folder needs none of the plugin's own settings.
  const shown = text.replace(/^Installing plugin "[^"]+"\.\.\./, "").split(/\r?\n/).filter(line => !/userConfig options? not yet set/.test(line)).join("\n");
  if (shown) say(shown);
  return ran.stdout ?? "";
}

/** The JSON a claude list command prints, or [] when it prints none. */
function claudeList(args) {
  const ran = claude([...args, "--json"]);
  if (ran.error || ran.status !== 0) return [];
  try { return JSON.parse(ran.stdout); } catch { return []; }
}

function makeFolder(folder, say) {
  if (existsSync(folder)) { say(`${folder} is already there.`); return; }
  mkdirSync(folder, { recursive: true });
  say(`Made ${folder}.`);
}

/** Writes the folder's .claude/settings.json with the agent, keeping every other setting in it. */
function writeAgentSetting(folder, agent, say) {
  const file = join(folder, ".claude", "settings.json");
  let settings = {};
  if (existsSync(file)) {
    try { settings = JSON.parse(readFileSync(file, "utf-8")); }
    catch { throw new StepFailed(`${file} is not JSON. Correct it or delete it, and run setup again.`); }
    if (!settings || typeof settings !== "object" || Array.isArray(settings)) throw new StepFailed(`${file} is not a settings file. Correct it or delete it, and run setup again.`);
    if (settings.agent === agent) { say(`${file} already names the ${agent} agent.`); return; }
  }
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(file, `${JSON.stringify({ ...settings, agent }, null, 2)}\n`);
  say(`${file} names the ${agent} agent.`);
}

/** True when a saved sign-in for the email on the project is on this computer. */
const signedIn = (home, ref, email) => existsSync(join(home, ".config", "supabase-auth", ref, `${email}.json`));

function runSignIn(signInPath, args, say) {
  say("Signing in. Type each password into the sign-in's own prompt.");
  const ran = spawnSync(process.execPath, [signInPath, ...args], { stdio: "inherit" });
  if (ran.status !== 0) throw new StepFailed(`The sign-in stopped${ran.status === null ? "" : ` with exit code ${ran.status}`}. Run setup again to sign in.`);
}

function runSync(syncArgs, folder, say) {
  say("Installing your firm's own release of its plugins, with real-agent sync.");
  const ran = spawnSync(process.execPath, syncArgs, { stdio: "inherit", cwd: folder });
  if (ran.status !== 0) throw new StepFailed(`real-agent sync stopped${ran.status === null ? "" : ` with exit code ${ran.status}`}. In ${folder}, run real-agent sync again.`);
}

/** Installs the plugin from the marketplace, unless Claude Code lists it installed. */
function installPlugin(plugin, say) {
  if (claudeList(["plugin", "list"]).some(p => p.id === `${plugin}@${MARKETPLACE_NAME}`)) { say(`The ${plugin} plugin is already installed.`); return; }
  say(`Installing ${plugin}@${MARKETPLACE_NAME}.`);
  runClaude(["plugin", "install", `${plugin}@${MARKETPLACE_NAME}`], say);
}

/**
 * Makes the owner's work folder from their setup folder's own sign-in: the folder, its agent setting naming the assistant,
 * the assistant's plugin, and its actor file naming the same project and email, so a session on it works as the same
 * person with no second password. The saved sign-in is one per project and email on this computer, so both folders use
 * it. With refuseIfThere, a work folder already made is a refusal, as setup --work-folder gives; otherwise it is said
 * and left as it is, so setup run again changes nothing. Returns the work folder.
 */
export function makeWorkFolder(setupFolder, { home = homedir(), say, refuseIfThere = false }) {
  const actor = readActorFile(setupFolder);
  if (!actor) throw new StepFailed(`${setupFolder} is not signed in yet, so it has no sign-in to give your work folder. Finish setup there first.`);
  if (!actor.ok) throw new StepFailed(actor.problem);
  const { project_ref: ref, auth_email: email } = actor.value;
  if (!signedIn(home, ref, email)) throw new StepFailed(`${email} is not signed in to project ${ref} on this computer. Sign ${setupFolder} in again, then run this again.`);
  const chosen = chooseWorkFolder(setupFolder, ref, email, home);
  if (!chosen) throw new StepFailed(`${join(home, DEFAULT_FOLDER)} and ${join(home, WORK_FOLDER_ELSE)} are both other folders, so your work folder has no place. Move one of them, and run this again.`);
  if (chosen.there) {
    if (refuseIfThere) throw new StepFailed(`Your work folder is already there: ${chosen.folder}. Start a new Code session on it for your routines and records.`);
    say(`${chosen.folder} is already your work folder.`);
    installPlugin(DEFAULT_AGENT.split(":")[0], say);
  } else {
    // Signed in before the plugin is installed, so a failed install leaves the work folder made, and a run again finds it.
    makeFolder(chosen.folder, say);
    writeAgentSetting(chosen.folder, DEFAULT_AGENT, say);
    try { writeActorFile(chosen.folder, { projectRef: ref, email }); }
    catch (err) { throw new StepFailed(`${chosen.folder} could not be signed in: ${err?.message ?? err}`); }
    say(`${chosen.folder} is signed in as ${email}, with the same sign-in as ${setupFolder}.`);
    installPlugin(DEFAULT_AGENT.split(":")[0], say);
  }
  say(`Your setup folder, ${setupFolder}, keeps the business analyst, for setup, staff, grants and approvals. Your work folder, ${chosen.folder}, has the assistant, for your routines and records.`);
  return chosen.folder;
}

/**
 * Runs setup. `signInArgs` builds real-agent.mjs sign-in's arguments, and `signInPath` names the sign-in to run.
 * `syncArgs` is the node command line of real-agent sync, run in the folder once the folder is signed in.
 * Returns 0 when every step is done, 1 when a step failed, and 2 for a wrong command line. With --owner, and without
 * --folder-only, it returns a promise of owner-setup.mjs's exit code, which may also be 3, run again later.
 */
export function setup(argv, { home = homedir(), signInArgs, signInPath, syncArgs = [resolve(HERE, "real-agent.mjs"), "sync"], marketplace = MARKETPLACE, say = line => process.stdout.write(`${line}\n`), fail = line => process.stderr.write(`${line}\n`) } = {}) {
  let o;
  try { o = parseSetup(argv); }
  catch (err) { fail(`${err.message}\n${SETUP_USAGE}`); return 2; }
  const mismatch = nodeMismatch() ?? osMismatch(process.platform, undefined, { owner: o.owner });
  if (mismatch) { fail(mismatch); return 1; }
  try {
    if (o.workFolder) {
      const folder = resolve(o.folder ?? process.cwd());
      const agent = agentSetting(folder);
      if (agent !== OWNER_AGENT) throw new StepFailed(`${folder} is not a setup folder: its agent is ${agent ?? "not named"}, not the business analyst, ${OWNER_AGENT}. Run this with --folder naming the folder your business analyst works in.`);
      const work = makeWorkFolder(folder, { home, say, refuseIfThere: true });
      say(`Done. Start a new Code session on ${work} for your routines and records.`);
      return 0;
    }
    const agents = marketplaceAgents(marketplace);
    if (!agents.includes(o.agent)) throw new StepFailed(`${o.agent} is not an agent in the ${MARKETPLACE_NAME} marketplace. Its agents are: ${agents.join(", ")}.`);
    const folder = resolve(o.folder ?? join(home, o.owner ? OWNER_FOLDER : DEFAULT_FOLDER));
    makeFolder(folder, say);
    writeAgentSetting(folder, o.agent, say);
    installPlugin(o.agent.split(":")[0], say);
    if (o.owner) {
      if (!o.folderOnly) {
        // Setup ends in the folder with real-agent sync, which installs the firm's own release of its plugins, and then
        // makes the owner's work folder, with the assistant, from the same sign-in.
        const endFolder = f => { runSync(syncArgs, f, say); makeWorkFolder(f, { home, say }); };
        return ownerSetup(["--folder", folder], { say, endFolder });
      }
      say(`Done. Start a new Code session on ${folder}, and type: ${OWNER_PHRASE}`);
      return 0;
    }
    const actor = readActor(folder);
    // --new-password always runs the sign-in, so a reset first password is replaced.
    if (!o.newPassword && actor?.ok && actor.value.auth_email === o.email && signedIn(home, actor.value.project_ref, o.email)) {
      say(`${folder} is already signed in as ${o.email}.`);
    } else {
      const where = o.url === undefined ? [] : ["--url", o.url, "--key", o.key];
      runSignIn(signInPath, signInArgs([...(o.newPassword ? ["--new-password"] : []), ...(o.join ? ["--join"] : []), ...where, "--folder", folder, "--email", o.email], o.email).slice(1), say);
    }
    runSync(syncArgs, folder, say);
    // A folder for the business analyst, as the website setup's sign-in makes the owner's, gets the work folder beside it.
    if (o.agent === OWNER_AGENT) makeWorkFolder(folder, { home, say });
    say(`Done. Start a new Code session on ${folder}, and type: who am I?`);
    return 0;
  } catch (err) {
    if (!(err instanceof StepFailed)) throw err;
    fail(err.message);
    return 1;
  }
}
