#!/usr/bin/env bash
# Self-test for Lightkeeper: scaffolds a throwaway vault against a throwaway
# git repo, runs every hook with synthetic payloads and checks the CLIs.
# Needs only python3 and git, and node for the OpenClaw adapter. Run: bash check.sh
set -u
here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
export CLAUDE_VAULTS_REGISTRY="$tmp/registry"
export TMPDIR="$tmp"
export VAULT_WINDOW_HOURS=6
unset VAULT_ROOT HERMES_HOME OPENCLAW_STATE_DIR CLAUDE_VAULT_PLUGIN
fail=0
ok()   { echo "ok   $1"; }
bad()  { echo "FAIL $1: ${2:0:160}"; fail=1; }
expect_in() { if grep -q "$2" <<<"$3"; then ok "$1"; else bad "$1" "$3"; fi; }
expect_silent() { if [ -z "$3" ]; then ok "$1"; else bad "$1" "$3"; fi; }

# --- a fake project (Laravel-shaped so the preset path is exercised)
repo="$tmp/repo"; mkdir -p "$repo/app/Services" "$repo/routes"
git init -q -b main "$repo"; git -C "$repo" config user.email t@example.com; git -C "$repo" config user.name t
git -C "$repo" remote add origin git@github.com:acme/shop.git
touch "$repo/artisan"; echo "<?php class PaymentService {}" > "$repo/app/Services/PaymentService.php"
echo "<?php" > "$repo/routes/web.php"; echo "# shop" > "$repo/CHANGELOG.md"
git -C "$repo" add -A; git -C "$repo" commit -q -m "init"
other="$tmp/other"; git init -q -b main "$other"; git -C "$other" remote add origin https://github.com/acme/other.git

# --- init
out=$(python3 "$here/lib/init.py" "$tmp/vault" --name Shop --repo "$repo" --no-git 2>&1)
expect_in "init creates the vault" "created" "$out"
[ -f "$tmp/vault/_meta/vault.json" ] && ok "vault.json written" || bad "vault.json written" "$out"
grep -q '"remote": "github.com/acme/shop"' "$tmp/vault/_meta/vault.json" && ok "remote normalized" || bad "remote normalized" "$(cat "$tmp/vault/_meta/vault.json")"
grep -q '"watched"' "$tmp/vault/_meta/vault.json" && ok "watched detected" || bad "watched detected" ""
grep -q "$tmp/vault" "$CLAUDE_VAULTS_REGISTRY" && ok "registered" || bad "registered" "$(cat "$CLAUDE_VAULTS_REGISTRY")"

# --- --git-hook leaves a foreign hook alone, even one that mentions claude-vault
printf '#!/bin/sh\n# someone else: ~/claude-vault-private/gate.sh\n' > "$repo/.git/hooks/pre-push"
out=$(python3 "$here/lib/init.py" --adopt "$tmp/vault" --name Shop --repo "$repo" --git-hook 2>&1)
grep -q "someone else" "$repo/.git/hooks/pre-push" && ok "foreign pre-push hook kept" || bad "foreign pre-push hook kept" "$out"
grep -q "claude-vault git hook body" "$repo/.git/hooks/post-merge" && ok "post-merge hook installed" || bad "post-merge hook installed" "$out"
rm -f "$repo/.git/hooks/pre-push" "$repo/.git/hooks/post-merge"

# --- one real module note + one stub
cat > "$tmp/vault/2 Modules/Payment.md" <<'MD'
---
type: module
aliases: [Checkout Payment]
status: shipped
depth: full
repo: repo
domain: Billing
updated: 2026-01-01
flags: [FEATURE_X_ENABLED]
tags: [module]
---

# Payment

## What it is

Takes the money for an order.

## Where it lives

| Surface | Path |
|---|---|
| Service | `app/Services/PaymentService.php` |
| Routes | `routes/web.php` |

## How it works

Calls the gateway.

## Connects to

- [[Order]] — a paid order moves to fulfilment

## Gotchas

- The gateway times out after 30 s.
MD
cat > "$tmp/vault/2 Modules/Order.md" <<'MD'
---
type: module
status: shipped
depth: stub
repo: repo
domain: Billing
updated: 2026-01-01
tags: [module]
---

# Order

## What it is

An order.

## Where it lives

| Surface | Path |
|---|---|
| Routes | `routes/orders.php` |

## Connects to

- [[Payment]] — paid through it
MD

# --- CLIs against the vault
out=$(python3 "$here/lib/check.py" --vault "$tmp/vault" --write 2>&1); rc=$?
[ $rc -eq 0 ] && ok "check --write exits 0" || bad "check --write exits 0" "$out"
[ -f "$tmp/vault/_meta/index.json" ] && ok "index written" || bad "index written" ""
out=$(cd "$repo" && python3 "$here/lib/find.py" --paths app/Services/PaymentService.php 2>&1)
expect_in "find --paths from the checkout resolves the vault via registry" "Payment" "$out"
out=$(cd "$repo" && python3 "$here/lib/find.py" gateway 2>&1)
expect_in "find content match offers an alias" "aliases: \[gateway\]" "$out"
out=$(cd "$tmp" && python3 "$here/lib/find.py" anything 2>&1); rc=$?
[ $rc -ne 0 ] && expect_in "find outside any vault explains" "no vault covers" "$out" || bad "find outside any vault explains" "$out"
echo "x@acme-corp.com" >> "$tmp/vault/2 Modules/Order.md"
out=$(python3 "$here/lib/check.py" --vault "$tmp/vault" 2>&1); rc=$?
[ $rc -eq 0 ] && expect_in "secrets rule warns on an email" "email address" "$out" || bad "secrets rule warns on an email" "$out"
python3 "$here/lib/check.py" --vault "$tmp/vault" --strict >/dev/null 2>&1 && bad "secrets rule fails under --strict" "" || ok "secrets rule fails under --strict"
sed -i.bak '/x@acme-corp.com/d' "$tmp/vault/2 Modules/Order.md"; rm -f "$tmp/vault/2 Modules/Order.md.bak"
python3 "$here/lib/check.py" --vault "$tmp/vault" --write >/dev/null 2>&1

# --- attention signals (Payment: stale + churn -> re-verify; Order: routes/orders.php -> path rot)
for i in 1 2 3 4 5; do echo "// c$i" >> "$repo/app/Services/PaymentService.php"; git -C "$repo" commit -q -am "change $i"; done
sed -i.bak 's/^updated: 2026-01-01/updated: 2025-01-01/' "$tmp/vault/2 Modules/Payment.md"; rm -f "$tmp/vault/2 Modules/Payment.md.bak"
out=$(python3 "$here/lib/check.py" --vault "$tmp/vault" --write 2>&1)
att=$(cat "$tmp/vault/_meta/Attention.md")
expect_in "re-verify signal (stale while code moved)" "re-verify.*Payment" "$att"
expect_in "path rot signal (claimed path missing)" "path rot.*Order" "$att"
expect_in "status.json carries the count" '"count": 2' "$(cat "$tmp/vault/_meta/status.json")"
expect_in "vault status prints attention" "attention: 2" "$(python3 "$here/lib/status.py" --vault "$tmp/vault" 2>&1)"
[ -f "$tmp/vault/_meta/Vault Changelog.md" ] && ok "Vault Changelog written" || bad "Vault Changelog written" ""
[ -f "$tmp/vault/World.canvas" ] && python3 -c "import json,sys; json.load(open(sys.argv[1]))" "$tmp/vault/World.canvas" && ok "World.canvas is valid JSON" || bad "World.canvas is valid JSON" ""

# --- a glossary term: no orphan or schema warning, and the prompt hint gives its meaning
[ -d "$tmp/vault/9 Glossary" ] && ok "init creates 9 Glossary" || bad "init creates 9 Glossary" "$(ls "$tmp/vault")"
cat > "$tmp/vault/9 Glossary/Settlement.md" <<'MD'
---
type: term
aliases: [settled]
updated: 2026-01-01
tags: [term]
---

# Settlement

## What it is

The moment the gateway confirms the money moved, not the moment the customer pays.

## Where it shows up

- [[Payment]] — an order counts as paid only after settlement
- [[Order]] — here it means the order is closed, not that money moved

## Not to be confused with

- The customer paying: that is authorisation.
MD
out=$(python3 "$here/lib/check.py" --vault "$tmp/vault" 2>&1 | sed -E -n '/^(ORPHANS|OFF-SCHEMA)/,/^$/p')
grep -q "Settlement" <<<"$out" && bad "a term note raises no orphan or schema warning" "$out" || ok "a term note raises no orphan or schema warning"

# --- hooks (run.py with synthetic payloads, project = the fake checkout)
# hook <name> key=value ...   builds the JSON payload in python (no nested shell quoting);
# file_path=... becomes tool_input; HOOK_PROJECT overrides the project dir.
hook() {
  local name="$1"; shift
  python3 -c '
import json, sys
d = {}
for a in sys.argv[1:]:
    k, _, v = a.partition("="); d[k] = v
if "file_path" in d:
    d["tool_name"] = d.pop("tool", "Edit"); d["tool_input"] = {"file_path": d.pop("file_path")}
print(json.dumps(d))' "$@" | CLAUDE_PROJECT_DIR="${HOOK_PROJECT:-$repo}" python3 "$here/lib/hooks/run.py" "$name" 2>&1
}
sid="sess-$RANDOM"
expect_in "primer on startup" "retrieval layer" "$(hook session_start source=startup cwd=$repo session_id=$sid)"
expect_silent "silent on resume" "" "$(hook session_start source=resume cwd=$repo session_id=$sid)"
expect_in "post-compaction reminder" "compacted" "$(hook session_start source=compact cwd=$repo session_id=$sid)"
expect_in "prompt hint matches a note name" "Payment" "$(hook prompt_hint "prompt=please fix the payment flow timeout" cwd=$repo session_id=$sid)"
expect_silent "same note not hinted twice" "" "$(hook prompt_hint "prompt=payment again please" cwd=$repo session_id=$sid)"
expect_in "after a compaction the notes in play are named" "Notes in play before the compaction.*Payment" "$(hook session_start source=compact cwd=$repo session_id=$sid)"
expect_in "after a compaction the hint names the note again" "Payment" "$(hook prompt_hint "prompt=payment again please" cwd=$repo session_id=$sid)"
out=$(hook prompt_hint "prompt=why is this order not settled yet" cwd=$repo session_id=$sid-g)
expect_in "prompt hint defines a glossary term" "Settlement: The moment the gateway confirms the money moved" "$out"
expect_in "the term gives its meaning per note" "in Payment: an order counts as paid only after settlement" "$out"
expect_in "the term says what it is not" "not: The customer paying: that is authorisation." "$out"
python3 -c 'import sys; o = sys.argv[1]; sys.exit(0 if -1 < o.find("in Order:") < o.find("in Payment:") else 1)' "$out" && ok "the note in play comes first for a term" || bad "the note in play comes first for a term" "$out"
expect_in "decision nudge" "6 Decisions" "$(hook prompt_hint "prompt=the client said refunds go through support from now on" cwd=$repo session_id=$sid-d)"
expect_in "pre-edit pointer on an owned file" "documented by vault note" "$(hook file_guard file_path=$repo/app/Services/PaymentService.php cwd=$repo session_id=$sid-f)"
expect_in "stub wording on a stub's file" "still a stub" "$(hook file_guard file_path=$repo/routes/orders.php cwd=$repo session_id=$sid-f)"
expect_silent "no pointer for an unowned file" "" "$(hook file_guard file_path=$repo/README.md cwd=$repo session_id=$sid-f)"
out=$(hook file_guard tool=Read file_path=$repo/app/Services/PaymentService.php cwd=$repo session_id=$sid-r)
expect_in "read pointer on an owned file" "documented by vault note" "$out"
expect_in "read pointer carries the definition-of-done line" "If you change this file" "$out"
expect_silent "no second pointer when the file read is then edited" "" "$(hook file_guard file_path=$repo/app/Services/PaymentService.php cwd=$repo session_id=$sid-r)"

# --- a repo note that mentions a file doesn't take the pointer from the module that owns it
rn=$(ls "$tmp/vault/8 Repos/"*.md | head -1); cp "$rn" "$tmp/rn.bak"
printf '\nThe payment code is `app/Services/PaymentService.php`.\n' >> "$rn"
out=$(hook file_guard file_path=$repo/app/Services/PaymentService.php cwd=$repo session_id=$sid-rp)
expect_in "the module note still gets the pointer" 'vault note \\"Payment\\"' "$out"
grep -q "8 Repos" <<<"$out" && bad "the repo note is not named as the owner" "$out" || ok "the repo note is not named as the owner"
cp "$tmp/rn.bak" "$rn"

# --- branch-tied notes: a note edited on a branch is flagged in a checkout without that branch
git -C "$repo" switch -q -c feature; git -C "$repo" commit -q --allow-empty -m "feature work"
hook file_guard "file_path=$tmp/vault/2 Modules/Payment.md" cwd=$repo session_id=$sid-b >/dev/null; touch "$tmp/vault/2 Modules/Payment.md"
grep -q '"branch": "feature"' "$CLAUDE_VAULTS_REGISTRY-branches.json" && ok "editing a note records the branch" || bad "editing a note records the branch" "$(cat "$CLAUDE_VAULTS_REGISTRY-branches.json" 2>&1)"
out=$(hook file_guard file_path=$repo/app/Services/PaymentService.php cwd=$repo session_id=$sid-b1)
grep -q "last updated on" <<<"$out" && bad "no branch warning on the branch itself" "$out" || ok "no branch warning on the branch itself"
git -C "$repo" switch -q main
expect_in "pointer warns when the note's branch isn't in this checkout" 'last updated on `feature`' "$(hook file_guard file_path=$repo/app/Services/PaymentService.php cwd=$repo session_id=$sid-b2)"
expect_in "vault status lists the branch note" "branch notes: 1 .*Payment (feature)" "$(cd "$repo" && python3 "$here/lib/status.py" --vault "$tmp/vault" 2>&1)"
touch -t 202001010000 "$tmp/vault/2 Modules/Payment.md"
out=$(hook file_guard file_path=$repo/app/Services/PaymentService.php cwd=$repo session_id=$sid-b3)
grep -q "last updated on" <<<"$out" && bad "a note changed since the record is not judged" "$out" || ok "a note changed since the record is not judged"
touch "$tmp/vault/2 Modules/Payment.md"; git -C "$repo" merge -q --ff-only feature
out=$(hook file_guard file_path=$repo/app/Services/PaymentService.php cwd=$repo session_id=$sid-b4)
grep -q "last updated on" <<<"$out" && bad "no branch warning once the branch is merged" "$out" || ok "no branch warning once the branch is merged"
git -C "$repo" reset -q --hard HEAD~1; git -C "$repo" branch -q -D feature; rm -f "$CLAUDE_VAULTS_REGISTRY-branches.json"
echo "// change" >> "$repo/app/Services/PaymentService.php"
git -C "$tmp/vault" init -q 2>/dev/null; git -C "$tmp/vault" config user.email t@example.com; git -C "$tmp/vault" config user.name t
git -C "$tmp/vault" add -A >/dev/null; GIT_COMMITTER_DATE="2020-01-01T00:00:00" git -C "$tmp/vault" commit -q -m "seed" --date="2020-01-01T00:00:00" >/dev/null 2>&1 || true
expect_in "stop reminder names the note" "Affected notes: Payment" "$(hook stop_reminder cwd=$repo session_id=$sid-s)"
echo '{"accentColor": "#123456"}' > "$tmp/vault/.obsidian/appearance.json"; git -C "$tmp/vault" commit -qam "obsidian config" >/dev/null 2>&1
expect_in "an Obsidian-settings commit does not count as the vault moving" "Affected notes: Payment" "$(hook stop_reminder cwd=$repo session_id=$sid-s3)"
# --- Hermes adapter: the root __init__.py driven by a fake plugin context, no Hermes installed.
# It shares the hooks' per-session state, so the prompt test uses Payment and the edit tests use Order.
out=$(cd "$repo" && python3 - "$here" "$repo" <<'PY'
import importlib.util, json, os, sys
root, repo = sys.argv[1], sys.argv[2]
spec = importlib.util.spec_from_file_location("lk_hermes", os.path.join(root, "__init__.py"))
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)

class Ctx:  # the slice of Hermes's PluginContext the adapter touches
    def __init__(s): s.hooks, s.skills, s.desc = {}, {}, {}
    def register_hook(s, name, fn): s.hooks[name] = fn
    def register_skill(s, name, path, description=""): s.skills[name] = path; s.desc[name] = description
ctx = Ctx(); m.register(ctx); h = ctx.hooks
sid = "hermes-%d" % os.getpid()
def check(name, cond): print(("ok   " if cond else "FAIL ") + "hermes: " + name)
def llm(msg, first=False, s=sid):
    return h["pre_llm_call"](session_id=s, user_message=msg, conversation_history=[], is_first_turn=first, model="m", platform="cli")
def edit(tool, res, path, s=sid):
    return h["transform_tool_result"](tool_name=tool, args={"path": path}, result=res, task_id="t1", session_id=s)

r = llm("hi", first=True)
check("first-turn primer", bool(r) and "retrieval layer" in r["context"])
check("primer names the skills", bool(r) and "lightkeeper:knowledge-vault" in r["context"] and "lightkeeper:seed" in r["context"])
check("primer not repeated on the next model call", llm("hi", first=True) is None)
r = llm("please fix the payment flow timeout")
check("prompt hint names the note", bool(r) and "Payment" in r["context"])
check("same message, next model call: silent", llm("please fix the payment flow timeout") is None)
r = edit("write_file", json.dumps({"success": True}), "routes/orders.php")
check("relative path resolves against the session cwd", bool(r) and json.loads(r).get("success") is True and "still a stub" in json.loads(r)["lightkeeper"])
ok_res = json.dumps({"success": True, "resolved_path": repo + "/routes/orders.php", "files_modified": [repo + "/routes/orders.php"]})
check("patch on the same file: no second pointer", edit("patch", ok_res, "routes/orders.php") is None)
check("error result untouched", edit("write_file", '{"error": "no such file"}', "x.php") is None)
check("other tools untouched", h["transform_tool_result"](tool_name="terminal", args={"command": "ls"}, result="ok", task_id="t1") is None)
r = edit("write_file", json.dumps({"success": True, "resolved_path": repo + "/app/Services/PaymentService.php"}), "ignored.php", s=sid + "-2")
check("resolved_path wins and the session_id kwarg is used", bool(r) and "documented by vault note" in r)
# What Hermes reads back (agent/tool_result_classification.py, agent/tool_dispatch_helpers.py): a write_file landed
# when "bytes_written" is present, a patch when success is true; the edited paths are files_modified, else resolved_path.
p = repo + "/routes/orders.php"
for tool, res in (("write_file", {"success": True, "path": "routes/orders.php", "bytes_written": 31, "resolved_path": p, "files_modified": [p]}),
                  ("patch", {"success": True, "diff": "@@ -1 +1 @@\n-a\n+b\n", "resolved_path": p, "files_modified": [p], "lint": {"status": "ok", "output": ""}})):
    t = json.loads(edit(tool, json.dumps(res), "routes/orders.php", s=sid + "-" + tool) or "null")
    check(tool + " result keeps every field Hermes reads, plus lightkeeper", isinstance(t, dict) and {k: t.get(k) for k in res} == res and set(t) == set(res) | {"lightkeeper"})
r = h["pre_verify"](session_id=sid, platform="cli", model="m", coding=True, attempt=0, final_response="done", changed_paths=["app/Services/PaymentService.php"])
check("verify nudge names the note", bool(r) and r.get("action") == "continue" and "Affected notes: Payment" in r["message"] and "Act on this now" in r["message"])
check("no nudge on a retry", h["pre_verify"](session_id=sid, platform="cli", model="m", coding=True, attempt=1, final_response="done", changed_paths=["x"]) is None)
r = h["on_session_finalize"](session_id=sid, platform="cli")
check("session-end notice", bool(r) and "Knowledge vault not updated" in r["message"])
check("eight skills registered", set(ctx.skills) == {"knowledge-vault", "vault-sync", "vault-tidy", "init", "seed", "tidy", "trace", "release"})
check("every skill path exists with a description", all(os.path.isfile(p) and ctx.desc[n] for n, p in ctx.skills.items()))
gen = {c: open(ctx.skills[c]).read() for c in ("init", "seed", "tidy", "trace", "release")}
check("generated skills carry no Claude Code placeholders", not any("$ARGUMENTS" in t or "CLAUDE_PLUGIN_ROOT" in t for t in gen.values()))
check("generated init skill bakes the absolute plugin root", os.path.join(os.path.realpath(root), "lib", "init.py") in gen["init"])
PY
) || fail=1
echo "$out"; grep -q "^FAIL" <<<"$out" && fail=1

# Hermes scans every file of the clone at install and blocks it on a line like these (tools/skills_guard.py).
out=$(git -C "$here" grep -InE --untracked '[.][.]/[.][.]/[.][.]|child_process[.](exec|spawn|fork)|os[.]system|__impor[t]__|~/[.]ssh')
expect_silent "no line that would block a Hermes install" "" "$out"

# --- Codex adapter: codex/adapter.py driven with Codex-shaped payloads (the schemas are in openai/codex,
# codex-rs/hooks/schema/generated). Fresh session ids, so the shared per-session state starts empty.
out=$(cd "$repo" && python3 - "$here" "$repo" <<'PY'
import json, os, subprocess, sys
root, repo = sys.argv[1], sys.argv[2]
adapter = os.path.join(root, "codex", "adapter.py")
sid = "codex-%d" % os.getpid()
def check(name, cond): print(("ok   " if cond else "FAIL ") + "codex: " + name)
def run(hook, **payload):
    base = {"session_id": sid, "cwd": repo, "model": "m", "permission_mode": "default",
            "transcript_path": None, "turn_id": "t1"}
    base.update(payload)
    r = subprocess.run([sys.executable, adapter, hook], input=json.dumps(base),
                       capture_output=True, text=True, timeout=60)
    return json.loads(r.stdout) if r.returncode == 0 and r.stdout.strip() else None
def ctx(o): return ((o or {}).get("hookSpecificOutput") or {}).get("additionalContext") or ""

o = run("session_start", hook_event_name="SessionStart", source="startup")
check("primer on startup", "retrieval layer" in ctx(o) and o["hookSpecificOutput"]["hookEventName"] == "SessionStart")
o = run("prompt_hint", hook_event_name="UserPromptSubmit", prompt="please fix the payment flow timeout", session_id=sid + "-p")
check("prompt hint names the note", "Payment" in ctx(o))
patch = ("*** Begin Patch\n*** Update File: app/Services/PaymentService.php\n@@\n-a\n+b\n"
         "*** Add File: routes/orders.php\n+<?php\n*** End Patch\n")
edit = dict(hook_event_name="PreToolUse", tool_name="apply_patch", tool_use_id="c1",
            tool_input={"command": patch}, session_id=sid + "-e")
o = run("file_guard", **edit)
check("apply_patch: a pointer for every file in the patch, before it lands",
      'vault note "Payment"' in ctx(o) and "still a stub" in ctx(o) and set(o) == {"hookSpecificOutput"}
      and o["hookSpecificOutput"]["hookEventName"] == "PreToolUse")
check("apply_patch: no second pointer for the same notes", run("file_guard", **edit) is None)
check("a call without a patch is left alone",
      run("file_guard", **dict(edit, tool_input={}, session_id=sid + "-x")) is None)
stop = dict(hook_event_name="Stop", stop_hook_active=False, last_assistant_message="done", session_id=sid + "-s")
o = run("stop_reminder", **stop)
check("stop: the agent gets the reminder as its next prompt",
      bool(o) and o.get("decision") == "block" and "Affected notes: Payment" in o.get("reason", "")
      and "Act on this now" in o["reason"])
check("stop: only fields Codex's Stop schema has",
      bool(o) and set(o) <= {"systemMessage", "decision", "reason"} and "Knowledge vault not updated" in o.get("systemMessage", ""))
o = run("stop_reminder", **stop)
check("stop: the continuation goes once per session", bool(o) and "decision" not in o and "systemMessage" in o)
check("stop: silent while stop_hook_active", run("stop_reminder", **dict(stop, stop_hook_active=True, session_id=sid + "-s2")) is None)
m = json.load(open(os.path.join(root, ".codex-plugin", "plugin.json")))
v = json.load(open(os.path.join(root, ".claude-plugin", "plugin.json")))["version"]
check("manifest version matches plugin.json", m.get("version") == v)
check("manifest paths start with ./ and exist", all(m[k].startswith("./") and os.path.exists(os.path.join(root, m[k])) for k in ("skills", "hooks")))
hooks = json.load(open(os.path.join(root, m["hooks"])))["hooks"]
cmds = [h["command"] for ev in hooks.values() for g in ev for h in g["hooks"]]
check("every hook command runs the adapter", len(cmds) == 4 and all("codex/adapter.py" in c for c in cmds))
PY
) || fail=1
echo "$out"; grep -q "^FAIL" <<<"$out" && fail=1

# --- OpenClaw adapter: openclaw/index.js driven by a fake plugin api (shapes from openclaw v2026.12.12,
# src/plugins/hook-types.ts and agent-tool-result-middleware-types.ts). Needs node; skipped without it.
if command -v node >/dev/null 2>&1; then
out=$(node --input-type=module - "$here" "$repo" "$other" "$tmp" <<'JS'
import { cpSync, existsSync, readFileSync } from 'node:fs'
const [here, repo, other, tmp] = process.argv.slice(2)
const plugin = (await import(`file://${here}/openclaw/index.js`)).default
const hooks = {}
let middleware
plugin.register({ on: (name, fn) => { hooks[name] = fn }, registerAgentToolResultMiddleware: (fn) => { middleware = fn } })
const check = (name, cond) => console.log(`${cond ? 'ok   ' : 'FAIL '}openclaw: ${name}`)
const sid = `openclaw-${process.pid}`
let runs = 0, calls = 0
const prompt = (text, { s = sid, dir = repo, runId = `r${++runs}`, ...ctx } = {}) =>
  hooks.before_prompt_build({ prompt: text, messages: [] }, { sessionId: s, workspaceDir: dir, runId, trigger: 'user', ...ctx })
const tool = (toolName, args, { s = sid, cwd = repo, id = `call_${++calls}`, ...more } = {}) =>
  middleware({ toolCallId: id, toolName, args, cwd, result: { content: [{ type: 'text', text: 'body' }], details: { kind: 'text' } }, ...more },
    { runtime: 'openclaw', sessionId: s })
const added = (r) => r?.result.content.slice(1).map((b) => b.text).join('\n') ?? ''
const payment = `${repo}/app/Services/PaymentService.php`

let r = await prompt('please fix the payment flow timeout', { runId: 'same' })
const primer = r.appendSystemContext
check('the primer goes in the system prompt', primer.includes('retrieval layer'))
check('a prompt hint goes before the message', r.prependContext.includes('Payment'))
check('a retry of the same run says the same', (await prompt('please fix the payment flow timeout', { runId: 'same' })).prependContext === r.prependContext)
r = await prompt('please fix the payment flow timeout')
check('next message: the same primer, no second hint', r.appendSystemContext === primer && !r.prependContext)

r = await tool('read', { path: 'app/Services/PaymentService.php' }, { s: `${sid}-r` })
check('a read carries the note that owns the file', added(r).includes('documented by vault note "Payment"') && added(r).includes('If you change this file'))
check('the tool result itself is kept', r.result.content[0].text === 'body' && r.result.details.kind === 'text')
check('no second pointer for the same note', await tool('edit', { path: payment }, { s: `${sid}-r` }) === undefined)
const patch = '*** Begin Patch\n*** Update File: app/Services/PaymentService.php\n@@\n-a\n+b\n*** Add File: routes/orders.php\n+<?php\n*** End Patch\n'
r = added(await tool('apply_patch', { input: patch }, { s: `${sid}-p` }))
check('apply_patch: a pointer for every file', r.includes('"Payment"') && r.includes('still a stub'))

const c = { s: `${sid}-c` }
check('Code Mode: the nested call is left alone', await tool('read', { path: payment }, { ...c, id: 'tool_call:call_1:read:1', cwd: undefined }) === undefined)
check("Code Mode: the script's own result carries the pointer", added(await tool('exec', { code: '…' }, c)).includes('"Payment"'))
check('and only once', await tool('exec', { code: '…' }, c) === undefined)

const home = { s: `${sid}-h`, dir: tmp }
r = await prompt('hello there, how are you', home)
check('a workspace no vault covers: nothing', !r.appendSystemContext && !r.prependContext)
r = added(await tool('read', { path: payment }, { s: home.s, cwd: tmp }))
check('its first file in a covered checkout brings the primer and the pointer', r.includes('retrieval layer') && r.includes('"Payment"'))
check('the next message is matched against that map', (await prompt('why is the order stuck in this state', home)).prependContext.includes('Order'))
await hooks.after_compaction({ messageCount: 3, compactedCount: 9 }, { sessionId: home.s })
r = (await prompt('carry on with it please', home)).prependContext
check('after a compaction the notes in play are named', r.includes('compacted') && r.includes('Payment') && r.includes('Order'))
check('and the pointer may come again', added(await tool('read', { path: payment }, { s: home.s })).includes('"Payment"'))

const e = { s: `${sid}-e` }
await prompt('hello there, how are you', e)
check('no reminder before an edit', !(await prompt('hello there, how are you', e)).prependContext)
await tool('edit', { path: payment }, e)
check('a memory run does not use the reminder up', !(await prompt('save what matters now', { ...e, trigger: 'memory' })).prependContext)
r = (await prompt('thanks, and now what', e)).prependContext
check('after an edit the next message carries the Stop reminder', r.includes('Affected notes: Payment') && r.includes('Act on this now'))
check('once', !(await prompt('thanks, and now what', e)).prependContext)

await tool('read', { path: payment }, { s: `${sid}-n` })
await tool('edit', { path: `${tmp}/vault/2 Modules/Payment.md` }, { s: `${sid}-n` })
const notes = JSON.parse(readFileSync(`${process.env.CLAUDE_VAULTS_REGISTRY}-branches.json`, 'utf8'))
check("a note edit records the code's checkout, not the vault's", Object.values(notes)[0]['2 Modules/Payment.md'].repo.endsWith('/repo/.git'))

check('a checkout no vault covers: nothing', await tool('read', { path: `${other}/a.php` }, { s: `${sid}-o`, cwd: other }) === undefined)
check('a failed call: nothing', await tool('read', { path: payment }, { s: `${sid}-x`, isError: true }) === undefined)
check('a malformed call never throws', await tool('read', null, { s: `${sid}-x` }) === undefined && await middleware({}, {}) === undefined)
check('a sandboxed run: nothing', await prompt('please fix the payment flow timeout', { s: `${sid}-b`, sandboxed: true }) === undefined)

// OpenClaw runs the plugin from a temporary copy and swaps the installed folder at every Gateway start.
// The same path finds a vault that `init` made during the session.
const late = { s: `${sid}-l` }
process.env.PATH = process.env.PATH.split(':').filter((d) => !existsSync(`${d}/vault`)).join(':')
plugin.register({ rootDir: `${tmp}/installed`, on: () => {}, registerAgentToolResultMiddleware: () => {} })
check('scripts missing for a moment: nothing', !(await prompt('hello there, how are you', late)).appendSystemContext)
cpSync(`${here}/lib`, `${tmp}/installed/lib`, { recursive: true })
check('the primer comes with the next message, and names the installed folder', (await prompt('hello there, how are you', late)).appendSystemContext.includes('/installed/lib/find.py'))
JS
) || fail=1
echo "$out"; grep -q "^FAIL" <<<"$out" && fail=1
rm -f "$CLAUDE_VAULTS_REGISTRY-branches.json"
else echo "skip openclaw: node is not installed"; fi
out=$(python3 - "$here" "$tmp" <<'PY'
import json, os, re, subprocess, sys
root, tmp = sys.argv[1:]
load = lambda p: json.load(open(os.path.join(root, p)))
def check(name, cond): print(("ok   " if cond else "FAIL ") + "openclaw: " + name)
m, pkg, v = load("openclaw.plugin.json"), load("package.json"), load(".claude-plugin/plugin.json")["version"]
check("manifest and package versions match plugin.json", m["version"] == pkg["version"] == v)
check("the entry and the skill folders exist", all(os.path.exists(os.path.join(root, p)) for p in pkg["openclaw"]["extensions"] + m["skills"]))
skill = open(os.path.join(root, "openclaw", "lightkeeper", "SKILL.md")).read()
words = re.search(r"picks the procedure: (.*)\. With", skill).group(1)
check("every procedure the skill names is a command file", sorted(re.findall(r"`(\w+)`", words)) == sorted(f[:-3] for f in os.listdir(os.path.join(root, "commands"))))
link = os.path.join(tmp, "plugin-skill")  # OpenClaw links each skill folder into one of its own
os.symlink(os.path.join(root, "openclaw", "lightkeeper"), link)
find = re.search(r"Get its path with \x60(.+?)\x60", skill).group(1).replace("{baseDir}", link)
got = subprocess.run(["bash", "-c", find], stdout=subprocess.PIPE, universal_newlines=True).stdout.strip()
check("the skill finds the plugin folder through a link", os.path.realpath(got) == os.path.realpath(root))
PY
) || fail=1
echo "$out"; grep -q "^FAIL" <<<"$out" && fail=1

# --- the end check goes file by file: a changed file is covered only when a note that owns it moved
echo "<?php" > "$repo/app/Unowned.php"
out=$(hook stop_reminder cwd=$repo session_id=$sid-n)
expect_in "the agent is asked about a note the first time" "Affected notes: Payment\..*Act on this now" "$out"
expect_in "a file no note owns is counted while no note moved" "1 changed file(s) match no note" "$out"
out=$(hook stop_reminder cwd=$repo session_id=$sid-n)
grep -q "Act on this now" <<<"$out" && bad "the same notes are not put to the agent twice" "$out" || ok "the same notes are not put to the agent twice"
echo "<?php" > "$repo/routes/orders.php"
expect_in "a later change that adds a note asks again, the new note first" "Affected notes: Order, Payment\..*Act on this now" "$(hook stop_reminder cwd=$repo session_id=$sid-n)"
echo "- A gotcha." >> "$tmp/vault/2 Modules/Order.md"
out=$(hook stop_reminder cwd=$repo session_id=$sid-n1)
expect_in "another note's uncommitted change does not cover this one" "only partly updated.*Affected notes: Payment\..*Act on this now" "$out"
grep -q "match no note" <<<"$out" && bad "unowned files are left out once a note moved" "$out" || ok "unowned files are left out once a note moved"
expect_silent "once part of the vault moved, the rest is named once" "" "$(hook stop_reminder cwd=$repo session_id=$sid-n1)"
expect_in "the user-only reminder still names it" "only partly updated.*Affected notes: Payment\." "$(VAULT_STOP_NUDGE=quiet hook stop_reminder cwd=$repo session_id=$sid-n1)"
git -C "$tmp/vault" commit -q -m "Order: a gotcha" -- "2 Modules/Order.md" >/dev/null 2>&1
expect_in "nor does another note's commit" "only partly updated.*Affected notes: Payment\." "$(hook stop_reminder cwd=$repo session_id=$sid-n2)"
git -C "$tmp/vault" reset -q --soft HEAD~1; git -C "$tmp/vault" checkout -q HEAD -- "2 Modules/Order.md"; rm "$repo/routes/orders.php"
echo "- Another gotcha." >> "$tmp/vault/2 Modules/Payment.md"
expect_silent "stop reminder quiet once the owning note moved" "" "$(hook stop_reminder cwd=$repo session_id=$sid-s2)"
rm "$repo/app/Unowned.php"
out=$(python3 "$here/lib/status.py" --vault "$tmp/vault" --session=$sid 2>&1)
expect_in "session report counts the prompt hints" "prompt hints .* with a message" "$out"
expect_in "session report counts the compactions" "after a compaction" "$out"
expect_in "session report: a surfaced note that changed is updated" "updated in the vault since the session started: Payment" "$out"
expect_in "session report: read and edit pointers counted apart" "read pointer .*never ran" "$out"
expect_in "session report picks the latest session" "^Session " "$(python3 "$here/lib/status.py" --vault "$tmp/vault" --session 2>&1)"
out=$(python3 "$here/lib/status.py" --vault "$tmp/vault" --session=nope 2>&1); rc=$?
[ $rc -ne 0 ] && expect_in "session report explains an unknown session" "No session" "$out" || bad "session report explains an unknown session" "$out"
expect_in "an uncovered repo gets the one-time notice" "no map covers this repo yet" "$(HOOK_PROJECT=$other hook session_start source=startup cwd=$other)"
expect_silent "the notice is not repeated" "" "$(HOOK_PROJECT=$other hook session_start source=startup cwd=$other)"
rm -f "$CLAUDE_VAULTS_REGISTRY-hinted.json"
expect_silent "LIGHTKEEPER_QUIET hides the notice" "" "$(LIGHTKEEPER_QUIET=1 HOOK_PROJECT=$other hook session_start source=startup cwd=$other)"
expect_silent "no notice outside a git checkout" "" "$(HOOK_PROJECT=$tmp hook session_start source=startup cwd=$tmp)"

# --- first run: init with no arguments, the empty-vault line, doctor, forget
fr="$tmp/fresh/shopfront"; mkdir -p "$fr/src" "$tmp/home"; git init -q -b main "$fr"
git -C "$fr" config user.email t@example.com; git -C "$fr" config user.name t
echo "x" > "$fr/src/a.py"; git -C "$fr" add -A; git -C "$fr" commit -q -m init
out=$(cd "$fr" && HOME="$tmp/home" CLAUDE_PROJECT_DIR= python3 "$here/lib/init.py" --plan 2>&1)
expect_in "init --plan names the defaults" "vaults/shopfront, named \"shopfront\", covering .*shopfront; and install" "$out"
[ ! -e "$tmp/home/vaults" ] && ok "init --plan changes nothing" || bad "init --plan changes nothing" "$(ls "$tmp/home")"
out=$(cd "$fr" && HOME="$tmp/home" CLAUDE_PROJECT_DIR= python3 "$here/lib/init.py" --no-git --git-hook 2>&1)
expect_in "init with no path creates the default vault" "created .*home/vaults/shopfront" "$out"
[ -x "$tmp/home/.local/bin/vault" ] && ok "init with no path installs the launcher" || bad "init with no path installs the launcher" "$out"
expect_in "init ends by pointing at seed" "seed the first notes with /lightkeeper:seed" "$out"
expect_in "init again says the checkout is covered" "already covered" "$(cd "$fr" && HOME="$tmp/home" CLAUDE_PROJECT_DIR= python3 "$here/lib/init.py" 2>&1)"
expect_in "primer says an empty vault needs seeding" "no module notes yet" "$(HOOK_PROJECT=$fr hook session_start source=startup cwd=$fr session_id=$sid-fr)"
grep -q "no module notes yet" <<<"$(hook session_start source=startup cwd=$repo session_id=$sid-fr2)" && bad "no seeding line once notes exist" "" || ok "no seeding line once notes exist"
out=$(cd "$fr" && python3 "$here/bin/vault" doctor 2>&1); rc=$?
[ $rc -eq 1 ] && expect_in "doctor says to seed an empty vault" "run /lightkeeper:seed" "$out" || bad "doctor says to seed an empty vault" "$out"
out=$(cd "$repo" && python3 "$here/bin/vault" doctor 2>&1); rc=$?
[ $rc -eq 0 ] && expect_in "doctor passes on a working setup" "covers this checkout as" "$out" || bad "doctor passes on a working setup" "$out"
out=$(cd "$tmp" && CLAUDE_VAULTS_REGISTRY="$tmp/none" python3 "$here/bin/vault" doctor 2>&1); rc=$?
[ $rc -eq 1 ] && expect_in "doctor names an empty registry" "no vault is registered" "$out" || bad "doctor names an empty registry" "$out"
out=$(cd "$fr" && python3 "$here/lib/init.py" --forget 2>&1)
expect_in "forget unregisters the vault" "unregistered .*vaults/shopfront" "$out"
expect_in "forget removes our git hooks" "post-merge hook removed" "$out"
[ -d "$tmp/home/vaults/shopfront/_meta" ] && ok "forget keeps the vault folder" || bad "forget keeps the vault folder" "$out"
grep -q "$tmp/vault" "$CLAUDE_VAULTS_REGISTRY" && ok "forget leaves other vaults registered" || bad "forget leaves other vaults registered" "$(cat "$CLAUDE_VAULTS_REGISTRY")"
rm -f "$CLAUDE_VAULTS_REGISTRY-hinted.json"
expect_silent "garbage payload is a no-op" "" "$(printf '%s' "not json" | CLAUDE_PROJECT_DIR="$repo" python3 "$here/lib/hooks/run.py" prompt_hint 2>&1)"

# --- launcher + log + sync
out=$(CLAUDE_VAULT_PLUGIN="$here" python3 "$here/bin/vault" log --vault "$tmp/vault" Payment 2>&1)
expect_in "vault log through the launcher" "Payment — 2 Modules/Payment.md" "$out"
mkdir -p "$tmp/home/.hermes/plugins"; ln -s "$here" "$tmp/home/.hermes/plugins/lightkeeper"; cp "$here/bin/vault" "$tmp/vault-cli"
out=$(HOME="$tmp/home" python3 "$tmp/vault-cli" log --vault "$tmp/vault" Payment 2>&1)
expect_in "a copied launcher finds the plugin under ~/.hermes/plugins" "Payment — 2 Modules/Payment.md" "$out"
mkdir -p "$tmp/home2" "$tmp/codexhome/plugins/cache/claude-lightkeeper/lightkeeper"; ln -s "$here" "$tmp/codexhome/plugins/cache/claude-lightkeeper/lightkeeper/9.9.9"
out=$(HOME="$tmp/home2" CODEX_HOME="$tmp/codexhome" python3 "$tmp/vault-cli" log --vault "$tmp/vault" Payment 2>&1)
expect_in "a copied launcher finds the plugin in Codex's plugin cache" "Payment — 2 Modules/Payment.md" "$out"
mkdir -p "$tmp/home3/.openclaw/git/git-0123456789abcdef"; ln -s "$here" "$tmp/home3/.openclaw/git/git-0123456789abcdef/repo"
out=$(HOME="$tmp/home3" python3 "$tmp/vault-cli" log --vault "$tmp/vault" Payment 2>&1)
expect_in "a copied launcher finds the plugin OpenClaw cloned" "Payment — 2 Modules/Payment.md" "$out"
v=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$here/.claude-plugin/plugin.json")
grep -q "^version: \"$v\"$" "$here/plugin.yaml" && ok "plugin.yaml version matches plugin.json" || bad "plugin.yaml version matches plugin.json" "$v"
out=$(cd "$repo" && CLAUDE_VAULT_PLUGIN="$here" python3 "$here/bin/vault" sync --no-fetch 2>&1)
expect_in "sync defaults to this checkout's target" "== repo ==" "$out"

# --- export + release
out=$(CLAUDE_VAULT_PLUGIN="$here" python3 "$here/bin/vault" export --vault "$tmp/vault" --out "$tmp/map.html" 2>&1)
grep -q "<html" "$tmp/map.html" 2>/dev/null && grep -q "Payment" "$tmp/map.html" && ok "vault export --html writes a page with the notes" || bad "vault export --html writes a page with the notes" "$out"
out=$(cd "$repo" && CLAUDE_VAULT_PLUGIN="$here" python3 "$here/bin/vault" export --html "$tmp/map2.html" 2>&1)
grep -q "Payment" "$tmp/map2.html" 2>/dev/null && ok "vault export --html finds the vault from the cwd" || bad "vault export --html finds the vault from the cwd" "$out"
before=$(git -C "$repo" status --porcelain)
out=$(cd "$repo" && CLAUDE_VAULT_PLUGIN="$here" python3 "$here/bin/vault" export --agents-md 2>&1)
expect_in "export --agents-md prints the block between markers" "lightkeeper:end" "$out"
expect_in "export --agents-md names the vault" "the Shop vault" "$out"
expect_in "export --agents-md maps a note to its code" 'Payment.md` | Takes the money for an order. | `app/Services/PaymentService.php`' "$out"
expect_in "export --agents-md marks a stub" 'Order.md` (stub)' "$out"
grep -q "Settlement" <<<"$out" && bad "export --agents-md lists only notes that own code" "$out" || ok "export --agents-md lists only notes that own code"
[ ! -e "$repo/AGENTS.md" ] && [ "$(git -C "$repo" status --porcelain)" = "$before" ] && ok "export --agents-md writes nothing" || bad "export --agents-md writes nothing" "$(git -C "$repo" status --porcelain)"
git -C "$tmp/vault" remote add origin https://someone:s3cret@example.com/acme/shop-vault.git
out=$(CLAUDE_VAULT_PLUGIN="$here" python3 "$here/bin/vault" export --agents-md --vault "$tmp/vault" 2>&1)
expect_in "export --agents-md gives the vault's remote" 'cloned from `https://example.com/acme/shop-vault.git`' "$out"
grep -q "s3cret" <<<"$out" && bad "export --agents-md drops credentials from the remote" "$out" || ok "export --agents-md drops credentials from the remote"
git -C "$tmp/vault" remote remove origin
git -C "$repo" tag v0.1 "$(git -C "$repo" rev-list --max-parents=0 HEAD)"
out=$(cd "$repo" && CLAUDE_VAULT_PLUGIN="$here" python3 "$here/bin/vault" release v0.2 --json 2>&1)
expect_in "vault release finds the window since the previous tag" '"since": "v0.1"' "$out"
expect_in "vault release groups files by owning note" '"Payment"' "$out"
grep -q "{{" "$tmp/vault/Home.md" && bad "scaffold placeholders substituted" "$(grep -n '{{' "$tmp/vault/Home.md" | head -3)" || ok "scaffold placeholders substituted"
python3 -c "import json,sys; assert len(json.load(open(sys.argv[1]))['colorGroups']) >= 10" "$tmp/vault/.obsidian/graph.json" 2>/dev/null && ok "new vault gets the Obsidian graph colours" || bad "new vault gets the Obsidian graph colours" "$(ls -a "$tmp/vault/.obsidian" 2>&1)"

# --- PR notes action renderer
printf '%s\n' app/Services/PaymentService.php composer.lock app/Services/NewThing.php > "$tmp/changed.txt"
out=$(python3 "$here/action/pr_notes.py" --vault "$tmp/vault" --files "$tmp/changed.txt" --repo "$repo" 2>&1)
expect_in "pr_notes starts with the marker" "^<!-- claude-vault -->" "$out"
expect_in "pr_notes names the owning note" "\*\*Payment\*\*" "$out"
expect_in "pr_notes lists the unmatched file" "NewThing.php" "$out"
expect_in "pr_notes gives the reasoned links" "→ Order: a paid order moves to fulfilment" "$out"
expect_in "pr_notes gives the first Gotcha" "Gotcha: The gateway times out after 30 s." "$out"
python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import pr_notes
out = pr_notes.plain("wrap it in @Transactional, see [[Order|the order]]", 200)
print("ok   pr_notes defuses @mentions and wikilinks" if "@Transactional" not in out and "Transactional" in out and "[[" not in out else "FAIL pr_notes defuses @mentions and wikilinks: " + out)' "$here/action" | tee /dev/stderr | grep -q "^ok" || fail=1
grep -q "composer.lock" <<<"$out" && bad "pr_notes skips noise files" "$out" || ok "pr_notes skips noise files"
out=$(python3 "$here/action/pr_notes.py" --vault "$tmp/nowhere" --files "$tmp/changed.txt" --repo "$repo" 2>&1); rc=$?
[ $rc -eq 0 ] && expect_in "pr_notes never fails without a vault" "Could not read the vault" "$out" || bad "pr_notes never fails without a vault" "$out"

# --- index: a file at the top of the repo can be owned; a bare file name in prose never
#     resolves by note order
mkn() { printf -- '---\ntype: module\nstatus: shipped\ndepth: stub\nrepo: shop\nupdated: 2026-01-01\ntags: [module]\n---\n\n# %s\n\n## What it is\n\n%s\n\n## Where it lives\n\n| Surface | Path |\n|---|---|\n%s\n\n## Connects to\n\n- [[Payment]] — test\n' "$1" "$2" "$3" > "$tmp/vault/2 Modules/$1.md"; }
mkn "Version log" "The changelog." "| Log | \`CHANGELOG.md\` |"
out=$(hook file_guard file_path=$repo/CHANGELOG.md cwd=$repo session_id=$sid-root)
expect_in "a file at the top of the repo can be owned" 'vault note \\"Version log\\"' "$out"
mkdir -p "$repo/routes/cfg" "$repo/app/cfg"; echo '{}' > "$repo/app/cfg/conf.json"; echo '{}' > "$repo/routes/cfg/conf.json"
mkn "Alpha cfg" "One config." "| Config | \`app/cfg/conf.json\` |"
mkn "Zulu cfg" "Another config." "| Config | \`routes/cfg/conf.json\` |"
mkn "Mike notes" "Mentions \`conf.json\` in prose only." "| Code | \`app/Services/PaymentService.php\` |"
out=$(hook file_guard file_path=$repo/app/cfg/conf.json cwd=$repo session_id=$sid-amb)
expect_in "the table owner gets the pointer" 'Alpha cfg' "$out"
grep -q "Mike notes" <<<"$out" && bad "an ambiguous bare file name in prose claims nothing" "$out" || ok "an ambiguous bare file name in prose claims nothing"
rm -f "$tmp/vault/2 Modules/Version log.md" "$tmp/vault/2 Modules/Alpha cfg.md" "$tmp/vault/2 Modules/Zulu cfg.md" "$tmp/vault/2 Modules/Mike notes.md"
rm -rf "$repo/app/cfg" "$repo/routes/cfg"

[ $fail -eq 0 ] && echo "all checks passed" || echo "SOME CHECKS FAILED"
exit $fail
