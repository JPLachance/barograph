# barograph tune: what each switch removes from a request

Measured on Claude Code 2.1.353 (`claude --version`), 2026-12-21, with tool
search on (the default). Each case is one fresh `claude -p "Reply with OK"` session on
`claude-haiku-5-5` in a scratch project, with the switch in that project's
`.claude/settings.local.json` and nothing else changed. Tokens are the first
request's input (input + cache writes + cache reads), compared with a baseline
run of about 33,900 tokens. The same baseline varied by 35 tokens between runs
(a system-prompt line), so differences under about 40 tokens are noise.

claude.ai connectors sometimes connect after the first request is sent: a run
in which an item the switch doesn't touch was missing was repeated.

| Switch (project scope) | Listing line (deferred tool) | Definition (loaded tool) | MCP server instructions | Skill description | Tokens saved on the first request |
|---|---|---|---|---|---|
| `permissions.deny` `mcp__<server>` (a connector, 34 tools) | removed, all 34 | – | **kept** | – | 657 |
| `permissions.deny` `mcp__<server>__<tool>` | removed, that tool | – | kept | – | 17 |
| `deniedMcpServers` `[{"serverName": "<server>"}]` (same connector) | removed, all 34 | – | removed | – | 709 |
| `disabledMcpjsonServers` | not tested: no project `.mcp.json` server to test with | | | | |
| `disableClaudeAiConnectors: true` (4 connectors) | removed, all their tools (and the 3 MCP resource tools when no other server offers resources) | – | removed, all 4 | – | 3,740 |
| `enabledPlugins` `{"<plugin>": false}`, plugin enabled in user scope | **partly**: 8 of the plugin's 13 MCP tools | – | (server had none) | **partly**: 1 of its 4 skills | 440 (same in two runs) |
| `skillOverrides` `{"<personal skill>": "off"}` | – | – | – | removed | 218 |
| `skillOverrides` `"name-only"` | – | – | – | name kept (27 characters), description removed | 210 |
| `skillOverrides` `"user-invocable-only"` | – | – | – | removed (still typeable as `/name`) | 220 |
| `permissions.deny` `NotebookEdit` (a deferred built-in) | removed | – | – | – | 6 |
| `permissions.deny` `Write` (a loaded built-in) | – | removed | – | – | 232 |

What follows for advice:

- A deny rule is not useless with tool search on: it removes the tool's listing
  line (deferred) or its definition (loaded). But for a whole MCP server it
  leaves the server's instructions in every request. To remove an unused server
  completely, `deniedMcpServers` is the switch; a deny rule is the switch for
  single tools of a server that is otherwise used.
- `disableClaudeAiConnectors` removes every claude.ai connector at once; to keep
  some, name the others in `deniedMcpServers` (claude.ai connectors are named
  `claude.ai <Name>` there, `mcp__claude_ai_<Name>__` in tool names).
- Turning a plugin off in project scope while it is on in user scope removed
  only part of it in this version. Don't advise it as a full removal; list the
  plugin's cost with "remove it through /plugin" instead, and turn its MCP
  server off with `deniedMcpServers`.
- `skillOverrides` works on personal skills. `user-invocable-only` removes the
  description as completely as `off` while keeping `/name`, so it is the
  switch for a skill that is only ever typed.

`barograph claude tune` (`scripts/claude_tune.py`) recommends only the switches
above. Checked again after it was written: one project's recommended settings
(`deniedMcpServers` for two MCP servers, `disableClaudeAiConnectors`, and
`skillOverrides` `off` for one personal skill) removed exactly the 4 connectors'
tools and instructions, the 3 MCP resource tools and the skill's entry, about
3,960 tokens of the first request, and nothing else; `deniedMcpServers` for one
connector alone removed its 8 listing lines and its instructions (about 1,760
tokens). Some MCP servers load only in interactive sessions, not with `claude -p`,
so a probe cannot show their removal.

## Session-file formats phase 1 parses

- `api-request` lines carry `shapeHash`; the matching `api-request-shape` line
  has `shape.system` (text blocks) and `shape.tools`. A tool with
  `"defer_loading": true` is a placeholder (its definition isn't sent); the key is
  absent, not `false`, on loaded tools.
- `deferred_tools_delta` attachments: `addedNames[i]` with listing line
  `addedLines[i]`; also `removedNames`, `readdedNames`, `surfacedNames` and
  `surfacedDefinitions` (`name`, `definition`, `listing`).
- `mcp_instructions_delta` attachments: `addedNames[i]` (the server as
  configured, such as `claude.ai Gmail` or `plugin:<plugin>:<server>`) with
  `addedBlocks[i]`; also `removedNames`.
- `skill_listing` attachments: `names` (in listing order), `digests` (one per
  name), `skillCount`, `isInitial` and `content`, the rendered text. Each
  skill's entry in `content` starts at a line beginning `- <name>: `, or
  `- <name> (<other name>): ` when a skill is listed under two names, and runs
  to the start of the next entry (descriptions can span lines). With
  `name-only` the entry is `- <name>` alone.
- `agent_listing_delta` attachments: `addedTypes[i]` with `addedLines[i]`.
