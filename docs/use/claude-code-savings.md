# Use fewer Claude Code tokens

barograph finds what you can change in your Claude Code setup, from your own sessions. First,
[turn on the recording](claude-code.md).

There are two ways: let Claude propose the changes, or use the commands yourself. In both,
nothing changes until you say yes.

## Let Claude do it

Start a new Claude Code session and say:

> Optimize my Claude Code setup.

Claude reads barograph's measurements and proposes a few changes. Each one has its reason, its
command and how to undo it. A week later, ask *Did it work?*

## Do it yourself

### 1. See what you do not use

```bash
barograph claude tune
```

For each project, the report lists the MCP servers, connectors and skills that are in every
request but that Claude never used. It also gives their cost and the setting that removes each
one. This command only reads.

### 2. Switch it off

First close the Claude Code sessions of the projects that you want to change. barograph leaves a
project alone while a session runs in it, or if its folder no longer exists.

```bash
barograph claude tune apply
```

This writes nothing. It shows the changes that it can make, and a code for them. To make exactly
these changes, run it again with the code:

```bash
barograph claude tune apply --yes --plan CODE
```

The changes go in each project's `.claude/settings.local.json`.

### 3. Check, and undo if necessary

After a week, run `barograph claude tune` again. It checks each change, and tells you if you
should undo one. To undo change `c1`:

```bash
barograph claude tune revert c1 --yes
```

To keep something that the report wants to remove, run `barograph claude tune pin NAME`.

## Test a cheaper model or a lower effort

A lower setting can cost less, or give worse work. An *experiment* compares two values on your
own sessions:

```bash
barograph claude tune experiment start --project shop effortLevel=low --yes
```

barograph then changes the value at the end of each session, so your sessions alternate.
`barograph claude tune` compares the cost, and signs of worse work such as tool errors and
interruptions. It gives no result before each value has 10 sessions.

To end experiment `c2` and keep the new value (`b`), or the usual one (`a`):

```bash
barograph claude tune experiment stop c2 --keep b --yes
```

## Shorten a skill's description

Claude reads the description of each skill in every request.

```bash
barograph claude tune trim
```

This lists the skills in `~/.claude/skills` that Claude used. The column *worth it* says if a
shorter description saves enough. To get one:

```bash
barograph claude tune trim --skill NAME --yes
```

**This uses tokens, and sends some of your past prompts to Claude again.** Claude writes the
description. Then barograph replays the prompts, to check that the skill still starts when it
should. It runs only if you save at least ten times what the check costs. You copy the result
into the skill yourself.

## See the context size while you work

```bash
barograph claude statusline
```

This prints a setting to add to `~/.claude/settings.json`. Claude Code then shows a line such
as:

```text
context 142k of 1.0M · cache 1h: 37 min left
```

The *cache* makes it cheaper to read the conversation again. When its time is over, the next
message costs more. The line uses no tokens.

Every option is in [Commands](../reference/commands.md#barograph-claude-tune).
