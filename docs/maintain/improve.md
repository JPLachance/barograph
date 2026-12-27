# How barograph improves

barograph looks for its own problems. Scheduled tasks in Claude Code, on Anthropic's servers, each
look at one subject, and propose at most one change. The maintainer reviews and merges each change.

```text
measure ──▶ select one problem ──▶ fix and prove it ──▶ ask, then test on a Mac ──▶ the maintainer reviews
   ▲                                                                                           │
   └─────────────────── reviews become new checks, so a mistake occurs once ◀──────────────────┘
```

## The tasks

Each task has a page that says what to do. To change a task, change its page in a pull request: the next
run uses it.

| Task | How often | What it does |
|---|---|---|
| [targets](../../.claude/skills/improve/tasks/targets.md) | When the maintainer starts it | Keeps CI fast and barograph light |
| [bugs](../../.claude/skills/improve/tasks/bugs.md) | Each week | Attacks one part with damaged input |
| [docs](../../.claude/skills/improve/tasks/docs.md) | Each week | Finds sentences that are no longer true |
| [simplify](../../.claude/skills/improve/tasks/simplify.md) | Two times each month | Removes code that nothing uses |
| [learn](../../.claude/skills/improve/tasks/learn.md) | When the maintainer starts it | Changes repeated review comments into checks |
| [security](../../.claude/skills/improve/tasks/security.md) | Each month | Attacks one part of the threat model |
| [skills](../../.claude/skills/improve/tasks/skills.md) | Each month | Asks the skills real questions, and grades the answers |
| [next](../../.claude/skills/improve/tasks/next.md) | Each month | Proposes one bigger idea, and changes nothing |

[The rules for all tasks](../../.claude/skills/improve/SKILL.md) limit what they can do. They never use the maintainer's
Mac, and they never open a pull request: a conversation that the maintainer starts reads the change, tests it on the
Mac after a yes, and opens it. If two of their changes wait for the maintainer, the tasks start nothing new.

No scheduled task has access to this repository on GitHub: each clones it like anybody. *targets* and *learn* need
that access to read the checks and the reviews, so they have no schedule.

You can also run one by hand. In Claude Code, write: *Use the improve skill to do the bugs task.*

## The targets

`scripts/tests/scorecard.py` contains the targets, and fails if barograph misses one.

```bash
python3 -I scripts/tests/scorecard.py          # CI. It needs GitHub's command, gh.
python3 -I scripts/tests/scorecard.py --mac    # what barograph costs on this Mac, over seven days
```

The targets for the Mac follow [what we tell users](../explain/costs.md). If you change one, change the other.

## Pause or change the schedule

The schedule is in the maintainer's Claude account, not in this repository. Open
[claude.ai/code/routines](https://claude.ai/code/routines) to pause a task, run it now, or read its last runs.
A schedule contains only the name of its task and where to report.
