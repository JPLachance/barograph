# Troubleshoot

Start with these two commands. They tell you what is wrong, and often how to fix it.

```bash
barograph status    # is everything running, and does data arrive?
barograph doctor    # is everything protected?
```

## The dashboards and the menu bar

| Problem | What to do |
|---|---|
| The page does not load | Run `barograph`. It starts Grafana if it is stopped. |
| The browser cannot find `mac.localhost` | A VPN or a DNS filter can block the name. Run `BAROGRAPH_HOST=127.0.0.1 barograph install`, then `barograph`. The address is now <http://127.0.0.1:13000>. Before this change, that address sends you back to `mac.localhost`. |
| System processes show no CPU or memory | This is normal without the [root exporter](root-exporter.md). |
| A chart has a gap | Your Mac was asleep, or barograph was stopped. |
| Nothing in the menu bar | [Turn on the menu bar view](menu-bar.md), then allow it in *System Settings > Menu Bar*. If you quit it, it starts again at your next login. |
| The Claude Code dashboard is empty | [Turn on the recording](claude-code.md), then restart your Claude Code sessions. |

## The commands

| Problem | What to do |
|---|---|
| `barograph: command not found` | Run `~/barograph/scripts/install.sh`. |
| `barograph vmui` says that it was removed | Use [Explore in Grafana](query-data.md). The old command let web pages write false data. If you used it before, quit your browser once. |
| `barograph stop` refuses | Grafana stops only in [on-demand mode](small-mac.md). |

## The root exporter

Do this when `status` or `doctor` says that the root exporter is older, uses another port, has
no password or sends no recent samples:

```bash
sudo ~/barograph/scripts/install-root-exporter.sh
```

## Read the logs

`barograph logs` opens the log folder, `~/Library/Logs/barograph`. Each service has one file,
for example `grafana.log`. The root exporter writes to `/Library/Logs/barograph/exporter.log`.

## Ask for help

Ask in [Discussions](https://github.com/JPLachance/barograph/discussions), or [report a
bug](https://github.com/JPLachance/barograph/issues/new/choose). Add the output of
`barograph status` and `barograph doctor`. **These pages are public:** remove what you do not want to show,
and do not paste lists of your processes.
