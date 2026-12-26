# See where your Claude Code tokens and money go

If you use [Claude Code](https://code.claude.com), barograph can show where your tokens and
money go: by project, session, model, tool and MCP server. This is off until you turn it on.

## Turn it on

```bash
barograph claude enable
```

Then close and open your Claude Code sessions: a session reads its settings only when it starts.

Open the dashboard *Claude Code: where the tokens go*. It is not empty, because `enable` also
imports your past sessions. To check the state later, run `barograph claude status`.

## Read the dashboard

Read it from the top:

1. **Where the money goes, and what to change.** The table ranks changes by the amount of money
   that each one can affect. It is the most you can save, not a promise.
2. **Context, request by request.** Claude reads the whole conversation again for each reply. A
   line that climbs is a conversation that costs more with each message.
3. **Tools and MCP servers.** Tools that Claude never calls still cost tokens in each request.

The cost is Claude Code's own estimate, at API prices. With a Pro or Max plan, it is not what
you pay. Use it to compare.

Token totals are exact. How a request's tokens divide between its parts is an estimate, and the
dashboard shows how close it is.

**Next:** [reduce your usage](claude-code-savings.md).

## What is recorded

barograph records numbers and names only: tokens, cost, times, and the names of models, tools,
MCP servers, skills and project folders. It does not record prompts, code, file paths, email
addresses or account identifiers.

| Recorded | Not recorded |
|---|---|
| Claude Code in a terminal or an editor | Chats in the Claude app, and Cowork |
| The Code tab of the Claude desktop app, for sessions on this Mac | Cloud sessions |
| | Sessions on another computer, over SSH |

## Where the numbers come from

barograph selects one of two sources for you.

| Source | When | What changes in Claude Code |
|---|---|---|
| **Telemetry**: Claude Code sends its usage to barograph, on your Mac | Nothing else collects Claude Code's telemetry | Six keys in `~/.claude/settings.json` |
| **Session files**: barograph reads the files that Claude Code keeps in `~/.claude/projects` | Your company, your shell or another tool already collects it | Nothing |

Claude Code can send its telemetry to one place only. barograph never takes it from your
company. To always use the session files, run `barograph claude enable --sessions`.

With session files, you do not get response times, and the cost can be late. Claude Code does
not document the format of these files, so an update can change it. `barograph doctor` warns you
if that occurs.

A project's own `.claude/settings.json` can also send telemetry elsewhere. barograph does not
see this.

## Past sessions

The import runs once. It reads the sessions that are still on your Mac: Claude Code deletes them
after 30 days, unless you changed `cleanupPeriodDays`. barograph then keeps them as long as
[your other data](../reference/configuration.md).

Claude Code saves the cost of a session as one total. The import divides it between the
session's requests. Tokens and requests are exact.

If the import stops before the end, run `barograph claude import`. It continues where it stopped
and counts nothing twice.

## Turn it off

```bash
barograph claude disable
```

This removes barograph's keys from Claude Code's settings, and the `barograph-optimize` skill.
The recorded data stays until it is too old.
