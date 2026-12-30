# License audit: using barograph on company laptops

**Question.** Can employees of a business install and use barograph on their work
Macs, in compliance with the licenses of every component?

**Answer.** Yes, for the intended use: each employee installs unmodified,
publicly available packages on their own laptop and uses them themselves,
locally. Every license involved permits that use, commercial use included, and
none of them imposes an obligation that this use triggers.

**One item needs your organisation's sign-off:** Grafana is licensed under the
**AGPL-3.0**. Using it this way is lawful and triggers no AGPL obligations (see
below), but many companies have an open-source policy that bans or restricts
AGPL software regardless of how it is used. Check your policy or ask your
open-source program office (OSPO) / legal team. If AGPL is not allowed, see
[Without AGPL](#without-agpl).

> This is an engineering review of license terms, not legal advice.

## Scope and method

- **Usage scenario.** Each employee runs `scripts/install.sh` on their own Mac.
  Homebrew downloads the official, unmodified upstream packages; nothing is
  modified, bundled or redistributed by barograph or by the company. All services
  listen on `127.0.0.1` only, and the dashboards are used by that one person.
- **SBOMs.** CycloneDX SBOMs generated with [syft](https://github.com/anchore/syft)
  from the installed binaries (Go build info embedded in every Go binary), with
  licenses looked up on the Go module proxy; plus an SBOM of Grafana's front-end
  dependencies from the `pnpm-lock.yaml` of the exact Grafana release (minified
  browser code cannot be scanned). Files: `*.cdx.json` in this folder.
- **Audit.** `scripts/sbom_audit.py` classifies every package by the most
  restrictive license detected in it. Everything that is not plainly permissive
  was reviewed by hand. The verdicts, with evidence, are in `reviewed.json`, and
  the full per-package table is in `LICENSE-AUDIT-DATA.md`.
- **Reproduce.** `scripts/sbom.sh` regenerates the SBOMs for whatever versions
  are installed and re-runs the audit. It exits non-zero if any package needs
  review and has no verdict.

Versions audited: VictoriaMetrics 1.157.0, Telegraf 1.40.4, Grafana 13.3.2
(+ Prometheus datasource plugin 13.3.2), barograph-exporter 0.1.0, on 2026-12-06.

## Components

| Component | License | Role | Assessment |
|---|---|---|---|
| barograph (scripts, configs, dashboards, exporter) | MIT | this project | OK. No third-party code: the exporter only links Apple system frameworks (Foundation, IOKit, libSystem) that ship with macOS. |
| VictoriaMetrics (single-node) | Apache-2.0 | time-series storage | OK. Only open-source features are used; no VictoriaMetrics Enterprise license is needed. |
| Telegraf | MIT | system metrics collector | OK |
| Grafana | AGPL-3.0-only (some UI/SDK packages Apache-2.0) | dashboards | Lawful, with no obligations for this use (see below); may conflict with company OSS policy. |
| Grafana Prometheus datasource plugin | AGPL-3.0-only | Grafana → VictoriaMetrics connection | Same as Grafana. |
| Homebrew | BSD-2-Clause | package manager | OK (packages keep their own licenses). |
| Xcode Command Line Tools | Apple license | builds the exporter | OK. Apple's SDK license allows building software that runs on Apple platforms. |
| syft | Apache-2.0 | SBOM generation (maintainers only) | OK, not part of the runtime. |

## Dependency findings

3,500 packages across six SBOMs, each classified by the most restrictive
license detected in it:

| SBOM | packages | permissive | permissive + notice file | weak copyleft (MPL/EPL) | share-alike (docs) | no license detected | strong copyleft |
|---|---:|---:|---:|---:|---:|---:|---:|
| VictoriaMetrics | 21 | 19 | 0 | 0 | 0 | 1 | 1 |
| Telegraf | 537 | 470 | 40 | 24 | 1 | 1 | 1 |
| Grafana (server) | 521 | 434 | 34 | 16 | 0 | 33 | 4 |
| Grafana Prometheus plugin | 104 | 89 | 9 | 2 | 0 | 0 | 4 |
| Grafana (browser front-end) | 2,317 | 2,278 | 0 | 1 | 0 | 37 | 1 |
| barograph-exporter | 0 | – | – | – | – | – | – |
| **Total** | **3,500** | **3,290** | **83** | **43** | **1** | **72** | **11** |

**Every package outside the two permissive columns has a recorded verdict:
0 unresolved.** The 11 "strong copyleft" packages break down as Grafana's own
AGPL code (8) plus three false alarms (`modernc.org/libc` in Grafana and in
Telegraf, and `gozstd` in VictoriaMetrics), explained in the next table. The 72 with no
license detected are Grafana's own in-repo packages, the projects' main
modules, and 9 npm packages whose license I read directly from the published
package archives (all MIT, Apache-2.0 or public domain).

The front-end SBOM comes from Grafana's `pnpm-lock.yaml`, which also lists build and
test tools that are not shipped in the browser bundle. So it over-counts, which
errs on the safe side.

### Findings that needed a closer look

| Finding | Where | Verdict |
|---|---|---|
| GPL-2.0 detected in `valyala/gozstd` | VictoriaMetrics | Bundles Zstandard, which is **dual-licensed BSD OR GPL-2.0** (both texts ship with it). Used under BSD. Not a GPL obligation. |
| GPL-2.0 detected in `modernc.org/libc` | Grafana, Telegraf | The GPL file is in a `testdata/` folder; it is **not compiled** into the binary. The library itself is BSD-3-Clause. |
| AGPL-3.0 in `grafana/*` modules | Grafana, plugin | Grafana's own code. Covered by the Grafana assessment. |
| CC-BY-SA-4.0 in `opencontainers/go-digest` | Telegraf | Applies to the **documentation only**; the code is Apache-2.0. |
| MPL-2.0 (HashiCorp libraries, MySQL driver, …) and EPL-2.0 (Eclipse Paho MQTT) | Telegraf, Grafana | **Weak, file-level copyleft.** Obligations apply only when distributing *modified* versions of those files. Not triggered. |
| "Unrecognised" license text next to a permissive license | all | Spot-checked by downloading module sources: Apache `NOTICE` files, SQLite's public-domain dedication, and false matches on source files named `notice.go`. No extra license terms were found. |
| No license detected | Grafana / Telegraf / VictoriaMetrics main modules | Main modules of the projects themselves; their licenses are in the table above. |

## Why the AGPL is not a problem here

The AGPL-3.0 is the GPL-3.0 plus one extra clause (§13) about network use.

1. **Running it is always allowed.** GPL-3.0 §2 (which AGPL inherits) grants
   *"unlimited permission to run the unmodified Program"*, for any purpose,
   commercial use included.
2. **Obligations are triggered by conveying (distributing) the software or by
   modifying it.** Here, each employee downloads the official package from
   Homebrew and runs it unmodified. barograph does not ship Grafana; its installer
   asks Homebrew to install it.
3. **The network clause (§13) only applies to modified versions** that users
   interact with remotely. Grafana is unmodified and listens on `127.0.0.1` for
   one person.
4. **Configuration is not a modification.** barograph supplies `grafana.ini`,
   provisioning files and dashboard JSON; these are inputs to Grafana, not
   changes to its code.

Situations that would need a fresh review:
- Modifying Grafana's source code, or shipping a patched build.
- Exposing Grafana to other people on the network (for example a shared team
  server). Unmodified, this is still allowed, but it changes the analysis.
- Your IT team bundling Grafana into its own internal installer or device-management
  package. Copies made within one organisation are generally not considered
  distribution under the GPL family, but confirm with legal.

## Without AGPL

If company policy rules out AGPL software, the rest of the stack still works:
VictoriaMetrics (Apache-2.0), Telegraf (MIT) and the barograph exporter (MIT) keep
recording everything. For viewing, the options are:
- **VictoriaMetrics' built-in UI (`vmui`)**, at `http://127.0.0.1:8428/vmui`.
  Apache-2.0, included, with ad-hoc queries and graphs but no saved dashboards.
- **[Perses](https://perses.dev)**, an Apache-2.0 dashboard tool (CNCF project)
  that speaks the Prometheus API. It would need the dashboards ported.

## Not license issues, but worth knowing for corporate use

- **Privacy.** The stack records process names, app names and usernames on
  the laptop itself and sends nothing anywhere. If a company deployed it to
  monitor employees centrally, data-protection and works-council rules would
  apply. That is a different use from the one assessed here.
- **Endpoint security.** The optional root exporter installs a launch daemon
  and runs `powermetrics`. Endpoint-security / device-management tools may
  flag or block that. The binary is built locally and is not code-signed by a
  developer ID or notarized.
- **Local access.** Grafana runs without a login on `127.0.0.1`, so any process
  or user on the same Mac can read the dashboards.
