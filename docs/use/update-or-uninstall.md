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
| Remove barograph and **keep** your data | `~/barograph/scripts/uninstall.sh` |
| Remove barograph and **delete** your data and logs | `~/barograph/scripts/uninstall.sh --purge` |

If you use the [root exporter](root-exporter.md), put `sudo` before the command. Without `sudo`,
the root exporter stays and continues to run. To remove only the root exporter, see [Remove
it](root-exporter.md#remove-it).

**You cannot get deleted data back.**

Uninstalling also removes barograph's keys and skills from Claude Code. For your safety,
`--purge` deletes only folders that barograph created. If you moved your data to a folder that
already existed, barograph tells you, and you delete it yourself.

Homebrew's programs and the code stay. Remove them if you do not need them, but only after the
root exporter is gone: its uninstaller is in this folder.

```bash
brew uninstall victoriametrics telegraf grafana
rm -rf ~/barograph
```
