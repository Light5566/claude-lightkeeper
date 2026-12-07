# Does the map save tokens? A measurement

Measured on 7 December 2026 with Lightkeeper 2.11.2. The short answer: it depends on the question.

- **A broad question that crosses modules:** with the map the session cost 35% less, used 27% fewer tokens and finished 21% faster.
- **A narrow question that one search answers:** with the map it cost 14% to 28% more. The agent read the note and then read the same code anyway.
- **A question the map has nothing to say about:** the plugin's fixed cost was 4% more tokens, less than half a cent.

## Method

- **Agent:** Claude Code 2.1.292 in headless mode (`claude -p`), model Sonnet 5.5, read-only tools.
- **Two conditions, same question, same checkout:**
  - *plain*: Claude Code with no plugins.
  - *map*: the same, plus Lightkeeper and the public map of that project from the [gallery](https://light5566.github.io/claude-lightkeeper/).
- **Nothing else loaded:** `--setting-sources project --strict-mcp-config`, so no other plugins, hooks or MCP servers in either condition.
- **Projects:** Paperless-ngx at `a8b835f` (1,566 files) and Gitea at `458eda0` (6,370 files).
- **Runs:** every question twice per condition, 20 sessions.
- **Tokens** are everything the model processed in the session: new input, cached input re-read on each turn, and output. **Cost** is what Claude Code reports at list price. Cost weighs new input and output more than cached re-reads, so it is the fairer of the two.

## Results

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

## Where the map paid off

For the merge question the plain agent searched for the merge functions and read its way through the code: `merge.go` four times in sections, plus `pull.go`, `check.go` and either `merge_prepare.go` or `automerge.go`, with searches in between. That was 13 to 14 tool calls and about 34,000 tokens of new material.

With the map it read four to six notes first (among them the module note, the flow "Merging a pull request" and the note on mergeability checks), then opened `merge.go` once or twice to confirm. One answer began:

> I read the vault's "Merging a pull request" flow note and checked it against `services/pull/merge.go`, `check.go` and the router entry points. The code matches the note.

That was 9 to 11 tool calls and about 20,000 tokens of new material. The two map runs cost $0.135 and $0.175; the two plain runs cost $0.232 and $0.248. In one map run the token total matched a plain run and only the cost was lower, so the cost saving was steadier than the token saving.

## Where it cost more

In the mail and runner questions one search lands on the right file. The plain agent needed three or four tool calls for the mail question. With the map it did the same search and the same reads, plus one read of the note. Every extra turn re-reads the conversation so far, which is where the extra tokens come from.

The answers were correct in both conditions for the mail and runner questions. In one plain runner run the agent hedged about the job's status; the map runs did not. The merge answers were not checked line by line.

## The fixed cost

On the control question the plugin added about 2,400 tokens to a 63,000-token session: the session primer (780 characters) and the plugin's skills and commands in the system prompt.

## What this does not measure

- **Building and keeping the map.** Seeding a map and updating notes costs tokens too. Here the maps already existed.
- **Edits.** These were read-only questions. The plugin's purpose is that the agent knows a trap before it changes the code, which is about wrong edits avoided, not tokens.
- **Long sessions.** Re-reading notes after a compaction, or a later session that would otherwise explore again, is not measured.
- **Other models and agents.** One model, one agent, one-shot mode.
- **Sample size.** Two runs per cell, two projects, four questions. The direction is clear in each row; the percentages are rough.

## Run it yourself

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
