# barograph threat model

Reviewed component by component in December 2026, against VictoriaMetrics
1.157, Telegraf 1.40, Grafana 13.3 and macOS 27. Re-review when a component's
major version changes, when a new listener, root code path or network access
is added, or once a year. Section 8 (Claude Code usage, a new listener) was
added in December 2026.

## What we protect

| Asset | Why it matters |
|---|---|
| **Root on the Mac** | The optional exporter runs as root, and two scripts run with sudo. |
| **Process history** (30 days by default) | Every process name, app, owning account and resource use. It shows what someone ran and when: apps, VPNs, security tools, other accounts' activity. Sensitive personal data under GDPR-like rules. |
| **The VictoriaMetrics password** | Read and write access to that history. |
| **Integrity of the history** | People use it to explain incidents ("what ran at 3:14?"); forged or deleted data misleads them. |
| **The promise that nothing leaves the Mac** | A product claim in the README and in [Privacy](../explain/privacy.md). |
| **Claude Code usage history** (opt-in) | Which projects you worked on with Claude Code, when, with which tools, MCP servers and skills, and what it cost. |
| **A company's own Claude Code telemetry** | Many companies collect Claude Code's OpenTelemetry export. barograph must never redirect it, break it or receive the company's credentials. |

## Who attacks

| Adversary | Can do | Realistic? |
|---|---|---|
| **A web page** in the user's browser | Send requests to `127.0.0.1` (CSRF, `no-cors`), read answers when CORS allows it, and use DNS rebinding to become same-origin with a local port. Some browsers have started to ask before public sites reach local addresses (Chrome's Local Network Access); barograph does not rely on that. | **Yes: the main remote threat.** |
| **Another local account** on a shared Mac (family, lab, CI host) | Connect to loopback ports, run `ps`, read world-readable files, start processes with any name, squat a port while a service is down. | Yes |
| **A program running as the user** (malware, a compromised npm or pip package) | Everything the user can do. It cannot be stopped from reading the user's own data, but **must not become root** through barograph. | Yes |
| **A malicious contributor or a compromised dependency or CI action** | Get code into a release, or steal CI credentials. | Yes, once the project is public |
| **The network** | Nothing: no service listens off loopback. Only installs and updates go out (Homebrew, Grafana's bundled plugin). | Low |

Out of scope: an attacker who already has root, and physical access to an
unlocked Mac.

## Data flow and trust boundaries

```text
          browser (web pages = untrusted)                 other local accounts
               │  http://mac.localhost:13000                    │ loopback
   ┌───────────▼───────────┐  basic auth   ┌──────────────────────▼─┐
   │ Grafana (user agent)  │──────────────▶│ VictoriaMetrics        │
   │ anon Editor, no admin │               │ 127.0.0.1:18428        │
   └───────────────────────┘               │ password + admin key   │
                                           └─▲───────────────▲──────┘
                              basic auth     │               │  basic auth (password file)
                       ┌─────────────────────┘               │
                ┌──────┴─────┐                      ┌────────┴──────────────────┐
                │ Telegraf   │                      │ barograph-exporter           │
                │ user agent │                      │ user agent, OR root daemon│◀── untrusted: names and
                └────────────┘                      │ + /usr/bin/powermetrics   │    paths of every process
                                                    └───────────────────────────┘
   ══ root boundary ══  sudo install-root-exporter.sh reads the user-writable checkout and install.env
```

Claude Code usage, after `barograph claude enable` (one source per Mac):

```text
   Claude Code ──OTLP http/protobuf, x-barograph-token──▶ barograph-usage ──basic auth──▶ VictoriaMetrics
   (settings.json: 6 keys)                                user agent, 127.0.0.1:14318
   ── or, where another setup collects that export ──
   ~/.claude/projects/*.jsonl ──read only──▶ barograph-usage (no listener, no Claude Code setting changed)
```

## Component by component

Status: **fixed** = changed in this review and guarded by tests;
**accepted** = residual risk, documented; **follow-up** = recommended next.

### 1. VictoriaMetrics (storage, `127.0.0.1:18428`)

| # | Threat | Before | Now |
|---|---|---|---|
| V1 | A web page reads the whole history: `Access-Control-Allow-Origin: *` on the query API, no auth | Confirmed on a live install | **fixed**: `-http.disableCORS`, and a random password (`-httpAuth.*`, from a `0600` file) |
| V2 | A web page or local account **writes fake metrics** (no-cors POST to `/api/v1/import/*`, `/write`) | Open | **fixed**: password |
| V3 | A web page **deletes the history** (`POST /api/v1/admin/tsdb/delete_series`) | Open | **fixed**: password, plus `-deleteAuthKey` with a second key no client holds |
| V4 | `/debug/pprof`, `/flags`, `/metrics`, `/snapshot/*`, force merge and cache reset are open (information leak, disk fill, CPU) | Open | **fixed**: one admin key on all of them, except the cache reset, which has a key of its own: the import of past sessions sends it (O16), and it opens nothing else (CodeRabbit Deep Scan, 2026-12) |
| V5 | DNS rebinding to `:18428` | Open | **fixed**: the attacker does not know the password |
| V6 | Disk fill from a flood of process names (high cardinality) | Unbounded | **fixed**: `-storage.maxHourlySeries` and `-storage.maxDailySeries`, plus the exporter's cap (E4) |
| V7 | Another account squats `127.0.0.1:18428` while VictoriaMetrics is down and receives pushes, including the password (and, during an import, the cache-reset key, which only empties a cache; never the admin key) | Possible | **accepted**: needs a local account and timing. **follow-up**: Unix-socket listener (`-httpListenAddr=unix:…`) once Grafana can use one |
| V8 | VictoriaMetrics CVEs | Homebrew, unpinned | **accepted**: fixes arrive fast; `barograph doctor` warns when an update waits |
| V9 | **CSRF through a logged-in browser**: once the browser holds VictoriaMetrics' password (Basic auth, from `barograph vmui`), any web page can make it POST forged samples to `/api/v1/import/*` (security review, 2026-12) | Confirmed by review | **fixed**: `barograph vmui` removed; Grafana queries VictoriaMetrics server-side, so the browser never holds the password. Residual: VictoriaMetrics still serves `/vmui`, and a user who logs in to it by hand recreates the risk |

### 2. Grafana (UI, `127.0.0.1:13000`)

| # | Threat | Before | Now |
|---|---|---|---|
| G1 | **`admin:admin` works** over HTTP basic auth (the login form was hidden, the account was not). Any local program or rebinding page becomes Grafana Admin: new data sources (SSRF), settings, users | Confirmed on a live install | **fixed**: `[auth.basic] enabled=false`, `disable_initial_admin_creation`, and `install.sh` sets a random admin password nobody is told |
| G2 | **DNS rebinding**: a page served under the attacker's hostname reaches Grafana as same-origin and reads every dashboard. Grafana answered `Host: evil.example` with 200 | Confirmed | **fixed**: `enforce_domain = true` (301 to `mac.localhost`); `127.0.0.1` still works |
| G3 | **One click publishes data** to `snapshots.raintank.io`, contradicting "no cloud" | Confirmed (`externalEnabled: true`) | **fixed**: snapshots, public dashboards and cloud migration are off |
| G4 | Injected script exfiltrates data (a Grafana XSS, e.g. through a process name rendered in a panel) | No CSP | **fixed**: CSP with no third-party hosts, `img-src 'self'`, `frame-ancestors 'none'` |
| G5 | Plugins installed from the UI run as the user | Admin only, but admin was reachable (G1) | **fixed**: `plugin_admin_enabled = false` |
| G6 | SSRF through a new data source | Admin only | **configured**: `data_source_proxy_whitelist` pins VictoriaMetrics. Defence in depth behind G1; not probed, because no account can add a data source |
| G7 | Anonymous Editor: any local account can read dashboards and edit them | By design | **accepted** on single-user Macs ([Privacy](../explain/privacy.md) says so). **follow-up**: `BAROGRAPH_GRAFANA_AUTH=login` for shared Macs |
| G8 | Version disclosure helps exploit targeting | Shown | **fixed**: `hide_version` |
| G9 | Grafana CVEs (frequent, AGPL, large surface) | Homebrew | **accepted**: smallest feature set; doctor warns on updates |
| G10 | **Grafana's `/metrics` is open**: it shows the exact version (bypassing G8) and when the dashboards are in use. Grafana serves it before the `enforce_domain` Host check, so any local account and any web page (DNS rebinding) can read it (issue 7) | Open, no login | **fixed**: `[metrics] enabled = false`. On-demand mode needs it for `grafana-idle.sh`, so there it requires a password that Grafana reads from `secrets/grafana-metrics-password` (`$__file{}`, never in the plist) and `grafana-idle.sh` sends from `grafana.netrc`. `barograph doctor` checks it |

### 3. Telegraf (system metrics)

| # | Threat | Now |
|---|---|---|
| T1 | Cannot write once VictoriaMetrics requires a password | **fixed**: `username`/`password` from the environment (plist `0600`) |
| T2 | The password in Telegraf's environment | **accepted**: only the user and root can read another process's environment on macOS |
| T3 | Telegraf has no listener in this config | n/a: keep it so (no `inputs.http_listener*`) |
| T4 | Non-strict environment handling puts an environment value into a non-string setting, where it can change the config's structure | **fixed**: the plist starts Telegraf with `--strict-env-handling`, which only substitutes into strings (the config uses only `BAROGRAPH_VM_PORT` in a URL and `BAROGRAPH_VM_PASSWORD`); no file may pass `--non-strict-env-handling` |

### 4. barograph-exporter (Swift; user agent or **root daemon**)

| # | Threat | Now |
|---|---|---|
| E1 | **Untrusted strings**: every process's path and name (any account, as root) become label values. Newlines, `\r`, ANSI escapes, U+2028, huge names | **fixed**: escaping, control characters replaced, 256-character cap; unit tests |
| E2 | Push target off the Mac (typo, tampered plist), redirects, system proxies carrying the password and history | **fixed**: loopback only unless `--allow-remote-push`; no credentials in URLs; redirects refused; proxies ignored; unit tests |
| E3 | The password on the command line (`ps` shows argv to every account) | **fixed**: `--push-password-file`, which must be a regular file owned by the effective user, mode `0600`; unit tests |
| E4 | Memory or cardinality blow-up from millions of process names | **fixed**: at most 3,000 keys a sample, and names not seen in the last hour admitted at most 1,000 an hour (burst 1,000), so fresh names every sample cannot exhaust VictoriaMetrics' 100,000 hourly series limit; the rest folded into `_other`; 64 MiB push buffer |
| E4b | The key cap applied only after every process was read and every key sorted, so the work per sample was bounded only by the host's process limit (security review, 2026-12) | **fixed**: at most 4,096 processes read a sample (one account may run 10,666); zombies (exited, unreaped, listed after the kernel) are dropped first and the newest live processes are left out, so neither a flood nor zombies push out what was already running; `barograph_exporter_processes_not_scanned` counts the rest |
| E5 | `powermetrics` output with no separator grows memory as root | **fixed**: 16 MiB cap |
| E6 | Third-party code in a root binary | **fixed**: no dependencies, enforced in CI |
| E7 | Memory-safety bugs | Swift; the remaining `unsafe` calls are libproc and sysctl buffers sized from the API. **follow-up**: fuzz `MetricSink` and the powermetrics parser |

### 5. Root installation (`sudo scripts/install-root-exporter.sh`)

| # | Threat | Now |
|---|---|---|
| R1 | **Plist injection as root**: `BAROGRAPH_INTERVAL` and `BAROGRAPH_VM_PORT` from the user-writable `install.env` went unescaped into `/Library/LaunchDaemons/…plist`, so a program running as the user could add launchd keys or arguments to a root job | **fixed**: strict validation and XML escaping; tests with hostile values |
| R1b | **Escaping silently disabled by bash 5.2+**: with `patsub_replacement` (on by default since bash 5.2), `${s//</&lt;}` inserts the matched `<` again, so `xml_escape` let markup through. It hit every Mac whose `PATH` puts Homebrew's bash before `/bin/bash` (the scripts use `#!/usr/bin/env bash`). Found by `common-test.sh` on CI's Linux runner | **fixed**: the option is turned off inside `xml_escape`; guarded by an invariant and a mutation |
| R2 | The password copied from a path the user controls: a symlink could make root copy, then send, another file | **fixed**: copied by value after checking it is 48 hex digits, from a regular file owned by the sudo user |
| R3 | Root binary in a folder another account controls (Intel Homebrew owns parts of `/usr/local`) | **fixed**: every parent folder must be root-owned and not writable by others, or the install stops |
| R4 | A checkout writable by other accounts runs as root | **fixed**: refused if any script or the binary is group- or world-writable |
| R5 | **sudo runs a script, and installs a binary, that the user's account can change**: malware running as the user can wait for `sudo` | **accepted, inherent to "clone and run"**; documented in the script and SECURITY.md, and the SHA-256 is printed. **follow-up**: signed, notarized `.pkg` or a Homebrew formula with a root-owned install, so root never reads a user-writable file |
| R6 | Environment variables passed through sudo | **fixed**: all `BAROGRAPH_*` are unset as root |
| R7 | The daemon runs with full root | **accepted**: `proc_pid_rusage` of other users and `powermetrics` need root. **follow-up**: a `sandbox-exec` profile (no file writes, network only to loopback), tested on each macOS release |
| R8 | **PATH from the caller**: `install-root-exporter.sh` and `uninstall.sh` started through `/usr/bin/env bash` and ran tools found through the PATH that sudo keeps, which any program running as the user can change (security review, 2026-12) | **fixed**: `#!/bin/bash` and `PATH=/usr/bin:/bin:/usr/sbin:/sbin`; invariant for every script that checks `EUID -eq 0` |
| R9 | **ACLs**: the root-path checks read only owner and mode bits; a macOS ACL can let another account replace a file that looks root-only (security review, 2026-12) | **fixed**: `acl_writers` rejects allow entries granting write, append, delete, add or permission changes to anyone but root (or the sudo user, for the checkout); used by `root_owned_chain`, the checkout checks and `doctor`; its folders' ACLs are dropped before writing; the binary, password and plist are written as new files (an old open descriptor keeps no access), then `chmod -N`; any ACL entry for another account on `/Library/LaunchDaemons` is refused |

### 6. User scripts and files

| # | Threat | Now |
|---|---|---|
| S1 | History, logs and plists readable by other accounts when `BAROGRAPH_VAR` is moved outside `~/Library` (folders were `755`) | **fixed**: `umask 077`, folders `700`, files and plists `600`, existing installs tightened. An ACL inherited from a parent folder survives both `umask` and `chmod` (CodeRabbit Deep Scan, 2026-12): `install.sh` drops ACLs from the data, log and secrets folders before it writes in them, and from each secret and plist (plists are written in a private folder, then renamed into place); `doctor` reports any that opens one to another account; tests use a real ACL. **accepted**: a password another account may already have read is not replaced |
| S2 | `grafana-idle.sh` executed its state file as shell | **fixed**: parsed as two numbers |
| S3 | `uninstall --purge` ran `rm -rf` on paths from the environment, also as root | **fixed**: only folders inside `$HOME`; environment ignored as root |
| S4 | `install.env` used to override other variables | **checked**: allow-list read; tests confirm nothing else is set and nothing runs |
| S5 | The password on curl's command line | **fixed**: `--netrc-file`; CI forbids `curl -u` |
| S6 | `uninstall --purge` deleted any folder under the home folder that `BAROGRAPH_VAR`/`BAROGRAPH_LOGS` named, including the home folder itself (`BAROGRAPH_VAR=~/`) or a shared folder such as `~/Library/Logs` | **fixed**: links resolved, the folder must be strictly inside the home folder and be a default barograph folder or carry the marker `install.sh` writes into folders it creates; under sudo the deletion runs as the user; tests cover each case |
| S7 | `~/.config/barograph/paths.env` (where the folders are) is user-writable and the root installer and uninstaller read it | **accepted**: read with an allow-list (`BAROGRAPH_VAR`, `BAROGRAPH_LOGS`, absolute paths only), never executed. Root only reads the password through it, which must be owned by the user and pass the content check, and `--purge` deletes as the user, so pointing it elsewhere gains nothing the user did not already have |
| S8 | **Proxies from the environment**: `vm_curl` and the health report honored `http_proxy`/`ALL_PROXY`, so a proxy set by any program running as the user received the VictoriaMetrics password (security review, 2026-12) | **fixed**: `curl --noproxy '*'` for every request to this Mac (`local_curl`), a proxy-less opener and a validated port in the health report, which the skill's other scripts (`query.py`, `claude_report.py`) must use; invariant and behaviour test |

### 7. Build, CI and release (supply chain)

| # | Threat | Now |
|---|---|---|
| C1 | A moved or compromised action tag runs in CI | **fixed**: every action pinned to a full commit SHA; Dependabot updates them after a 7-day cooldown |
| C2 | A token with write access stolen from a PR build | **fixed**: `permissions: {}` by default, per job; `persist-credentials: false`; `pull_request_target` forbidden |
| C3 | Workflow injection and misconfiguration | **fixed**: zizmor (pedantic) on every PR; CodeQL for GitHub Actions |
| C4 | Secrets committed | **fixed**: TruffleHog in CI, gitleaks in the pre-commit hook, `.gitignore` |
| C5 | Bugs in the Swift and Python code | **fixed**: CodeQL extended queries through GitHub's default code-scanning setup, weekly and on every PR; the `main` ruleset blocks merging on errors and high-severity alerts |
| C6 | Unverifiable release binaries | **fixed**: built in GitHub Actions from a tag; SLSA build provenance and an SBOM attestation (Sigstore); SHA256SUMS |
| C7 | Unreviewed code reaches `main` | **fixed** (repository settings): a ruleset on `main` requires pull requests, passing checks and Code Owner review, and blocks force pushes and deletion |
| C8 | `scripts/sbom.sh` downloads Grafana's `yarn.lock` | **accepted**: data only, never executed, used for license analysis |
| C9 | **The pre-commit hook ran the staged tests**: a branch from someone else could put code in a test (or in `common.sh`, which a test sources) and have it run on the next commit (security review, 2026-12) | **fixed**: the hook and `security-invariants.sh` are copied from `main` into `.git/barograph-hooks` by `main`'s own installer (`git show-ref --verify -q refs/heads/main && git show refs/heads/main:scripts/install-hooks.sh | bash -s`, so a branch cannot replace the installer either; installed in the common git folder, so worktrees share it); the hook only reads staged files and refuses staged changes to itself until re-installed. The installer and every documented command name `refs/heads/main` in full: Git reads a bare `main` as a tag first, and fetching a contributor's remote could bring in a tag of that name (and `show-ref --verify` first, as without a local `main` a tag named `refs/heads/main` would match) (CodeRabbit Deep Scan, 2026-12). Staged symbolic links are refused before anything opens them, as one to `/dev/zero` hung the hook. Tests that run code are left to CI and `local-ci.sh` |
| C10 | **CodeQL's pull-request job held `security-events: write`** (security review, 2026-12) | **fixed**: removed; CodeQL now runs through GitHub's default setup, which uploads with GitHub's own token outside the repository's workflows; invariant forbids `security-events: write` in any workflow triggered by `pull_request` |
| C11 | **Any pushed `v*` tag publishes a release**; GitHub Free cannot protect tags or require approval on a private repository (security review, 2026-12) | **fixed**: a tag ruleset lets only maintainers create `v*` tags and nobody update or delete them, and the release workflow refuses a tag whose commit is not on `main`. The workflow also runs in the `release` environment, where GitHub waits for the maintainer's approval ([Release](../maintain/release.md#set-up-the-approval)). That approval is a setting on GitHub: until it is there, a tag publishes without a person. Residual: a stolen token that can also approve, or a maintainer's tag on a commit that is older than the approval |
| C12 | **A reviewed prefix approved unrelated packages**: `github.com/grafana/grafana*` also matched `github.com/grafana/grafana-extra` in the license audit (security review, 2026-12) | **fixed**: a prefix covers the package and what is below it (`/`), never a sibling; tests |
| C13 | **A bot approval rests on a policy the branch supplies, or comes before the checks**: CodeRabbit reads a same-repository branch's own `.coderabbit.yaml` and doesn't wait for GitHub Actions (CodeRabbit review, 2026-12) | **mitigated**: automatic approvals are on only while the configuration source is pinned to `main` and global overrides hold the limits; a second ruleset without a bypass list makes the required checks bind admins too; Code Owner review stays required. Steps and what remains: [CODERABBIT.md](CODERABBIT.md) |
| C14 | **A stranger instructs a scheduled task**: the tasks in [How barograph improves](../maintain/improve.md) run without a person, and an AI can obey text that it only had to read | **mitigated**: the tasks read GitHub through `owner_text.py`, which gives them the maintainer's text and only the numbers of what others wrote, so a stranger's issue, comment or pull request does not reach them; tests. The `improve` skill, which invariants guard, also forbids merging, mail and file connectors, and the maintainer's Mac without a yes for that change. They run in their own cloud environment with a short list of allowed hosts, without the maintainer's mail, files or Mac, and without access to this repository on GitHub. A task saves its change in a private place and opens nothing. Residual: some tasks read web pages, and a part of these rules is only instructions. So the maintainer reads each change before the yes, and again before the merge |
| C15 | **A pull request adds a file that runs by itself**: settings and hooks of an AI agent, an editor's tasks, a package's install script. In December 2026, a campaign against 11 open source projects worked without a merge, and one pull request targeted an AI reviewer through `.claude/settings.json` ([OX Security](https://www.ox.security/blog/fork-pull-requests-build-secrets-aws-credentials/)) | **mitigated**: `security-invariants.sh` refuses such files, any other page of agent instructions and characters that a person cannot see. GitHub runs nothing from an outside pull request until the maintainer approves it (**Settings > Actions > General > Require approval for all external contributors**). Residual: a pull request can change the check itself, so the maintainer reads changes to `.github/` and `scripts/tests/` first |
| C16 | **A workflow lets a stranger in**: a trigger that runs with this repository's rights (`pull_request_target`, `issue_comment`, `workflow_run`), a secret, a shared cache, a self-hosted runner, or an AI that reads issues | **fixed**: invariants allow six triggers, GitHub's own runners and the actions in use, and refuse the rest. A checksum refuses any other change to a workflow until someone has looked at it. Only `release.yml`, `scorecard.yml` and `factory.yml`, which no pull request starts, can write, and only `factory.yml` holds a secret (C17) |
| C17 | **A misled scheduled task publishes a hostile change, or steals the key that publishes**: [the gate](../maintain/improve.md#how-a-change-becomes-a-pull-request) opens pull requests that no person has read | **mitigated**: a program without AI publishes, never a task. Its key is in an environment that only `main` can use, in a job that a clock or the maintainer starts, and that job never runs a proposal's code. The robot may write branches and pull requests, not workflows. The `main` rules refuse its merge, and two more rulesets close every tag and every other branch to it. The gate refuses hidden files, links, binary files, big changes and each file that judges a change. CI runs the change with a read-only token and no secret. Residual: a bad line in a normal-looking change, which only the maintainer's review stops, and a proposal's text, which is public before a person reads it. Whoever can change `main` can take the key |

### 8. Claude Code usage (`barograph-usage`, `barograph claude`)

An opt-in user agent with two sources: an OTLP/HTTP receiver on `127.0.0.1:14318`
for Claude Code's OpenTelemetry export, or a reader of Claude Code's session
files. With either source it also reads the session files for what each request
carried (system prompt, tool definitions, history, tool results). It is
barograph's own code (dependency-free Swift), so Telegraf keeps no listener (T3).

| # | Threat | Now |
|---|---|---|
| O1 | **A web page writes fake usage**: a `no-cors` POST to `127.0.0.1:14318` | **fixed**: only `Content-Type: application/x-protobuf` (a form or `text/plain` post gets 415), and only with the `x-barograph-token` header; a page cannot send either without a CORS preflight, and preflights get 405 with no CORS headers |
| O2 | **DNS rebinding** to the receiver | **fixed**: the `Host` header must be `127.0.0.1:<port>` or `localhost:<port>` (421 otherwise), and the page still lacks the token |
| O3 | Another account or program sends fake usage | **fixed** for other accounts: a 48-hex-digit token from a `0600` file, compared in constant time. **accepted** for programs running as you: they can read the token, as they can read Claude Code's own files |
| O4 | The receiver is reachable from the network | **fixed**: bound to `127.0.0.1` by a constant, with no setting to change it; `barograph doctor` checks |
| O5 | One client exhausts memory or threads: huge or chunked bodies, slow clients, connection floods, compression bombs, malformed protobuf | **fixed**: `Content-Length` required, 4 MiB body, 16 KiB of headers, 10 s per connection, 16 connections, no compression; a bounds-checked protobuf decoder that refuses rather than guesses, and refuses a request that decodes into more than 100,000 items (an empty submessage is 2 bytes on the wire and a hundred or more once decoded); fuzz-style tests with random bytes and mutations |
| O6 | Cardinality from names Claude Code or a sender chooses (tools, MCP servers, skills, models, session ids) | **fixed**: labels cleaned (control characters, 128 characters), 2,000 series per metric, 200 new sessions a day, series idle for 24 h dropped, the rest folded into `_other`; VictoriaMetrics' own limits behind it (V6) |
| O7 | **Personal data and content kept for 30 days**: Claude Code's events carry your email, account and organization ids, prompt ids and, when its `OTEL_LOG_*` options are on, prompts, tool parameters and file paths. Session files hold whole conversations | **fixed**: a label allow-list (model, query source, agent, skill, plugin, MCP server and tool names, effort, speed, tool name, outcome, status); session ids cut to 8 characters; projects named by their `~/.claude/projects` folder without your home folder; events become counters and histograms, and no text is stored; an invariant forbids personal attribute names; tests plant fake secrets and check they never appear |
| O8 | **Taking a company's telemetry**: Claude Code sends its export to one destination, and a value in `settings.json` wins over the shell, so writing barograph's endpoint there would silently cut a company collector configured in the shell off. Splitting signals would send the company's `OTEL_EXPORTER_OTLP_HEADERS` to barograph | **fixed**: `barograph claude enable` detects managed settings (file, drop-ins, MDM profile, the cached server-managed settings), the shell's and launchd's environments, and telemetry keys in `settings.json` it did not write; then it changes no setting and reads the session files instead. `install` and `doctor` warn when such a setup appears after the fact. One exception, guarded by an invariant: an environment whose only telemetry key is `CLAUDE_CODE_ENABLE_TELEMETRY=1` while `settings.json` already points at barograph is not counted, because Claude Code passes that key from barograph's own settings to the commands it runs, and on its own it names no exporter or endpoint. **accepted**: a project's `.claude/settings.json`, or a launcher such as a managed Claude Desktop, can configure telemetry where barograph does not look; managed settings then remove barograph's endpoint, so the company keeps its data and barograph misses it |
| O9 | Editing Claude Code's settings corrupts them or leaks the token | **fixed**: six keys only, in a Claude Code folder inside your home folder; the token passed on standard input, never argv; refused for links (a dotfiles repository could publish the token), files of another account and invalid JSON; written atomically, mode `0600`, after a one-time backup; `disable` removes only keys that still hold barograph's values, and always takes its token back; when the file changes while `enable` or `disable` reads or writes it, nothing is written, so another tool's setup is not overwritten; `uninstall` removes them as you, never as root. **accepted**: a write that lands between the last check and the atomic rename (well under a millisecond) can still be lost, because POSIX has no compare-and-swap rename and Claude Code and other tools take no lock on the file |
| O10 | The session-file reader follows a planted link, reads another account's files, or chokes on a huge line or a format change | **fixed**: `O_NOFOLLOW`, regular files owned by you, 16 MiB lines, bounded reads per scan, at most 50,000 files; lines it does not recognize are counted and never guessed (`doctor` warns); its offsets are saved atomically, mode `0600` |
| O11 | The agent runs as root, or pushes off the Mac | **fixed**: it refuses root; its push target must be loopback (no `--allow-remote-push`); it reuses the exporter's push (E2) and password-file rules (E3) |
| O12 | The token on a command line | **fixed**: only `--otlp-token-file`; CI forbids `--otlp-token` in scripts |
| O13 | Another account squats `127.0.0.1:14318` while the agent is down and receives Claude Code's export | **accepted**: it learns token counts, costs and tool names, and the token, which only writes Claude Code usage. Same class as V7 |
| O15 | **Whole conversations pass through the agent with either source**: to split each request into what it carried, the session-file reader now also runs with the OpenTelemetry source, so prompts, code, tool output and secrets in them are parsed by `barograph-usage` | **fixed**: each line becomes a few (category, tool, size) numbers and its text is dropped at once; the per-line ledger and the summary of each request's tool list hold numbers only (an invariant fails on any `String` in them), live in memory only (an invariant forbids file writes in that code) and are bounded (100,000 lines per file; 300,000 entries in all, counting request shapes, responses and tool uses with the lines; 4,000 tool names; 64 tool lists of at most 4,096 tools; ids and hashes over 128 bytes are not kept; files idle for a day are dropped); after a restart a file being written is read again up to where the reader was, at most 256 MiB per file (a bigger one over its last 16 MiB) and 512 MiB per scan, a file over the scan's budget waiting for the next; labels are categories, billing kinds, size bands, models, tool and MCP server names (O6, O7); tests plant secrets in every kind of line and check that none reaches the metrics. **accepted**: a program running as you can write a session file and skew these numbers, as it can Claude Code's own files (O3) |
| O14 | Claude Code usage comes back on without asking after an uninstall | **fixed**: collecting it is opt-in, and `uninstall` deletes the marker that names its source (and the reader's offsets), as `barograph claude disable` does, so a later `install` leaves it off |
| O16 | **Importing past sessions** (`barograph claude import`, run once by `enable`): the whole history of Claude Code's session files is read at once and written into VictoriaMetrics at past times | **fixed**: the same reader as O15, with the same file checks (no links, regular files of yours only) and labels; what it holds beyond the reader's limits is bounded (6 million minute points, past which a change joins the series' nearest kept minute; 2 million requests; 200,000 cost-state lines, past which a session's latest totals replace its last kept ones, so the live reader still goes on from Claude Code's final totals); it waits until the old agent has stopped (bootout is asynchronous) before it reads anything; samples go to VictoriaMetrics on 127.0.0.1 with the password from its file, and the cache reset uses a key of its own from its file, inside that one request (never the admin key, which could delete the history: V4); before sending anything it fixes its end time and cut-offs in `import-pending.json` (one import at a time, under a lock in the state folder; always written through a fresh temporary file flushed to permanent storage (`F_FULLFSYNC`), linked into place the first time so it never replaces one already there, renamed over it later, never through a link, read only if it is yours; a write that fails leaves no half-written file; it is never written larger than a later try reads back (64 MiB), and an unreadable one is removed only once the marker that stops a fresh import is written) and, on a Mac whose live reader had no state yet, hands it its state from that end time (a live reader that had one, and whose usage VictoriaMetrics holds from within 10 minutes of its start, is left alone: it goes on from there, as after any restart, since the import counts only what came before barograph recorded; files created after the end time are left to it whole), then notes each piece VictoriaMetrics accepts with a fingerprint of it, so a try after a failure computes the same samples and sends only the rest, reads each file only up to where the first try read it, and sends nothing more if the session files changed in between (the history it would send would not fit what was sent: it then gives up for good, with a marker that says the import is incomplete, rather than stay stuck); it runs only while usage is on, and writes no reader-health series into the past; the marker that prevents a second import is created with `O_EXCL`, without following a link, and only once every sample was accepted; on a Mac that already records it asks VictoriaMetrics when each kind of metric started and writes only what came before, and refuses to import when it cannot ask. **accepted**: a program running as you can write session files with past times and so put made-up usage in the history (as O3 and O15), or delete the marker so that a second import counts the history twice; an import that stopped half-way and is resumed by a newer barograph that computes its pieces differently gives up for good (with the incomplete marker) rather than send history that would not fit what was sent; a progress file lost or emptied by a crash also stops it for good |
| O17 | **The tune report** (`barograph claude tune`) writes files, follows a planted link, or prints what it read | **fixed**: it opens every file `O_RDONLY`, session files `O_NOFOLLOW` and owned by you, with the same caps as O10; it has no write call at all, and reaches VictoriaMetrics only through `claude_report`'s client; its output holds names, sizes, labels and money, never message text, paths or ids (CI checks the first two and mutation-tests them) |
| O18 | **Applying tune's advice** (`barograph claude tune apply`, `revert`, `pin`) rewrites settings it shouldn't, commits them, or loses a change | **fixed**: it writes three files only (a project's `.claude/settings.local.json`, `settings.json` in Claude Code's folder, and its record `$BAROGRAPH_VAR/tune/changes.json`), through O9's checked loader and atomic write (links, other accounts, invalid JSON and a file changed meanwhile are refused); only with `--yes`; never in a project outside your home folder, one whose session files name another folder, one where git would commit the file, or while a Claude Code session runs there (or anywhere, for user settings); git runs with `core.fsmonitor` off, so a repository's config runs nothing; one run at a time (`flock`); the record is written before the settings, so a crash leaves at most a change that is not in effect; `revert` restores a value only where it is still what apply wrote (compared as JSON, so `true` is not `1`), removes one list entry and keeps an equal one added since, and writes only the file apply would (user settings in Claude Code's folder, or `.claude/settings.local.json` of the recorded project inside your home folder), after the same folder checks as `apply`, as does an experiment's flip; a project, its `.claude` folder or any folder between your home and it that another account can write is refused, so none can be swapped for a link after the check; a project whose session folder name two paths share gets no advice. **accepted**: as O9, a write landing between the last check and the rename can be lost; a session that starts between the running-session check and the write starts with the new settings or rebuilds its cache once (barograph cannot hold Claude Code's start) |
| O19 | **Tune experiments** (`barograph claude tune experiment`) leave a hook that runs something else, write a value it shouldn't, or leave a setting changed for good | **fixed**: `start` adds one `SessionEnd` hook beside any others in a project's `.claude/settings.local.json` (with O18's checks, and only where the file does not set the key), whose command is macOS's `/usr/bin/python3` running this script's `flip`, both paths quoted; both values are checked the same way (`effortLevel` low to xhigh, or a model id), the one read from session files too; `flip` reads only `cwd` from a bounded input and writes only the experiment's key, only from one of its two values to the other, only while its hook is there, through O9's atomic write (a write of Claude Code's own meanwhile makes it skip). Both keys are read once when a session starts, so sessions running in the project keep theirs. `stop` removes only its own hook and unsets the key (or keeps one value), leaving anything changed by hand; reconcile never closes an experiment, and `tune` says when its hook is gone. A missed or doubled flip only repeats an arm: each session's arm is read from its own file. **accepted**: the hook runs barograph's script from where it was when the experiment started; moving barograph's folder makes the hook fail harmlessly until `stop` |
| O20 | **Trimming a skill's description** (`barograph claude tune trim`) leaks prompts, changes a skill, or spends more than it saves | **fixed**: it runs `claude -p` only with `--yes` and only when the saving over 30 days is ten times the check's priced cost; prompts read from session files stay in memory and reach `claude -p` on standard input, never its command line or a file; replays run with `--no-session-persistence` (no session file for tune to read back), your own settings (so your skills compete as they do, with your login and model) overridden by `--settings` with `disableAllHooks` and telemetry off, no MCP servers and only the Skill tool, and each stops at Claude's first message or after two minutes; it writes only a copy of the skill's frontmatter inside its own temporary folder (0700), removed when it ends, never the skill itself (it prints the proposal); only the copy firing counts as a pass. **accepted**: the prompts go to Claude, as they did when you first typed them; hooks from managed settings still run (only a managed setting can turn them off); where telemetry is forced on outside barograph, a replay may count as one request of usage |
| O21 | **The status line** (`scripts/claude_statusline.py`, run by Claude Code after each reply) reads files a crafted `transcript_path` names, writes, reaches the network, or breaks Claude Code's status row | **fixed**: it uses only the JSON Claude Code gives it on stdin (at most 1 MiB) and reads no file; it imports nothing of barograph's, has no network code and writes no file; on any unexpected input it prints a plain word and exits 0; numbers that are booleans are ignored. barograph never writes the `statusLine` setting: `barograph claude statusline` prints it |

### 9. Menu bar view (`barograph-menubar`, opt-in)

| # | Threat | Now |
|---|---|---|
| B1 | It holds VictoriaMetrics' password, which can also write metrics | **fixed**: it can only run queries. The connection's other requests are internal to `BarographCore`, so the app does not compile if it uses them, and it listens on nothing |
| B2 | The password leaves the Mac, or shows in `ps` | **fixed**: the address is `127.0.0.1` in the code, never an option; the password comes from its file with the exporter's checks (E3), through the same connection (no proxy, no redirect) |
| B3 | A query from the items file (`menubar.json`) overloads VictoriaMetrics | **limited**: at most 20 items, 2 series an answer, 3 seconds of work for each query, and no new query after 3 seconds of a slow refresh. Whoever can change that file already runs as you |
| B4 | Someone looking at your screen reads your process or project names | **fixed**: the built-in metrics show numbers only; an item of your own shows the label you give it |

## Security regression tests

| Layer | What it proves | Where it runs |
|---|---|---|
| `scripts/tests/security-invariants.sh` | Every measure above is still in the config and scripts | pre-commit (a copy installed from `main`), CI |
| `scripts/tests/mutation-test.sh` | Removing any one of the measures makes the invariants fail | CI |
| `scripts/tests/owner-text-test.py` | Nothing that a stranger wrote on GitHub reaches a scheduled task, except its number | CI, `local-ci.sh` |
| `scripts/tests/factory-test.py` | The factory's gate refuses hostile proposals, finishes a run that stopped half-way, and never touches a pull request of others | CI, `local-ci.sh` |
| `scripts/tests/common-test.sh` | Validation, secrets, `install.env`, `paths.env`, the purge guard, XML escaping, ACL parsing and proxy bypass, with hostile input | CI, `local-ci.sh` |
| `scripts/tests/claude-tune-test.py`, `claude-tune-apply-test.py` | tune reads without writing, bounded and private; apply writes only its three files, refuses links, running sessions, files git would commit and a changed file, survives a crash at each write, and revert keeps what others changed | CI, `local-ci.sh` |
| `scripts/tests/claude-settings-test.py` | `barograph claude` never takes the export from another setup (managed settings, MDM, shell, launchd, foreign keys), changes only its six keys, refuses links and broken files | CI, `local-ci.sh` |
| `scripts/tests/sbom-audit-test.py` | The license gate classifies SPDX expressions (AND/OR/WITH, parentheses, malformed input) conservatively | CI |
| `exporter/Tests` | Label escaping, push-target and secret-file rules; the OTLP receiver's request checks, decoder (random and mutated input), label allow-list and caps; the session-file reader | CI (macOS, on pull requests that change the exporter), `local-ci.sh` |
| `scripts/tests/e2e-stack.sh` | A real VictoriaMetrics and Grafana, started with the shipped config, resist the attacks (`barograph doctor`); Telegraf writes with its password and logs no deprecation warning; barograph-usage records Claude Code's export with the token and refuses it without | CI (macOS, on pull requests that change scripts or config), `local-ci.sh` |
| Semgrep, zizmor (online audits), TruffleHog; actionlint and gitleaks locally | Known insecure patterns in the code and workflows; secrets in the history | CI, `local-ci.sh` |
| AI-assisted security reviews (Claude Security scans) | Design flaws no rule finds (the 2026-12 rows came from such a review) | before releases |
| `barograph doctor` | The same probes against the user's live install | users |
