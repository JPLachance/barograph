# Ask an AI agent about your Mac

An AI agent that runs on your Mac, such as Claude Code, can read barograph's history and answer
in plain words. For example:

- *How has my Mac been the past 48 hours? Should I change anything?*
- *What made it busy yesterday at 3 pm?*
- *Does barograph itself use too much?*
- *Where did my Claude Code tokens go this week?*

barograph comes with *skills* that teach the agent how to do this. An [Agent
Skill](https://agentskills.io) is a folder with instructions and scripts.

| Skill | What the agent can do |
|---|---|
| `barograph-health` | Report on your Mac's health, find the cause of a spike, and show where Claude Code tokens go |
| `barograph-optimize` | Propose changes to your Claude Code setup. See [Reduce Claude Code usage](claude-code-savings.md). |

## Give your agent the skill

| Your agent | What to do |
|---|---|
| Claude Code, with [usage recording](claude-code.md) on | Nothing. `barograph claude enable` adds both skills. |
| Claude Code, without it | Run the two commands below. |
| Another agent that supports Agent Skills | Copy `~/barograph/skills/barograph-health` into its skills folder. |
| Another agent that can run commands | Say: *Read ~/barograph/skills/barograph-health/SKILL.md and follow it to check my Mac's health.* |

```bash
mkdir -p ~/.claude/skills
ln -s ~/barograph/skills/barograph-health ~/.claude/skills/barograph-health
```

Then start a new session and ask your question.

The agent must run on your Mac and be able to run commands. A chat app in the cloud cannot reach
barograph.

## Privacy

The skill's scripts only read. The skill tells the agent not to change a setting without your
agreement. But the company that runs the AI model receives what the agent reads, for example the
names of your processes.

## Get the report without an agent

```bash
python3 -I ~/barograph/skills/barograph-health/scripts/health_report.py --hours 48
```
