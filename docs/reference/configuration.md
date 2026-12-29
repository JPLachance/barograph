# Configuration

To change a setting, put it before `barograph install`:

```bash
BAROGRAPH_RETENTION=90d BAROGRAPH_INTERVAL=30 barograph install
```

This restarts barograph and keeps your data. barograph remembers your settings, so the next
`barograph install` uses them again. To return to a default, set the default value.

## Recording

| Setting | Default | Meaning |
|---|---|---|
| `BAROGRAPH_RETENTION` | `30d` | How long to keep data: a number and `h`, `d`, `w` or `y`. The minimum is `24h`. |
| `BAROGRAPH_INTERVAL` | `10` | Seconds between two measurements, from 1 to 3600. Decimals such as `2.5` are allowed. CPU, load, network and disk space, which Telegraf measures, stay at 10 seconds. |

## Dashboards

| Setting | Default | Meaning |
|---|---|---|
| `BAROGRAPH_GRAFANA_MODE` | `always` | `always`, or `on-demand` to run Grafana only while you use it |
| `BAROGRAPH_GRAFANA_IDLE_MINUTES` | `30` | In `on-demand` mode, how many minutes without use before Grafana stops |
| `BAROGRAPH_HOST` | `mac.localhost` | The name in the dashboards' address. It must end in `.localhost`, or be `127.0.0.1`. |

## Menu bar

| Setting | Default | Meaning |
|---|---|---|
| `BAROGRAPH_MENUBAR` | `off` | `on` shows [metrics in the menu bar](../use/menu-bar.md) |

## Desktop widgets

| Setting | Default | Meaning |
|---|---|---|
| `BAROGRAPH_WIDGETS` | `off` | `on` offers [desktop widgets](../use/desktop-widgets.md). `names` also offers lists of the apps that use the most. Both need `BAROGRAPH_MENUBAR=on` and macOS 14. |

## Ports

Each port must be from 1025 to 65535, and each one must be different.

| Setting | Default | Used by |
|---|---|---|
| `BAROGRAPH_GRAFANA_PORT` | `13000` | Grafana |
| `BAROGRAPH_VM_PORT` | `18428` | VictoriaMetrics, the database |
| `BAROGRAPH_OTLP_PORT` | `14318` | [Claude Code usage](../use/claude-code.md). It cannot be 4317, 4318 or 9464, which other telemetry tools use. |

## Folders

Each one must be a full path, such as `/Users/you/barograph-data`.

| Setting | Default | Meaning |
|---|---|---|
| `BAROGRAPH_VAR` | `~/Library/Application Support/barograph` | Your data. If you change it, barograph starts with no data in the new folder. It does not move the old data. |
| `BAROGRAPH_LOGS` | `~/Library/Logs/barograph` | The logs |
| `BAROGRAPH_CLAUDE_DIR` | `~/.claude` | Claude Code's folder. The first install uses `CLAUDE_CONFIG_DIR` if you set it. To change the folder later, set `BAROGRAPH_CLAUDE_DIR`. |

## Settings that the root exporter needs

If you use the [root exporter](../use/root-exporter.md), install it again after you change
`BAROGRAPH_INTERVAL`, `BAROGRAPH_VM_PORT` or `BAROGRAPH_VAR`.

## Where the settings are saved

The two data and log folders are in `~/.config/barograph/paths.env`. The other settings are in
`install.env`, in the data folder. Use `barograph install` to change them: it checks the values
and applies them.
