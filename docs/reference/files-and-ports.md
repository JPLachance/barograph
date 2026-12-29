# Files and ports

What barograph puts on your Mac, with the [default settings](configuration.md).

## Services

Each service is a *launchd* job: macOS starts it at login and restarts it if it stops (the menu bar
view stays closed if you quit it). All of
them run as you, except the root exporter.

| Service | Program | Listens on |
|---|---|---|
| `dev.barograph.victoriametrics` | VictoriaMetrics, the database | `127.0.0.1:18428` |
| `dev.barograph.grafana` | Grafana, the dashboards | `127.0.0.1:13000` |
| `dev.barograph.telegraf` | Telegraf, which measures the system | Nothing |
| `dev.barograph.exporter` | `barograph-exporter`, which measures processes. It runs as you, or as root with the [root exporter](../use/root-exporter.md). | Nothing |
| `dev.barograph.usage` | `barograph-usage`, for [Claude Code](../use/claude-code.md), if you turned it on | `127.0.0.1:14318` with telemetry, nothing with session files |
| `dev.barograph.menubar` | `barograph-menubar`, the [menu bar view](../use/menu-bar.md), if you turned it on | Nothing |
| `dev.barograph.grafana-idle` | A check every minute that stops Grafana, only in [on-demand mode](../use/small-mac.md) | Nothing |

`127.0.0.1` is the address that a computer uses for itself. Other computers cannot reach it.

## Files

| Path | Content |
|---|---|
| `~/barograph` | The code, where you cloned it. The services use files from this folder, so do not move it. |
| `~/Library/Application Support/barograph` | The data folder |
| … `/victoriametrics` | The recorded history |
| … `/grafana` | Your Grafana dashboards and preferences |
| … `/secrets` | The passwords that barograph created |
| … `/usage` and `/tune` | The state of Claude Code usage and of its changes |
| … `/menubar.json` | The metrics in your menu bar, after you change them |
| … `/widgets/snapshot.json` | What your [desktop widgets](../use/desktop-widgets.md) show. It exists while they are turned on, also when none is on the desktop |
| … `/bin` | The programs that barograph built |
| `~/Library/Containers/dev.barograph.menubar.widget` | A folder that macOS makes for the desktop widgets |
| `~/Library/Logs/barograph` | The logs |
| `~/Library/LaunchAgents/dev.barograph.*.plist` | The services |
| `~/.config/barograph/paths.env` | Where the data and log folders are |
| `barograph`, in Homebrew's `bin` folder | A link to the command |

Only your account can read the data folder, the logs and the services' files.

The root exporter adds:

| Path | Content |
|---|---|
| `/usr/local/libexec/barograph/barograph-exporter` | The program |
| `/Library/LaunchDaemons/dev.barograph.exporter.plist` | The service |
| `/Library/Application Support/barograph/vm-password` | Its copy of the database's password |
| `/Library/Logs/barograph` | Its log |

`barograph claude enable` can also add six keys to `~/.claude/settings.json`, and two links in
`~/.claude/skills`.
