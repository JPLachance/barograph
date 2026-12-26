# Record every process

macOS lets a normal program measure only your own processes. The *root exporter* is an optional
part of barograph that runs with administrator (root) rights. It adds:

- CPU, memory, disk and energy of **every** process, such as `kernel_task` and `WindowServer`;
- the power of the CPU, the GPU and the Neural Engine, and the speed of the CPU cores.

You do not need it to see your own apps.

## Install it

First [install barograph](../../README.md#install). Then:

```bash
sudo ~/barograph/scripts/install-root-exporter.sh
```

macOS asks for your password. To check the result, run `barograph status`. The *coverage* line
must say `all processes + powermetrics (root)`.

> **Security:** `sudo` gives a script full rights on your Mac. Run it only from a copy of
> barograph that you trust. The script copies the program to a folder that only root can
> change, so another program cannot replace it later.
> [The threat model](../security/THREAT-MODEL.md#5-root-installation-sudo-scriptsinstall-root-exportersh)
> has the details.

## Install it again after a change

The root exporter has its own copy of the program, the password and some settings. Run the same
command again after you:

- update barograph;
- change `BAROGRAPH_INTERVAL`, `BAROGRAPH_VM_PORT` or `BAROGRAPH_VAR`.

`barograph status` or `barograph doctor` tells you when the program, the port or the password is
out of date. They do not check the interval.

## Remove it

```bash
sudo ~/barograph/scripts/uninstall.sh --root-only
~/barograph/scripts/install.sh
```

The first command removes the root exporter and keeps your data. The second one starts the
normal exporter again.
