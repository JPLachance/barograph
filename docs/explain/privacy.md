# Privacy

barograph records what your apps do all day. This page tells you what that includes, where it
goes, and who can see it.

## What is recorded

- The **name** of each process, its app and its account, with its use of CPU, memory, disk and
  energy.
- The state of the Mac: memory, disks, network traffic in total, battery, heat and fans.
- If you turn it on, [Claude Code usage](../use/claude-code.md#what-is-recorded): numbers and
  names only.

barograph does **not** record what you type, window titles, files, the arguments of commands, or
the sites that you visit.

Data is deleted after 30 days, [or the time that you set](../reference/configuration.md).
VictoriaMetrics deletes one full month at a time, so some data stays up to one month longer.

## Where it goes

**Nowhere: it stays on your Mac.** barograph has no account, no cloud service and no telemetry.
It turns off Grafana's usage reports, update checks, news and public sharing.

barograph uses the network only when you install or update it: Homebrew downloads the programs,
and Grafana downloads one of its own plugins when it first starts.

Two things that you start yourself send data to the company that runs the AI model:

- An [AI agent](../use/ask-an-agent.md#privacy) sends what it reads when you ask it about your
  Mac.
- `barograph claude tune trim --skill NAME --yes` sends some of your past prompts to Claude
  again, to test a shorter [skill
  description](../use/claude-code-savings.md#shorten-a-skills-description).

The exporter can also send its values to a database on another computer. barograph never uses this:
you must start the program yourself, with the option `--allow-remote-push`.

## Who can see it

| Who | Can they see your history? |
|---|---|
| Another computer | No. The services listen only on `127.0.0.1`, which only your Mac can reach. |
| A web page in your browser | No. The database needs a password, and Grafana refuses requests that come through another site's name. |
| **Another account on your Mac** | **Yes, in the dashboards**, while you are logged in. They need no login. This account can see process names, resource use and Claude Code usage (project names and costs), and can edit the dashboards. |
| A program that runs as you | Yes. It can read your files, and these are your files. |

If you share your Mac, think about the third line before you install barograph.

## Check it yourself

```bash
barograph doctor
```

This tests your install in the way that a hostile web page or another account would. It changes
nothing.

For the full analysis, read the [threat model](../security/THREAT-MODEL.md). To report a
problem, read [SECURITY.md](../../SECURITY.md).
