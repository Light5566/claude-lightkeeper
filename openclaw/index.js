// Lightkeeper's OpenClaw adapter. OpenClaw loads it when this repo is installed as a plugin
// (openclaw.plugin.json, package.json). It holds no vault logic: it runs the hook scripts Claude Code
// runs, lib/hooks/run.py with JSON on stdin, and puts their answers where OpenClaw's model reads them.
//
//   before_prompt_build     the primer, in the system prompt, when the agent's workspace is a covered
//                           checkout; the prompt hints, before the message that triggered them; and the
//                           Stop reminder, one turn late (see below)
//   tool-result middleware  the note that owns a file, after the result of a read, write, edit or patch
//   after_compaction        the short reminder, and every note may be named again
//
// An OpenClaw agent lives in its own workspace, so the code is often somewhere else. The vault is looked
// up from the file the agent touched; the first file in a covered checkout brings that map's primer.
//
// The Stop reminder goes out with the session's next message. before_agent_finalize can ask for one more
// pass, but OpenClaw ignores that once a run has had side effects, and an edit is one.
//
// Nothing here blocks or changes a tool call or an answer, and no handler throws: OpenClaw replaces the
// tool's output with an error when a middleware does.
import { execFile } from 'node:child_process'
import { existsSync } from 'node:fs'
import { homedir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

// The plugin's folder. register() sets it to the installed one: OpenClaw runs this file from a temporary
// copy that moves with every reload, and the commands the hook scripts print have to keep working.
let home = join(dirname(fileURLToPath(import.meta.url)), '..')
const EDITS = ['write', 'edit', 'apply_patch']
const PATCH_PATH = /^\*\*\* (?:Add File|Update File|Delete File|Move to): (.+?)\s*$/gm
const MAX_FILES = 6

// Per session id: dir (the agent's workspace), root (the covered checkout it last worked in), primers
// (folder -> its primer, '' when no vault covers it), edited (checkouts with edits not yet followed up),
// waiting (texts the model has not been given yet), run and turn (the last run and what it was told).
const sessions = new Map()

function session(id) {
  if (!sessions.has(id)) sessions.set(id, { primers: new Map(), edited: new Set(), waiting: [] })
  return sessions.get(id)
}

/** What one hook script tells the agent, or '' when it has nothing to say or could not run. */
function hook(name, dir, payload) {
  return new Promise((done) => {
    const env = { ...process.env, CLAUDE_PROJECT_DIR: dir, LIGHTKEEPER_QUIET: '1' }
    const script = join(home, 'lib', 'hooks', 'run.py')
    const child = execFile('python3', [script, name], { env, timeout: 10_000 }, (_error, out) => {
      try {
        done(JSON.parse(out).hookSpecificOutput.additionalContext.replaceAll('/lightkeeper:', '/lightkeeper '))
      } catch {
        done('')
      }
    })
    child.stdin.on('error', () => {})
    child.stdin.end(JSON.stringify({ cwd: dir, ...payload }))
  })
}

/** Keeps the promise, so two calls at once ask the script only once. */
function primer(s, id, dir) {
  if (!s.primers.has(dir)) s.primers.set(dir, hook('session_start', dir, { session_id: id, source: 'startup' }))
  return s.primers.get(dir)
}

/** The git checkout a folder is in, or null. */
function checkout(dir) {
  while (!existsSync(join(dir, '.git'))) {
    if (dir === dirname(dir)) return null
    dir = dirname(dir)
  }
  return dir
}

function filesOf({ toolName, args }) {
  if (toolName === 'apply_patch') return [...args.input.matchAll(PATCH_PATH)].slice(0, MAX_FILES).map((m) => m[1])
  return ['read', 'write', 'edit'].includes(toolName) ? [args.path] : []
}

/** The pointers one tool call earns, after the primer when it is the first file of a covered checkout. */
async function pointers(event, s, id) {
  const said = []
  for (const name of event.isError ? [] : filesOf(event)) {
    const file = resolve(event.cwd ?? s.dir ?? '/', name.replace(/^~(?=\/)/, homedir()))
    const top = checkout(dirname(file))
    if (!top) continue
    // A note is looked up from the code it describes: file_guard records the branch that code was on.
    const isNote = existsSync(join(top, '_meta', 'vault.json'))
    const root = isNote ? s.root : s.dir && checkout(s.dir) === top ? s.dir : top
    if (!root) continue
    const first = !s.primers.has(root)
    const text = await primer(s, id, root)
    if (!text) continue
    if (first) said.push(text)
    s.root = root
    if (!isNote && EDITS.includes(event.toolName)) s.edited.add(root)
    said.push(await hook('file_guard', root, { session_id: id, tool_name: event.toolName, tool_input: { file_path: file } }))
  }
  return said.filter(Boolean)
}

async function onToolResult(event, ctx) {
  if (!ctx.sessionId) return
  const s = session(ctx.sessionId)
  const said = await pointers(event, s, ctx.sessionId)
  // In Code Mode the model calls tools from a script, which gets their structured result and drops any
  // added text. These nested calls have ids of their own; the script's own result carries the text.
  if (event.toolCallId.startsWith('tool_call:')) {
    s.waiting.push(...said)
    return
  }
  const all = [...s.waiting.splice(0), ...said]
  if (!all.length) return
  return { result: { ...event.result, content: [...event.result.content, { type: 'text', text: all.join('\n\n') }] } }
}

async function onPrompt(event, ctx) {
  const id = ctx.sessionId
  if (!id || !ctx.workspaceDir || ctx.sandboxed) return // a sandbox can't reach the vault or this plugin
  const s = session(id)
  s.dir = ctx.workspaceDir
  const sameRun = ctx.runId && ctx.runId === s.run
  // "No vault here" holds for one message. `init` may have made one since, and the scripts are gone for a
  // second at every Gateway start, when OpenClaw updates its plugins.
  if (!sameRun) for (const [dir, text] of s.primers) if (!(await text)) s.primers.delete(dir)
  const system = await primer(s, id, s.dir)
  if (system) s.root ??= s.dir
  if (ctx.trigger === 'memory') return { appendSystemContext: system } // OpenClaw saving its memory, not a turn
  if (!sameRun) {
    // Once per run: a retry rebuilds the prompt and must say the same thing again.
    s.run = ctx.runId
    const said = s.waiting.splice(0)
    for (const root of s.edited) said.push(await hook('stop_reminder', root, { session_id: id }))
    s.edited.clear()
    const prompt = event.currentUserMessage ?? event.prompt
    if (s.root) said.push(await hook('prompt_hint', s.root, { session_id: id, prompt }))
    s.turn = said.filter(Boolean).join('\n\n')
  }
  return { appendSystemContext: system, prependContext: s.turn }
}

async function onCompaction(event, ctx) {
  const s = sessions.get(ctx.sessionId)
  if (!s || event.compactedCount === 0) return
  for (const [dir, text] of s.primers) {
    if (await text) s.waiting.push(await hook('session_start', dir, { session_id: ctx.sessionId, source: 'compact' }))
  }
}

const quiet = (handler) => async (event, ctx) => {
  try {
    return await handler(event, ctx)
  } catch {
    return undefined
  }
}

export default {
  id: 'lightkeeper',
  name: 'Lightkeeper',
  description: 'A map of your codebase that your coding agent reads before it edits and keeps up to date.',
  register(api) {
    home = api.rootDir ?? home
    api.on('before_prompt_build', quiet(onPrompt))
    api.registerAgentToolResultMiddleware(quiet(onToolResult))
    api.on('after_compaction', quiet(onCompaction))
    api.on('session_end', (event) => void sessions.delete(event.sessionId))
  },
}
