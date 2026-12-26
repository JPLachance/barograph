# Update or uninstall

## Update barograph

```bash
git -C ~/barograph pull
barograph install
```

This restarts barograph and keeps your data and settings. If you use the [root
exporter](root-exporter.md), also run:

```bash
sudo ~/barograph/scripts/install-root-exporter.sh
```

The [changelog](../../CHANGELOG.md) tells you what is new.

## Update the programs that barograph uses

`barograph doctor` warns you when an update is ready. To install it:

```bash
brew upgrade victoriametrics telegraf grafana && barograph install
```

## Uninstall barograph

Select one:

| What you want | Command |
|---|---|
| Stop barograph and **keep** your data | `~/barograph/scripts/uninstall.sh` |
| Stop barograph and **delete** your data and logs | `~/barograph/scripts/uninstall.sh --purge` |
| The same, and also remove the root exporter | `sudo ~/barograph/scripts/uninstall.sh --purge` |
| Remove **only** the root exporter | `sudo ~/barograph/scripts/uninstall.sh --root-only` |

**You cannot get deleted data back.**

Uninstalling also removes barograph's keys and skills from Claude Code. For your safety,
`--purge` deletes only folders that barograph created. If you moved your data to a folder that
already existed, barograph tells you, and you delete it yourself.

Two things stay. Remove them if you do not need them:

```bash
brew uninstall victoriametrics telegraf grafana
rm -rf ~/barograph
```
