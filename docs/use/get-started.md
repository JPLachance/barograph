# First steps

In five minutes, you check that barograph records, and you find which app used your Mac the
most. You need barograph on your Mac: [install it](../../README.md#install) first.

## 1. Check that it records

Run this in Terminal:

```bash
barograph status
```

Each line starts with a green dot (●) when all is well:

```text
Services:
  ● victoriametrics    user agent, running (pid 812)
  ● telegraf           user agent, running (pid 813)
  ● grafana            user agent, running (pid 814)
  ● exporter           user agent, running (pid 815)
  ● claude code        off (barograph claude enable)
Data:
  ● telegraf           last sample 4s ago
  ● exporter           last sample 4s ago
  ● process metrics    last sample 4s ago
  ● coverage           your processes only (run install-root-exporter.sh for all)
  storage            12M on disk

Security: run 'barograph doctor' for a full check.
```

*Services* are the programs that barograph runs. *Data* shows when each one last sent a value. A
red dot? Go to [Troubleshoot](troubleshoot.md).

## 2. Open the dashboards

```bash
barograph
```

Your browser opens the *macOS Overview* dashboard at <http://mac.localhost:13000>. This address
works only on your Mac. You do not need to log in.

## 3. Find what used your Mac

Let barograph record for an hour, or start something heavy now, such as a video export. Then do
these steps:

1. At the top right, select the time range, for example *Last 1 hour*.
2. In *CPU usage*, look for a spike.
3. Look at *Top processes by CPU*, beside it. The largest color at the time of the spike is the
   app that caused it.
4. Drag the pointer across the spike. All the charts zoom to that time.

You have your first answer. The same method works for memory, disk and energy: each chart has a
*Top processes* chart near it.

## Next

- [Find the cause](find-the-cause.md) of a slow or hot Mac, an empty battery or a memory leak.
- [Read the dashboards](read-dashboards.md) tells you which values are a problem, and which only
  look like one.
- By default, macOS lets barograph measure only your own processes. [Record every
  process](root-exporter.md) adds the system's processes.
- [Ask an AI agent](ask-an-agent.md) to read the history for you.
