#!/usr/bin/env python3
"""Stop hook: nudge when watched code moved this session and the notes that
own it didn't, naming the EXACT notes still owed an update.

A changed file is covered when a note that owns it moved: the note has an
uncommitted change, or a commit inside the window. Another note moving
covers nothing. Files that match no note are mentioned only while no note
moved at all, since nothing says which note should have covered them.

Quiet when: nothing watched moved / every changed file is covered /
stop_hook_active. While no note has moved it speaks at every stop. Once some
have, it names the rest the first time each comes up in a session and then
leaves them: the session is keeping the map, and a note it was asked about
and left alone is a decision, not an oversight. Advisory only.

When VAULT_STOP_NUDGE != quiet the same information is also delivered as
additionalContext so the agent can act on it: update the notes now, or say
why no update is needed. A note is put to the agent once per session, so a
later change that adds a note asks again and the same list never does.
With VAULT_STOP_NUDGE=quiet nothing is remembered and the message goes to
the user every time.

Config: the matched repo's `watched` list and `stop_window_hours` from
vault.json. Env overrides: VAULT_WATCHED (space-separated),
VAULT_WINDOW_HOURS, VAULT_STOP_NUDGE=quiet."""
import json
import os
import subprocess

import _util
import vaultlib

DEFAULT_WATCHED = "src app lib"
MAX_NAMED_NOTES = 6
# What counts as a note moving. Not .obsidian: the editor rewrites its own config
# on every graph pan or zoom. Not _meta: `vault check --write` regenerates it.
NOTE_FILES = [".", ":(exclude).obsidian", ":(exclude)_meta", ":(exclude)_templates"]


def git(args, cwd=None):
    try:
        r = subprocess.run(["git"] + args, capture_output=True, text=True,
                           timeout=8, cwd=cwd)
        return r.stdout if r.returncode == 0 else None
    except Exception:
        return None


def changed_files(repo, watched, since):
    files = set()
    # working tree + index (NUL-parsed so spaces survive; R/C carry an extra field).
    # -uall lists files inside NEW directories one by one; the default collapses
    # them to "src/NewThing/", which then maps to no note.
    out = git(["status", "--porcelain", "-z", "-uall", "--"] + watched, cwd=repo)
    if out:
        records = out.split("\0")
        i = 0
        while i < len(records):
            rec = records[i]
            i += 1
            if len(rec) < 4:
                continue
            status, path = rec[:2], rec[3:]
            files.add(path)
            if status[0] in ("R", "C"):
                i += 1  # skip the origin path record
    out = git(["log", "--since", since, "--name-only", "-z",
               "--pretty=format:", "--"] + watched, cwd=repo)
    if out:
        for rec in out.split("\0"):
            rec = rec.strip("\n")
            if rec:
                files.add(rec)
    return sorted(files)


def run(payload):
    if payload.get("stop_hook_active"):
        return
    vault = str(vaultlib.VAULT_ROOT)
    cfg = vaultlib.CONFIG
    hours = os.environ.get("VAULT_WINDOW_HOURS") or str(cfg.get("stop_window_hours") or 6)
    entry = vaultlib.MATCHED_REPO[1] if vaultlib.MATCHED_REPO else {}
    watched = (os.environ.get("VAULT_WATCHED")
               or " ".join(entry.get("watched") or [])
               or DEFAULT_WATCHED).split()
    since = "%s hours ago" % hours

    cwd = payload.get("cwd") or os.getcwd()
    repo = (git(["rev-parse", "--show-toplevel"], cwd=cwd) or "").strip()
    if not repo or not os.path.isdir(os.path.join(vault, ".git")):
        return
    sub = entry.get("root")
    if sub:
        watched = [os.path.join(sub.strip("/"), w) for w in watched]

    touched = changed_files(repo, watched, since)
    if not touched:
        return

    # the notes that moved: uncommitted, or committed within the window
    moved = {os.path.basename(p)[:-3] for p in changed_files(vault, NOTE_FILES, since)
             if p.endswith(".md")}

    stems, unmatched = [], 0  # the notes still owed; changed files no note owns
    try:
        idx = _util.get_index()
        for f in touched:
            owners = [s for s, _via, prio in vaultlib.match_paths(idx, [f])
                      if prio < 3]
            if not owners:
                unmatched += 1
            elif not moved.intersection(owners):
                stems += [s for s in owners[:2] if s not in stems]
    except Exception:
        unmatched = len(touched)
    if not stems and (moved or not unmatched):
        return

    quiet = os.environ.get("VAULT_STOP_NUDGE", "").lower() == "quiet"
    session = payload.get("session_id", "unknown")
    state = {} if quiet else _util.load_state(session)
    asked = state.get("stop_asked") or []
    stems.sort(key=lambda s: s in asked)  # the notes not yet put to the agent come first
    new = [s for s in stems[:MAX_NAMED_NOTES] if s not in asked]
    if moved and not new and not quiet:
        return  # part of the work reached the vault, and the agent was asked about the rest

    named = ", ".join(stems[:MAX_NAMED_NOTES])
    if len(stems) > MAX_NAMED_NOTES:
        named += " (+%d more)" % (len(stems) - MAX_NAMED_NOTES)

    parts = [("Knowledge vault only partly updated. %d file(s) under %s changed in "
              "the last %sh, and not every note that owns them moved."
              if moved else
              "Knowledge vault not updated. %d file(s) under %s changed in the "
              "last %sh, but no note in the vault moved.")
             % (len(touched), ", ".join(watched), hours)]
    if named:
        parts.append("Affected notes: %s." % named)
    if unmatched and not moved:
        parts.append("%d changed file(s) match no note — a new module or an "
                     "undocumented surface?" % unmatched)
    parts.append("Update the note(s): amend 'How it works' / 'Gotchas', bump "
                 "'updated:' (knowledge-vault skill). Vault: %s" % vault)
    msg = " ".join(parts)

    out = {"systemMessage": msg}
    if not quiet and (new or not state.get("stop_ctx_sent")):
        state["stop_ctx_sent"] = True
        state["stop_asked"] = asked + new
        _util.save_state(session, state)
        out["hookSpecificOutput"] = {
            "hookEventName": "Stop",
            "additionalContext": (
                msg + "\nAct on this now: read the named note(s) and update "
                "what this session changed — or state briefly why no vault "
                "update is needed."),
        }
    print(json.dumps(out, ensure_ascii=False))
