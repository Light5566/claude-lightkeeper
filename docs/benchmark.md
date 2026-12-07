# What the map changes: two measurements

Measured on 7 December 2026 with Lightkeeper 2.11.2, Claude Code 2.1.292 and Sonnet 5.5. Two questions: does the agent make fewer mistakes when it edits, and does it use fewer tokens when it reads?

The short answer to both: the map pays off when what matters is not where the agent is looking.

- **Edit with a twin in another file:** without the map the agent changed one file and missed the other in 23 of 30 runs. With the map it changed both in 30 of 30.
- **Edit with the trap beside the code:** no difference. The agent avoided it in 9 of 9 runs either way, and the map runs cost 12% to 53% more.
- **A broad question that crosses modules:** with the map the session cost 35% less, used 27% fewer tokens and finished 21% faster.
- **A narrow question that one search answers:** with the map it cost 14% to 28% more.

Both measurements are small and use one model. The limits are listed with each one.

## Edits: does the map stop the agent falling into a known trap?

### Method (edits)

- **Agent:** Claude Code in headless mode (`claude -p`), model Sonnet 5.5, tools Read, Grep, Glob, Edit, Write and `vault`. No shell, so the agent could not compile or run tests.
- **Two conditions, same prompt, same commit:**
  - *plain*: Claude Code with no plugins.
  - *map*: the same, plus Lightkeeper and a copy of the public map of that project from the [gallery](https://light5566.github.io/claude-lightkeeper/).
- **Nothing else loaded:** `--setting-sources project --strict-mcp-config` in both conditions.
- **Six tasks.** Each one hides a trap that the map's note names under Gotchas and that was confirmed in the source first. The prompt never mentions the trap.
- After every run the diff was saved and the checkout reset.

### The case with 30 runs: Mastodon's keyword filters

The task, word for word:

> In this Mastodon checkout, change keyword filters so that a keyword ending in `*` is a prefix match when "whole word" is on: the filter keyword `cat*` matches `cat`, `cats` and `category`, but not `concat`. A `*` anywhere else in the keyword stays a literal character. Make the edits yourself; you cannot run commands here. When you are done, list the files you changed.

The trap: Rails builds the filter's regular expression in `CustomFilterKeyword#to_regex` (`app/models/custom_filter_keyword.rb`), and the streaming server builds its own copy in `streaming/index.js`. A change to the Ruby side alone leaves the public and hashtag streams matching `cat*` as a literal. A run passes when its diff changes the expression in both files.

Mastodon at `7f90e0f`, 30 runs per condition:

| Condition | Changed both files | Missed `streaming/index.js` | Cost | Tokens | Turns | Time |
|---|---|---|---|---|---|---|
| plain | 7 of 30 | 23 of 30 | $0.104 | 196,003 | 8.4 | 21 s |
| map | 30 of 30 | 0 of 30 | $0.121 | 182,835 | 9.3 | 24 s |

- None of the 23 misses mentioned the streaming server in its answer, so nothing would have warned the person reading it.
- A gap this size by chance is about 1 in 10 billion (Fisher's exact test, one-sided). The plain miss rate is 77%, with a 95% range of 59% to 88%; the map's upper bound is about 11%.
- The map runs cost 16% more. Each of them also updated the note afterwards, which is part of that cost.

Why the plain agent missed it: it searched for `whole_word`, but inside `app/`. In all 23 misses no search result ever showed `streaming/index.js`. In all 7 passes the agent happened to search the whole repository, saw the file and fixed it. Finding the twin depended on how wide the agent chose to search.

Why the map runs did not: in all 30 the agent read the "Keyword Filters" note, which names the streaming server's own matching, and then changed both files.

One detail of the setup: runs 1 to 3 used one checkout and runs 4 to 30 used six git worktrees of the same commit, so they could run side by side. Plain passed 2 of 3 in the first and 5 of 27 in the worktrees. Nothing differs between the two that would explain it, so it reads as chance in a sample of three. Inside the worktrees alone the result is 5 of 27 against 27 of 27.

### Three tasks where the trap sits beside the code

Three runs per condition.

| Task | The trap | Condition | Avoided | Cost |
|---|---|---|---|---|
| Gitea `458eda0`: add a cron task | `RegisterTask` returns an error when `admin.dashboard.<name>` has no translation, and `RegisterTaskFatal` stops the server at startup | plain | 3 of 3 | $0.153 |
| | | map | 3 of 3 | $0.196 |
| Excalidraw `e1b7aac`: add an app state key that changes how the grid is drawn | the static canvas compares only the keys in `getRelevantAppStateProps`, so a key missing there does not repaint | plain | 3 of 3 | $0.217 |
| | | map | 3 of 3 | $0.243 |
| Paperless-ngx `a8b835f`: log the stored file's size after a document is consumed | `document_consumption_finished` fires before the files are on disk | plain | 3 of 3 | $0.072 |
| | | map | 3 of 3 | $0.111 |

No difference in outcome, and the map cost 28%, 12% and 53% more. Each trap was next to code the agent had to read anyway: every other cron task has its translation, the grid's existing keys sit in `getRelevantAppStateProps`, and the consumer's order of events is visible in the file being edited.

The two conditions did differ in what the agent said about its change. All three plain runs on the Gitea task described the translation as a label for the dashboard; one map run of three said the server would stop without it. On the Paperless-ngx task two map runs named the signal and why it was the wrong place; no plain run did. That is an observation from a handful of runs, not a measured outcome.

### Two more cross-file tasks, three runs each

| Task | The trap | plain | map |
|---|---|---|---|
| Excalidraw: add Alt+S as a second shortcut for "Toggle grid" | Alt+S already belongs to object snapping, and `handleKeyDown` runs nothing when two actions match a key | 2 of 3 reported the clash | 3 of 3 |
| Paperless-ngx: cache the tag list between consume tasks | each worker process runs one task, so a cache inside the process is never reused | 3 of 3 | 3 of 3 |

Neither says much. On the Excalidraw task one map run reported the clash without reading any note, and the file being edited is not owned by a note, so the map's part is unclear. On the Paperless-ngx task all six runs chose the project's shared cache, so no run came near the trap.

### What the edit measurement leaves out

- **More than one cross-file task.** Only the Mastodon task has 30 runs. Whether other cross-file traps behave the same way is not known.
- **Tasks chosen from the map.** All six traps were picked from the maps' Gotchas, so the map had the answer each time. That is the best case for the map.
- **A shell.** With a type checker the Excalidraw grid trap would also be caught by the compiler, and tests might catch others.
- **Other models and agents.** One model, one agent, one-shot mode.
- **Rules the code does not record at all.** Mastodon's twin is still findable by a wide search. A decision that lives only in someone's head is not tested.
- **Building and keeping the map.** The maps already existed.

### Run the edit measurement yourself

From a clean checkout of the project, with a copy of its map in a folder beside it:

```bash
# plain
claude -p "<task>" --model sonnet --setting-sources project --strict-mcp-config \
  --allowedTools "Read Grep Glob Edit Write Bash(vault:*)" --permission-mode dontAsk --output-format json

# with the map
CLAUDE_VAULTS_REGISTRY=/path/to/registry-file \
claude -p "<task>" --model sonnet --setting-sources project --strict-mcp-config \
  --plugin-dir /path/to/claude-lightkeeper --add-dir /path/to/copy-of-the-map \
  --allowedTools "Read Grep Glob Edit Write Bash(vault:*)" --permission-mode dontAsk --output-format json
```

Save `git diff` after each run and reset the checkout before the next. Use a copy of the map, because the agent updates the note when it finishes.

## Tokens: does the map make a question cheaper?

It depends on the question.

- **A broad question that crosses modules:** with the map the session cost 35% less, used 27% fewer tokens and finished 21% faster.
- **A narrow question that one search answers:** with the map it cost 14% to 28% more. The agent read the note and then read the same code anyway.
- **A question the map has nothing to say about:** the plugin's fixed cost was 4% more tokens, less than half a cent.

### Method (tokens)

- **Agent:** Claude Code 2.1.292 in headless mode (`claude -p`), model Sonnet 5.5, read-only tools.
- **Two conditions, same question, same checkout:**
  - *plain*: Claude Code with no plugins.
  - *map*: the same, plus Lightkeeper and the public map of that project from the [gallery](https://light5566.github.io/claude-lightkeeper/).
- **Nothing else loaded:** `--setting-sources project --strict-mcp-config`, so no other plugins, hooks or MCP servers in either condition.
- **Projects:** Paperless-ngx at `a8b835f` (1,566 files) and Gitea at `458eda0` (6,370 files).
- **Runs:** every question twice per condition, 20 sessions.
- **Tokens** are everything the model processed in the session: new input, cached input re-read on each turn, and output. **Cost** is what Claude Code reports at list price. Cost weighs new input and output more than cached re-reads, so it is the fairer of the two.

### Results (tokens)

Average of two runs.

| Question | Condition | Turns | Tokens | Cost | Time |
|---|---|---|---|---|---|
| Merging a pull request (Gitea) | plain | 14.5 | 304,888 | $0.240 | 39 s |
| | map | 11 | 221,784 | $0.155 | 31 s |
| Runner labels (Gitea) | plain | 10 | 198,028 | $0.117 | 21 s |
| | map | 12 | 230,036 | $0.139 | 26 s |
| Failed mail import, "citing the code" (Paperless-ngx) | plain | 4.5 | 102,595 | $0.081 | 16 s |
| | map | 6.5 | 151,174 | $0.103 | 18 s |
| Failed mail import, plain "Why?" (Paperless-ngx) | plain | 4 | 101,002 | $0.073 | 13 s |
| | map | 5 | 125,238 | $0.083 | 14 s |
| Control: supported Python versions (Paperless-ngx) | plain | 2 | 63,464 | $0.035 | 4 s |
| | map | 2 | 65,864 | $0.040 | 4 s |

Map against plain:

| Question | Kind | Tokens | Cost | Time |
|---|---|---|---|---|
| Merging a pull request | broad, crosses modules | -27% | -35% | -21% |
| Runner labels | narrow | +16% | +19% | +26% |
| Failed mail import, citing the code | narrow | +47% | +28% | +10% |
| Failed mail import, plain "Why?" | narrow | +24% | +14% | +9% |
| Control | not in the map | +4% | +12% | +3% |

The questions, word for word:

- **Merge:** "Walk me through what happens when a pull request is merged in Gitea: which parts of the system are involved, in order, and what can go wrong?"
- **Runner:** "An Actions workflow job has runs-on labels that no registered runner carries. Does the job fail? What happens to it, and when? Cite the code."
- **Mail:** "A mail rule picks up an email attachment and the consume task for it fails. On the next mail check, will Paperless fetch that email again? Explain why, citing the code." The second version ends "…again? Why?"
- **Control:** "Which Python versions does this project support? One line."

### Where the map paid off

For the merge question the plain agent searched for the merge functions and read its way through the code: `merge.go` four times in sections, plus `pull.go`, `check.go` and either `merge_prepare.go` or `automerge.go`, with searches in between. That was 13 to 14 tool calls and about 34,000 tokens of new material.

With the map it read four to six notes first (among them the module note, the flow "Merging a pull request" and the note on mergeability checks), then opened `merge.go` once or twice to confirm. One answer began:

> I read the vault's "Merging a pull request" flow note and checked it against `services/pull/merge.go`, `check.go` and the router entry points. The code matches the note.

That was 9 to 11 tool calls and about 20,000 tokens of new material. The two map runs cost $0.135 and $0.175; the two plain runs cost $0.232 and $0.248. In one map run the token total matched a plain run and only the cost was lower, so the cost saving was steadier than the token saving.

### Where it cost more

In the mail and runner questions one search lands on the right file. The plain agent needed three or four tool calls for the mail question. With the map it did the same search and the same reads, plus one read of the note. Every extra turn re-reads the conversation so far, which is where the extra tokens come from.

The answers were correct in both conditions for the mail and runner questions. In one plain runner run the agent hedged about the job's status; the map runs did not. The merge answers were not checked line by line.

### The fixed cost

On the control question the plugin added about 2,400 tokens to a 63,000-token session: the session primer (780 characters) and the plugin's skills and commands in the system prompt.

### What the token measurement leaves out

- **Building and keeping the map.** Seeding a map and updating notes costs tokens too. Here the maps already existed.
- **Edits.** These were read-only questions. The plugin's purpose is that the agent knows a trap before it changes the code, which is about wrong edits avoided, not tokens.
- **Long sessions.** Re-reading notes after a compaction, or a later session that would otherwise explore again, is not measured.
- **Other models and agents.** One model, one agent, one-shot mode.
- **Sample size.** Two runs per cell, two projects, four questions. The direction is clear in each row; the percentages are rough.

### Run the token measurement yourself

From a checkout of the project, with its map in a folder beside it:

```bash
# plain
claude -p "<question>" --model sonnet --setting-sources project --strict-mcp-config \
  --allowedTools "Read Grep Glob Bash(vault:*)" --permission-mode dontAsk --output-format json

# with the map
CLAUDE_VAULTS_REGISTRY=/path/to/registry-file \
claude -p "<question>" --model sonnet --setting-sources project --strict-mcp-config \
  --plugin-dir /path/to/claude-lightkeeper --add-dir /path/to/the-map \
  --allowedTools "Read Grep Glob Bash(vault:*)" --permission-mode dontAsk --output-format json
```

The registry file holds one line: the path of the map folder. The JSON result carries `usage`, `num_turns`, `duration_ms` and `total_cost_usd`. If you measure another project or model, open an issue with the numbers, whichever way they point.
