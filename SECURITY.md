# Security policy

barograph records the history of every process on a Mac, and can run a component
as root. We treat a flaw that exposes that history, or that leads to root, as
the most serious kind of bug.

## Reporting a vulnerability

**Do not open a public issue.** Report privately through GitHub:
**Security → Report a vulnerability** on this repository (private vulnerability
reporting). Include the version or commit, your macOS version, and the steps
to reproduce.

The same private channel takes [Code of Conduct](CODE_OF_CONDUCT.md#enforcement)
reports: start the title with "Code of Conduct".

What to expect:

| | |
|---|---|
| Acknowledgement | within 3 business days |
| First assessment (severity, affected versions) | within 7 days |
| Fix for critical and high severity | within 30 days, sooner when exploited |
| Disclosure | coordinated with you; credit given unless you decline |

We will not take legal action against good-faith research that respects
users' privacy, avoids harm to data and systems you do not own, and gives us
reasonable time to fix before disclosure.

## Supported versions

Only the latest release, and `main`, receive security fixes. barograph installs
VictoriaMetrics, Telegraf and Grafana from Homebrew; their vulnerabilities are
fixed upstream. Keep them current with `brew upgrade` and run `barograph doctor`,
which warns when an update is waiting.

## Scope

In scope: this repository's scripts, configuration, dashboards and exporter,
and the way they configure the third-party components. For example:

- another local account, a web page, or a program without root reading or
  changing the recorded history, or reaching Grafana or VictoriaMetrics;
- privilege escalation through the root exporter or the scripts run with sudo;
- secrets (the VictoriaMetrics password, the Claude Code OTLP token) exposed on
  the command line, in logs or in files other accounts can read;
- `barograph claude` redirecting or breaking a company's Claude Code telemetry,
  or keeping personal data or content from Claude Code;
- data leaving the Mac.

Out of scope: vulnerabilities inside VictoriaMetrics, Telegraf, Grafana or
macOS themselves (report them upstream; tell us if barograph makes them worse),
and attacks that need root or the user's own account already, beyond the
escalation paths above. See [docs/security/THREAT-MODEL.md](docs/security/THREAT-MODEL.md).

## Security design in brief

- Every service listens on `127.0.0.1` only. VictoriaMetrics needs a random
  password, sends no CORS headers, and keeps its admin endpoints behind a
  second key that no client holds. Grafana refuses foreign `Host` headers (DNS
  rebinding), has no usable admin account, no snapshots or public dashboards,
  no plugin installs, and a strict Content-Security-Policy.
- Secrets live in `0600` files and never appear in `ps`.
- The root exporter runs a root-owned copy of the binary in a root-owned
  folder chain, validates every value it writes into its plist, and copies
  the password by value after checking it.
- The exporter has no third-party dependencies, refuses push targets off the
  Mac and redirects, and bounds memory and series counts from untrusted
  process names.
- Claude Code usage is opt-in. Its receiver accepts only Claude Code's binary
  format, with a token, under its own host name; it never takes over a
  company's Claude Code telemetry (it reads session files instead) and keeps
  numbers only.
- `barograph doctor` probes a running install the way an attacker would.
- CI fails if any of these measures is removed
  (`scripts/tests/security-invariants.sh`, with a mutation test that proves it
  notices each removal), and runs an end-to-end test against a real stack.

## Verifying a release

Release binaries are built by GitHub Actions from a tag and carry signed SLSA
build provenance and an SBOM attestation:

```bash
gh attestation verify barograph-exporter-vX.Y.Z-macos-universal.tar.gz --repo JPLachance/barograph
shasum -a 256 -c SHA256SUMS
```

`sudo scripts/install-root-exporter.sh` prints the SHA-256 of the binary it
installs as root, so you can compare it with one you verified.
