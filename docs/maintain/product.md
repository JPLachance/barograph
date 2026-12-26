# What barograph is for

Read this before you decide what to build, or which of two solutions is better.

**barograph is the one tool that tells you, and your AI agents, what your Mac is doing: where its
resources go, and what to improve next.**

## Who it is for

A software engineer who uses a Mac all day, often with AI agents that work on it too. They ask
"why was my Mac slow at 3 pm?" some hours after it occurred. They want an answer in one minute, not
a monitoring system to look after.

## What matters most

When two of these disagree, the first one in the list wins.

1. **Private.** The history shows what a person does all day. It stays on their Mac.
2. **Correct.** A wrong number is worse than no number. If we estimate, we say so.
3. **Light.** A tool that measures what uses your Mac must not be the answer. We have
   [targets](improve.md#the-targets).
4. **An answer, not only data.** A chart, a report or a skill must help a person decide what to do.
5. **Easy to start, easy to leave.** One command installs it, and one removes it. [What
   stays](../use/update-or-uninstall.md) is written down.
6. **Small.** Each feature must be worth what it costs to maintain. We prefer to remove one.

## What it does not do

| We do not | Because |
|---|---|
| Send data to a server, or need an account | Privacy comes first. [Why](../adr/0002-keep-everything-on-this-mac.md) |
| Change the Mac, or Claude Code's settings, without a clear yes | We measure and advise. The user decides. |
| Need root | [Why](../adr/0003-make-root-optional.md) |
| Build our own database or charts | Proven tools do it better. [Why](../adr/0001-combine-proven-tools-with-a-native-exporter.md) |
| Let an AI model calculate a number | Programs calculate, agents explain. [Why](../adr/0010-calculate-advice-with-programs.md) |
| Monitor many computers | Other tools do this well. See the [comparison](../explain/compare.md). |

## How it must feel

- The most important number comes first, in words that a person uses.
- A color means something: green is good, and red needs an action.
- A message says what occurred, and the command that repairs it.
- Use macOS's own words and controls.
