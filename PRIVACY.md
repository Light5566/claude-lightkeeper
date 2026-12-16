# Privacy

Lightkeeper collects no data. It has no server, no account, no telemetry and no analytics, and it makes no model calls. Its author never sees your code, your notes or how you use the plugin.

## What stays on your machine

Everything the plugin reads and writes: your checkout (read-only git commands), the vault folder with your notes, the vault registry in `~/.claude/vaults`, and a small per-session state file in the system temp folder. [SECURITY.md](SECURITY.md) lists each of these.

## When something leaves your machine

Only in these cases, and each one is something you run or switch on yourself:

- **`vault sync`** runs `git fetch` in the repos you told it to watch, against the git remote you already use. `--no-fetch` skips it.
- **`vault init --backup-remote`** installs a git hook that pushes the vault to a git remote you chose.
- **The HTML map** from `vault export --html` loads d3 from cdnjs when you open the file in a browser, so cdnjs sees that request.
- **The pull request comment action** runs in your own GitHub Actions and posts a comment on your pull request with the workflow's token.

## Your coding agent

The notes are text your agent reads. When Claude Code, Codex, Hermes Agent or OpenClaw reads a note, it sends that text to its own model provider like any other file it opens. That is covered by the agent's privacy terms, not by this plugin.

The prompt hints compare your message with the names of your notes, on your machine. OpenClaw asks you to approve this as "conversation access" when you install the plugin. No copy of the message is kept or sent anywhere.

## Terms

Lightkeeper is open source under the [MIT license](LICENSE), which is the whole of its terms: provided as is, without warranty.

## Questions

Open an issue at https://github.com/Light5566/claude-lightkeeper/issues.
