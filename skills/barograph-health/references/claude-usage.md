# Claude Code usage: reading barograph's data and finding what to change

`scripts/claude_report.py` answers "where did the tokens and the money go, and
what should change". Read this before turning its flags into advice. Each flag's
`topic` matches a section under "Levers" below.

## Where the numbers come from

`barograph claude enable` records Claude Code's OpenTelemetry export through
`barograph-usage` on 127.0.0.1 (`source: otlp` in the report's collector).
`barograph claude enable --sessions` reads Claude Code's session files instead
(`source: sessions`), for Macs where a company already collects the telemetry.

- **Cost** is Claude Code's own estimate: list price, unless an organization set
  `modelPricing` in managed settings. On a Pro, Max or Team plan it measures plan
  usage, not a bill, so speak of shares of usage there, not money saved.
- **Cache hit rate** is cacheRead / (input + cacheRead + cacheCreation): the share
  of what the model read that came from the prompt cache. It is the figure Claude
  Code's `/usage` shows as "% of input tokens from cache", but over every request,
  not only the main conversation.
- **Rank by spend, not tokens.** Cache reads dominate token counts but cost a
  twentieth of the input price on Opus and Sonnet 5.5 and later (a tenth on Haiku and older models). `usd_per_million_tokens` is a blend: a model that gets no cache
  reads (Haiku doing short helper requests) looks expensive per token and isn't.
- **Attribution.** `skill`, `plugin` and `mcp_server` name what was active for a
  request. An MCP server's spend is the cost of the requests that consumed one of
  its tool results. Claude Code replaces user-defined agent names with `custom`, and
  user-configured MCP servers or third-party plugins can read `custom` or
  `third-party`; barograph does not turn on `OTEL_LOG_TOOL_DETAILS`, which would
  reveal names but also adds commands and file paths to Claude Code's events.
- **From session files**, cost is known per model and session only. The split by
  source (main, subagent) comes from tokens (`token_share`), and there is no skill,
  plugin or MCP attribution, API latency or time to first token.
- **Output per request is not difficulty.** Most requests in a tool loop end in a
  short tool call, so a few hundred output tokens per request is normal even for
  hard work: don't recommend a smaller model from that number alone.
- **Sessions** are labelled by the first 8 characters of their id, projects by their
  folder name. They stay in the conversation: never put them in an issue or post.
- **Per-session spend** (`spend_in_sessions_usd`) is at most the total: requests
  without a session id count in the total only. When it is higher, the per-session
  split is unreliable for that window (a flag says so); use the totals.
- **Coverage.** `hours_covered` below the window means usage was turned on inside
  it: don't call a week's total low when only a day was recorded.
- **What requests carried** (`context`, `levers`, `tool_costs`, `unused_tools`,
  `servers`) comes from the session files with either source. Each request's
  tokens are exact; how they split between parts (system prompt, tool definitions,
  lists, memory files, your messages, Claude's replies and thinking, tool calls,
  tool results) is estimated from each part's size and scaled to the exact total.
  `split_estimated_within_10pct` says how often the estimate was already that close;
  `requests_seen_whole` below about 0.7 means many requests began before barograph
  did (their missing part is `not_in_session_files`). Dollars use each model's own
  rate in the window (its cost over its priced tokens); tool rows use the window's
  average rate, since tool series carry no model. Cost Claude Code recorded without
  a model (`cost_without_model_usd`) is shared over every priced token; a model with
  cost but no requests seen in the window stays out of the split, so
  `spend_covered_usd` is then below the spend. `tokens_split_share` is the share
  of all reported tokens the split covers: below about 0.8 (a flag says so), the
  dollars by part, lever and tool scale what was split up to the whole spend, so
  quote shares rather than dollars.
- **Levers are upper bounds, and they overlap.** `at_stake_usd` is the spend a
  change acts on, not what it saves: a big tool result in a long conversation counts
  under both "start fresh" and "tool output". Rank advice by it, and say "up to".
- **Priced tokens** weigh each token by its price relative to uncached input of the
  same model: cache reads 0.05 on Opus and Sonnet 5.5 and later, 0.025 on Fable and Mythos 5.1 and later,
  0.1 otherwise (barograph up to 0.2.0 recorded 0.1 for all; the report corrects those), 5-minute cache writes 1.25, 1-hour writes 2, output 5.
- **Always on** for a tool is its definition (when loaded up front), its line in
  the list of tools found on demand, and an MCP server's instructions: paid on every
  request whether Claude calls the tool or not. With tool search on (the default),
  MCP tools and some built-in tools are deferred: only their list line is sent until
  Claude searches for them, so "unused" costs little per tool but adds up per server.
- **Incomplete reports.** When `incomplete` is set, some queries to
  VictoriaMetrics failed and their numbers are missing or too low: say so, and
  draw no conclusion from a zero until a rerun completes.

## Metrics

All are counters (read with `increase()`) unless named otherwise. Prefix
`barograph_claude_`.

| Metric | Labels |
|---|---|
| `tokens_total` | model, source, agent, skill, plugin, mcp_server, mcp_tool, effort, speed, type (input, output, cacheRead, cacheCreation) |
| `cost_usd_total` | the same, without type |
| `session_tokens_total`, `session_cost_usd_total` | model, session, project (and type) |
| `api_requests_total` / `api_errors_total` / `api_refusals_total` | model, source, outcome / model, status / model |
| `api_request_seconds`, `api_ttft_seconds` / `tool_seconds` | histograms (`_bucket`, `le`) by model / by tool |
| `tool_calls_total` | tool, outcome (ok, error) |
| `tool_result_bytes_total`, `tool_input_bytes_total` | tool |
| `tool_decisions_total` | tool, decision (accept, reject), source (config, user, ...) |
| `prompts_total`, `sessions_total` | (none), start_type |
| `compactions_total`, `compaction_tokens_total` | trigger (auto, manual), phase (before, after) |
| `subagent_runs_total`, `subagent_tool_uses_total`, `subagent_seconds_total` | agent |
| `request_tokens_total` | category (what the tokens carried), kind (cache_read, cache_write, cache_rewrite, input, output), model, source |
| `priced_tokens_total` | category, model, source, size (under_50k, 50k_100k, 100k_200k, over_200k: the request's context) |
| `priced_tokens_by_kind_total` | kind, model, source |
| `tool_tokens_total`, `tool_priced_tokens_total` | tool, server (`builtin` or the MCP server), part (definition, listing, instructions, call, result) |
| `tool_offered_total` / `tool_uses_total` | tool, server, state (loaded, deferred) / tool, server: requests that offered the tool / calls Claude made |
| `context_requests_total` | model, source, size, coverage (full, partial, no_shape) |
| `context_estimate_ratio` | histogram: estimated over exact size of a request, before scaling |
| `session_context_tokens` (gauge) | session, project: the latest request's size, while the session is active |
| `collector_info` (gauge) | source, version |
| `series_folded_total` | (none): samples counted under `_other` past the series caps |

Hour by hour, for example spend per model:
`python3 -I <this skill's folder>/scripts/query.py 'sum by (model) (increase(barograph_claude_cost_usd_total[1h]))' --range 48h --step 1h`.

## Levers

Thresholds in the flags are barograph's heuristics, not Anthropic's. A flag says
how much usage a lever applies to, not how much it saves. Sources:
[costs](https://code.claude.com/docs/en/costs),
[prompt caching](https://code.claude.com/docs/en/prompt-caching),
[settings](https://code.claude.com/docs/en/settings-reference),
[environment variables](https://code.claude.com/docs/en/env-vars).

### levers (what requests carried)

The report's `levers` list each change with the dollars it touches. For each:

- **Start fresh between tasks**: `/clear` when switching to unrelated work
  (`/clear <name>`, `/resume` to come back); `/compact <focus>` when one task runs
  long. Past 100k tokens every reply re-reads everything before it.
- **Remove tools and MCP servers never called** (`unused_tools`): each entry's
  `switch` is the exact setting for Claude Code's `settings.json` (`~/.claude`, or
  `$CLAUDE_CONFIG_DIR`; the lever's `how` names the file). An MCP server none of whose
  tools was called is one entry, `"deniedMcpServers": [{"serverName": "<name>"}]`,
  which removes its list entries and its instructions (claude.ai connectors are
  named `claude.ai <Name>` there; check other names in `/mcp`). A
  `permissions.deny` rule `mcp__<server>` removes the list entries but leaves the
  instructions in every request (measured: `references/claude-tune.md`). Single
  unused tools of a server that is used are `permissions.deny` rules
  (`"deny": ["WebFetch", "mcp__github__create_issue"]`). The list stays empty while any request
  in the window was not seen whole (the lever's `why` says how many): one seen in
  part may have called a tool that would look unused. A tool counts as called when
  it was used in the window or its calls are still in the conversations the
  window's requests carried (`called` in `tool_costs`; `uses` 0 then means "called
  before the window"). Core tools (Bash, Read, Edit, Write, Glob, Grep, ToolSearch)
  and the Claude desktop app's own servers (`ccd_...`, the app needs them) are
  never listed. The desktop app names claude.ai connectors by an id; the report
  folds such a server into the `claude_ai_<Name>` server with the same tools, and
  never suggests an id it can't match. A server entry's `what` names a few of its tools, which tells
  which server a name made of an id is. Denying rebuilds the cache once. Check over a week before
  advising: a tool needed once a month still earns its place if it is cheap.
- **Keep big tool output out of the conversation**: see "tool output" below; the
  `tool_costs` rows with the largest `results_usd` say which tools.
- **Avoid cache re-writes**: see "cache" below. `cache_rewrite` is context the
  cache had held, written again.
- **Think less on routine work** and **Pick the model for subagents**: see
  "effort and model" and "subagents" below.
- **Trim always-on instructions**: CLAUDE.md and memory files, the skill and agent
  lists, MCP servers' instructions and Claude Code's reminders ride along in every
  request; uninstall skills, plugins and agents you don't use, and keep CLAUDE.md short.

### cache

A low hit rate or a high cache-write share means the cached prefix keeps changing.
Each of these rebuilds it: switching models (`/model`, and `opusplan` at every
plan-mode toggle), changing effort (except on Fable 5.1+, Opus 5.5, Sonnet 5.5
and Haiku 5.5 with an API key or subscription), toggling fast mode, connecting or
removing an MCP server when tool search is off, denying a whole tool, compaction,
many images, a Claude Code upgrade, and any pause longer than the cache lifetime.

- Pick the model and effort at the start of a session; `/compact` at natural breaks;
  `/rewind` instead of `/compact` to abandon a path (it returns to a cached prefix).
- Cache lifetime: the main conversation gets 1 h on a subscription within plan usage,
  5 min otherwise; subagents get 5 min. `promptCacheTtl` / `subagentPromptCacheTtl`
  (`"5m"` or `"1h"`, Claude Code 2.1.242+) choose it. 1 h writes cost more, so it pays
  only for sessions left idle between 5 and 60 minutes.
- Every new session, and every `claude -p` run, builds its cache from the top: a
  script that runs many one-shot prompts pays that cache write each time.
- `/usage` shows a "Prompt cache (main)" line naming the likely cause of the last miss.

### context

Every request re-sends the whole conversation, so a large context makes every
turn expensive. Automatic compactions mean sessions keep hitting the limit.

- `/clear` between unrelated tasks (`/clear <name>`, then `/resume` to return).
- `/context` shows what fills it. Keep CLAUDE.md under 200 lines and move workflow
  instructions into skills, which load only when used.
- `/compact Focus on ...` at breaks, or a "# Compact instructions" section in
  CLAUDE.md. Specific prompts; plan mode for large tasks; code intelligence plugins
  for typed languages (fewer file reads).

### tool output

Every byte a tool returns stays in the context for the rest of the session.

- A PreToolUse hook can trim output before Claude sees it (the costs page has one
  that keeps the last 100 lines of test runs); delegate log reading and test runs to
  a subagent so only a summary returns; prefer commands that filter (`grep`, `tail`).

### subagents

Each subagent builds its own context and cache; a lower hit rate than the main
conversation is expected.

- Simple subagents: `model: haiku` in the agent's frontmatter; `CLAUDE_CODE_SUBAGENT_MODEL`
  sets the default for all. Agent teams use about 7x the tokens: keep them small,
  Sonnet for teammates.

### effort and model

Thinking is billed as output. Lower `/effort` for simple work; `MAX_THINKING_TOKENS`
caps fixed-budget models. Opus for complex work, Sonnet for well-scoped tasks
(`/model`, or `s` in the picker for this session only).

### fast mode

Fast mode has its own cache: the first time it is turned on in a conversation, the
whole conversation is billed as a cache write at fast-mode prices. Turn it on at the
start of a session, not mid-way.

### mcp

Prefer CLI tools (`gh`, `aws`, `gcloud`) when they exist; disable unused servers in
`/mcp`. Keep tool search on (the default; `ENABLE_TOOL_SEARCH`).

### background

Spend in hours without a prompt comes from: `/loop` and scheduled tasks (`/usage`
lists the heaviest), check-ins on background commands (stop them in `/tasks`),
messages from other sessions (`crossSessionInbound: "hold"`), goal check-ins
(`CLAUDE_CODE_GOAL_CHECKIN_MINUTES=0`), idle compaction (`idleCompaction: false`),
session recaps (`awaySummaryEnabled: false`) and prompt suggestions (Prompt
suggestions off in `/config`, or `CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false`;
mostly cache reads). The figure uses whole clock
hours, so a prompt late in an hour hides that hour's background spend.

### sessions

One session with most of the spend is usually a long one never cleared, or a loop.
Check its `cache_hit_rate` and project, then apply the context and background levers.

### tool errors

Each failed or refused call is a round trip that re-sends the context. Look for a
missing command, or a deny rule, permission mode or hook that keeps refusing the
same call; an allow rule in `/permissions` stops repeated prompts for a safe one.

### api, collector

API errors are retries, rarely a cost lever. `error_rate` is the share of requests that
failed (`api_error` events, which Claude Code logs apart from answered requests);
`responses_cut_short` counts answers whose stream failed or was cancelled, which
Claude Code logs as answered.
Collector flags: run `barograph claude status` and `barograph doctor`.

## Claude Code's own views

`/usage` (session totals, the prompt cache line, and on plans an attribution
breakdown with recommendations; `f` applies some), `/context` and `/insights` read
this Mac's session history. They cover the current session or recent days; barograph
keeps the history and the per-hour view.
