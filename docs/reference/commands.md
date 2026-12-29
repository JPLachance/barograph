# Commands

`barograph` works from any folder. `barograph help` prints a summary.

| Command | What it does |
|---|---|
| `barograph` | Opens the dashboards. Starts Grafana first if it is stopped. `barograph open` does the same. To open one dashboard, add `overview`, `processes` or `claude`, then a range if you want: `6h`, `24h` (the default), `7d` or `30d`. |
| `barograph start` | Starts Grafana but does not open the browser |
| `barograph stop` | Stops Grafana. Works only in [on-demand mode](../use/small-mac.md). Recording continues. |
| `barograph status` | Shows if each service runs and when data last arrived |
| `barograph doctor` | Tests the protection of your data. Changes nothing. Its exit status is 1 if a check fails. |
| `barograph logs` | Opens the log folder |
| `barograph install` | Builds barograph again, applies the [settings](configuration.md) and restarts it. Keeps your data. |
| `barograph uninstall` | Removes barograph and keeps your data. Options: `--purge`, `--root-only`. See [Update or uninstall](../use/update-or-uninstall.md). |
| `barograph claude` | Records and reduces Claude Code usage. See below. |
| `barograph help` | Lists the commands |

## barograph claude

[Record Claude Code usage](../use/claude-code.md) explains these commands.

| Command | What it does |
|---|---|
| `barograph claude enable` | Starts the recording, and imports past sessions once |
| `barograph claude enable --sessions` | The same, but reads Claude Code's session files. It adds nothing to Claude Code's settings, and removes the keys that barograph added before. |
| `barograph claude status` | Shows the source, and when data last arrived |
| `barograph claude import` | Imports past sessions, or continues an import that stopped |
| `barograph claude disable` | Stops the recording and removes barograph's keys from Claude Code's settings |
| `barograph claude tune` | Finds and makes savings. See below. |
| `barograph claude statusline` | Prints a setting that shows the context size in Claude Code. You add it yourself. |

## barograph claude tune

[Reduce Claude Code usage](../use/claude-code-savings.md) explains these commands.

Commands with `--yes` write nothing without it: they show what they would do. `pin` and `unpin`
write at once.

| Command | What it does |
|---|---|
| `tune [--days N] [--json]` | Reports what each project does not use, and what it costs. Default: 30 days. |
| `tune apply [--days N] [--project NAME] [--everywhere] [--yes]` | Writes that advice in the settings of each project. `--project` limits it to one project; you can repeat it. `--everywhere` also changes your user settings. |
| `tune revert ID [--yes]` | Undoes one change. `--all` in place of the ID undoes all of them. |
| `tune pin ITEM` | Always keeps an item, used or not |
| `tune unpin ITEM` | Lets the report propose the item again |
| `tune experiment start [--days N] --project NAME SETTING=VALUE [--yes]` | Compares a value with the usual one. `SETTING` is `effortLevel` or `model`. |
| `tune experiment stop ID [--keep a\|b] [--yes]` | Ends the experiment. `a` keeps the usual value, `b` keeps the new one. Without `--keep`, the setting is removed. |
| `tune trim [--days N] [--json] [--skill NAME] [--yes]` | Lists the descriptions of your own skills, and what a shorter one saves. With `--skill` and `--yes`, asks Claude for a shorter one, which uses tokens. |

`apply` and `experiment start` print a code with their preview. Add `--plan CODE` to `--yes` to
write only what that preview showed. If barograph refuses a project, it gives the reason,
continues with the others and exits with status 3.

## Scripts

These have no `barograph` command, because they use `sudo` or are for the first install.

| Script | What it does |
|---|---|
| `~/barograph/scripts/install.sh` | Installs barograph. `barograph install` runs the same script. |
| `sudo ~/barograph/scripts/install-root-exporter.sh` | Installs the [root exporter](../use/root-exporter.md) |
| `sudo ~/barograph/scripts/uninstall.sh` | Uninstalls, root exporter included |
