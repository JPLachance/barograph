#!/usr/bin/env bash
# Tests the tests: removes one security measure at a time from a copy of the
# repository and checks that security-invariants.sh notices every removal.
# A mutation that survives means a measure could be deleted without CI noticing.
#
# Usage: scripts/tests/mutation-test.sh
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# <file> | <sed expression that removes or weakens one measure> (portable sed: no -i)
mutations=(
  "config/grafana/grafana.ini|s/^enforce_domain = true/enforce_domain = false/"
  "config/grafana/grafana.ini|/^\[auth.basic\]/,/^enabled/s/^enabled = false/enabled = true/"
  "config/grafana/grafana.ini|s/^disable_initial_admin_creation = true/disable_initial_admin_creation = false/"
  "config/grafana/grafana.ini|s/^org_role = Editor/org_role = Admin/"
  "config/grafana/grafana.ini|s/^external_enabled = false/external_enabled = true/"
  "config/grafana/grafana.ini|/^\[public_dashboards\]/,/^enabled/s/^enabled = false/enabled = true/"
  "config/grafana/grafana.ini|s/^plugin_admin_enabled = false/plugin_admin_enabled = true/"
  "config/grafana/grafana.ini|s/^content_security_policy = true/content_security_policy = false/"
  "config/grafana/grafana.ini|s/img-src 'self' data: blob:/img-src * data: blob:/"
  "config/grafana/grafana.ini|s/^http_addr = 127.0.0.1/http_addr = 0.0.0.0/"
  "config/grafana/grafana.ini|/^data_source_proxy_whitelist/d"
  "config/grafana/grafana.ini|/^\[metrics\]/,/^enabled/s/^enabled = false/enabled = true/"
  "scripts/install.sh|/GF_METRICS_BASIC_AUTH_PASSWORD/d"
  "scripts/common.sh|s/ \"\$GRAFANA_METRICS_PASSWORD_FILE\" \"\$OTLP_TOKEN_FILE\"; do/ \"\$OTLP_TOKEN_FILE\"; do/"
  "scripts/common.sh|s/ \"\$OTLP_TOKEN_FILE\"; do/; do/"
  "scripts/grafana-idle.sh|s/ --netrc-file \"\$BAROGRAPH_VAR\/secrets\/grafana.netrc\"//"
  "scripts/doctor.sh|s/grep -q '^grafana_'/false/"
  "config/grafana/grafana.ini|s/^cookie_samesite = strict/cookie_samesite = lax/"
  "config/grafana/provisioning/datasources/victoriametrics.yaml|s/basicAuth: true/basicAuth: false/"
  "config/telegraf.conf|/password = /d"
  "scripts/common.sh|/-http.disableCORS/d"
  "scripts/common.sh|/-httpAuth.username/d"
  "scripts/common.sh|s/127.0.0.1:\$BAROGRAPH_VM_PORT\"/0.0.0.0:\$BAROGRAPH_VM_PORT\"/"
  "scripts/common.sh|s/for k in delete snapshot/for k in snapshot/"
  "scripts/common.sh|s/ pprof flags / flags /"
  "scripts/common.sh|/-storage.maxHourlySeries/d"
  "scripts/common.sh|/shopt -u patsub_replacement/d"
  "scripts/install.sh|/^umask 077/d"
  "scripts/install.sh|/^validate_settings/d"
  "scripts/install.sh|s/ --strict-env-handling / /"
  "scripts/install.sh|s/ --strict-env-handling / --strict-env-handling --non-strict-env-handling /"
  "scripts/tests/e2e-stack.sh|s/ --strict-env-handling / --non-strict-env-handling /"
  "scripts/install.sh|/chmod 600 \"\$path\"/d"
  "scripts/install.sh|s/reset-admin-password --password-from-stdin/version/"
  "scripts/install.sh|s/^  elif \[\[ -n \"\$new_vm_password\" \]\]; then/  elif false; then/"
  "scripts/doctor.sh|s/ and barograph_exporter_running_as_root == 1)/)/"
  "scripts/install-root-exporter.sh|/^validate_settings/d"
  "scripts/install-root-exporter.sh|s/secret_file_ok \"\$VM_PASSWORD_FILE\"/true/"
  "scripts/install-root-exporter.sh|s/root_owned_chain \"\$ROOT_EXPORTER_BIN\"/true/"
  "scripts/install-root-exporter.sh|s/\$(xml_escape \"\$BAROGRAPH_INTERVAL\")/\$BAROGRAPH_INTERVAL/"
  "scripts/install-root-exporter.sh|s/folders_safe_up_to \"\$script_dir\" \"\"/true/"
  "scripts/install-root-exporter.sh|s/folders_safe_up_to \"\$built_dir\" \"\$checkout\"/true/"
  "scripts/barograph|s|^    exit 2 ;;$|    open \"http://\$BAROGRAPH_HOST:\$BAROGRAPH_VM_PORT/vmui\" ;;|"
  ".githooks/pre-commit|s/cd \"\$snapshot\" \&\& shellcheck/shellcheck/"
  ".githooks/pre-commit|s|^run \"Security invariants (staged files)\"|run \"x\" \"\$trusted/common-test.sh\" \"\$snapshot\"; &|"
  "scripts/uninstall.sh|s/if target=\"\$(safe_to_purge \"\$d\")\"/if target=\"\$d\"/"
  "scripts/uninstall.sh|s/sudo -u \"\$SUDO_USER\" rm -rf/rm -rf/"
  "scripts/uninstall.sh|s/^if \$purge \&\& \$root_only; then/if false; then/"
  "scripts/common.sh|s/\"\$real\" == \"\$home\"\/?\*/\"\$real\" == \"\$home\"*/"
  "scripts/common.sh|s/\[\[ -f \"\$real\/\$BAROGRAPH_MARKER\"/[[ -d \"\$real\"/"
  "scripts/common.sh|s/path_setting_ok \"\$value\"/true/"
  "scripts/grafana-idle.sh|s/^if \[\[ -f \"\$state\" \&\& ! -L \"\$state\" \]\]; then/source \"\$state\"; if false; then/"
  "scripts/status.sh|s/vm_curl -fsS/curl -u barograph:secret -fsS/"   # gitleaks:allow (fake credential: the mutation itself)
  "exporter/Package.swift|s/targets: \[/dependencies: [.package(url: \"https:\/\/example.com\/x\", from: \"1.0.0\")], targets: [/"
  "exporter/Sources/BarographCore/Push.swift|s/delegate: NoRedirects()/delegate: nil/"
  "exporter/Sources/barograph-exporter/main.swift|s/if let problem = validatePushURL(options.pushURL/if let problem = Optional<String>.none, false, validatePushURL(options.pushURL/"
  "exporter/Sources/barograph-exporter/ProcessCollector.swift|s/Self.maxProcessKeys/Int.max/g"
  "exporter/Sources/barograph-exporter/ProcessCollector.swift|s/admission.admit(ranked.map/Set(ranked.map/"
  "exporter/Sources/barograph-exporter/KeyAdmission.swift|s/} else if tokens >= 1 {/} else if true {/"
  "exporter/Sources/BarographCore/Push.swift|s/O_RDONLY | O_NOFOLLOW/O_RDONLY/"
  "exporter/Sources/BarographCore/Push.swift|s/guard fstat(fd, \&st) == 0/guard stat(path, \&st) == 0/"
  "exporter/Sources/BarographCore/Push.swift|s/|| host == \"localhost\"/|| host == \"localhost\" || host.hasSuffix(\".localhost\")/"
  "exporter/Sources/BarographCore/Push.swift|s/connectionProxyDictionary = \[:\]/connectionProxyDictionary = nil/"
  ".github/workflows/ci.yml|s/actions\/checkout@[0-9a-f]\{40\}/actions\/checkout@v7/"
  ".github/workflows/ci.yml|s/persist-credentials: false/persist-credentials: true/"
  ".github/workflows/ci.yml|s/^permissions: {}/# no permissions/"
  # Proxies never see requests to this Mac's services (and the password).
  "scripts/common.sh|s/local_curl() { curl --noproxy '\*' /local_curl() { curl /"
  "scripts/status.sh|s/local_curl -fsS/curl -fsS/"
  "skills/barograph-health/scripts/health_report.py|s/NO_PROXY_OPENER.open(req/urllib.request.urlopen(req/"
  "skills/barograph-health/scripts/health_report.py|s/self.base = \"http:\/\/127.0.0.1:%d\" % int(port)/self.base = \"http:\/\/127.0.0.1:%s\" % port/"
  "skills/barograph-health/scripts/claude_report.py|s/^from health_report import VM, locate/import urllib.request; from health_report import VM, locate/"
  # Root-run scripts: fixed interpreter and PATH; ACL-aware checks.
  "scripts/install-root-exporter.sh|1s|^#!/bin/bash|#!/usr/bin/env bash|"
  "scripts/install-root-exporter.sh|s|^PATH=/usr/bin:/bin:/usr/sbin:/sbin$|:|"
  "scripts/uninstall.sh|s|PATH=/usr/bin:/bin:/usr/sbin:/sbin; export PATH|:|"
  "scripts/common.sh|/acl=\"\$(\/bin\/ls -lde -- \"\$p\"/d"
  "scripts/install-root-exporter.sh|s/| acl_writers \"\$SUDO_USER\" | head -n 1)\"/| true)\"/"
  "scripts/install-root-exporter.sh|s/acl_writers \"\$SUDO_USER\")\" \]\] ||/true)\" ]] ||/"
  "scripts/install-root-exporter.sh|/^chmod -N \"\$ROOT_EXPORTER_PLIST\"/d"
  "scripts/install-root-exporter.sh|s/^chmod -N \"\$(dirname/: \"\$(dirname/"
  "scripts/install-root-exporter.sh|s/^why=\"\$(root_owned_chain \"\$(dirname \"\$ROOT_EXPORTER_PLIST\")\")\"/why=\"\"/"
  "scripts/install-root-exporter.sh|s/|writesecurity|/|/"
  # The pre-commit hook runs trusted copies of its tests, never the staged ones.
  ".githooks/pre-commit|s|\"\$trusted/security-invariants.sh\" \"\$snapshot\"|\"\$snapshot/scripts/tests/security-invariants.sh\" \"\$snapshot\"|"
  ".githooks/pre-commit|s|cmp -s \"\$trusted/\$t\"|true \"\$trusted/\$t\"|"
  "scripts/install-hooks.sh|s|git show \"\$spec\$f\"|cat \"\$f\"|"
  "README.md|s|^git show main:scripts/install-hooks.sh \| bash -s |git config core.hooksPath .githooks|"
  ".githooks/pre-commit|s|Install it with: git show main:scripts/install-hooks.sh \| bash -s|Install it with: scripts/install-hooks.sh|"
  # Workflows: no write token on pull requests; releases only from main.
  ".github/workflows/ci.yml|s/contents: read/security-events: write/"
  ".github/workflows/release.yml|s/git merge-base --is-ancestor/true/"
  # Exporter and SBOM audit.
  "exporter/Sources/barograph-exporter/ProcessCollector.swift|s/let kept = min(live.count, Self.maxScannedPids)/let kept = live.count/"
  "exporter/Sources/barograph-exporter/ProcessCollector.swift|s/Array(live.suffix(kept))/Array(live.prefix(kept))/"
  "exporter/Sources/barograph-exporter/ProcessCollector.swift|s/listed.firstIndex(of: 0).map { listed\[...\$0\] } ?? listed/listed/"
  "scripts/install-root-exporter.sh|s/^rm -f \"\$ROOT_EXPORTER_BIN\" \"\$ROOT_VM_PASSWORD_FILE\" \"\$ROOT_EXPORTER_PLIST\"$/:/"
  "scripts/install-root-exporter.sh|s/^chmod -N \"\$(dirname \"\$ROOT_EXPORTER_BIN\")\" \"\$ROOT_DATA_DIR\"$/:/"
  "scripts/install-root-exporter.sh|s/^\[\[ -z \"\$others_acl\" \]\] || die/true || die/"
  "scripts/install-hooks.sh|s/--git-common-dir/--absolute-git-dir/"
  "scripts/sbom_audit.py|s/return name == root or name.startswith(root + \"\/\")/return name.startswith(root)/"
  # Claude Code usage: the receiver, the session-file reader and the settings it changes.
  "exporter/Sources/barograph-usage/main.swift|s/guard geteuid() != 0 else/guard true else/"
  "exporter/Sources/barograph-usage/main.swift|s/allowRemote: false)/allowRemote: true)/"
  "exporter/Sources/barograph-usage/OTLPServer.swift|s/in_addr(s_addr: UInt32(0x7F00_0001).bigEndian)/in_addr(s_addr: INADDR_ANY)/"
  "exporter/Sources/barograph-usage/OTLPServer.swift|s/guard host == /guard host != \"\" || host == /"
  "exporter/Sources/barograph-usage/OTLPServer.swift|s/guard type == \"application\/x-protobuf\" else/guard true else/"
  "exporter/Sources/barograph-usage/OTLPServer.swift|s/guard constantTimeEqual(head.headers\[tokenHeader\] ?? \"\", token) else {/guard true else {/"
  "exporter/Sources/barograph-usage/OTLPServer.swift|s/static let maxBodyBytes = 4 << 20/static let maxBodyBytes = Int.max/"
  "exporter/Sources/barograph-usage/OTLPServer.swift|s/static let maxConnections = 16/static let maxConnections = 100_000/"
  "exporter/Sources/barograph-usage/Protobuf.swift|s/static let maxItems = 100_000/static let maxItems = Int.max/"
  "exporter/Sources/barograph-usage/Protobuf.swift|s/guard left >= 0 else {/guard true else {/"
  "exporter/Sources/barograph-usage/OTLPServer.swift|s/default: text = \"Error\"/default: text = \"Error\"; _ = \"Access-Control-Allow-Origin: *\"/"
  "exporter/Sources/barograph-usage/OTLPIngest.swift|s/a\[\"skill.name\"\]/a[\"user.email\"]/"
  "exporter/Sources/barograph-usage/UsageStore.swift|s/static let maxSeriesPerFamily = 2000/static let maxSeriesPerFamily = Int.max/"
  "exporter/Sources/barograph-usage/UsageStore.swift|s/static let maxNewSessionsPerDay = 200/static let maxNewSessionsPerDay = Int.max/"
  "exporter/Sources/barograph-usage/SessionReader.swift|s/O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)/O_RDONLY | O_CLOEXEC | O_NONBLOCK)/"
  "exporter/Sources/barograph-usage/SessionReader.swift|s/S_IFREG, st.st_uid == geteuid() else { return }/S_IFREG else { return }/"
  "exporter/Sources/barograph-usage/ContextTracker.swift|s/var chars: Float      \/\/ history-equivalent characters/var chars: Float; var text = String()/"
  "exporter/Sources/barograph-usage/ContextTracker.swift|s/init(usage: ClaudeUsage) { self.usage = usage }/init(usage: ClaudeUsage) { self.usage = usage; _ = JSONEncoder() }/"
  "exporter/Sources/barograph-usage/ContextTracker.swift|s/static let maxNodes = 300_000/static let maxNodes = Int.max/"
  "exporter/Sources/barograph-usage/ContextTracker.swift|s/static let maxNames = 4000/static let maxNames = Int.max/"
  "exporter/Sources/barograph-usage/ContextTracker.swift|s/ + f.requestShapes.count + f.responses.count + f.toolUses.count//"
  "exporter/Sources/barograph-usage/ContextTracker.swift|s/static let maxKeyBytes = 128/static let maxKeyBytes = Int.max/"
  "exporter/Sources/barograph-usage/ContextTracker.swift|s/static let maxToolsPerShape = 4096/static let maxToolsPerShape = Int.max/"
  "exporter/Sources/barograph-usage/ContextTracker.swift|s/obj\[\"parentUuid\"\]/obj[\"cwd\"]/"
  "exporter/Sources/barograph-usage/SessionReader.swift|s/static let maxReplayBytes = 256 << 20/static let maxReplayBytes = Int.max/"
  "exporter/Sources/barograph-usage/SessionReader.swift|/private func importFile/,/O_NONBLOCK)/s/O_RDONLY | O_NOFOLLOW | O_CLOEXEC/O_RDONLY | O_CLOEXEC/"
  "exporter/Sources/barograph-usage/SessionReader.swift|s/S_IFREG, st.st_uid == geteuid() else { return nil }/S_IFREG else { return nil }/"
  "exporter/Sources/barograph-usage/UsageStore.swift|s/static let maxHistoryPoints = 6_000_000/static let maxHistoryPoints = Int.max/"
  "exporter/Sources/barograph-usage/Importer.swift|s/static let maxRequests = 2_000_000/static let maxRequests = Int.max/"
  "exporter/Sources/barograph-usage/Importer.swift|/case .failure(let e):/,/return 1/{/log(\"import: cannot ask/d;s/return 1/cuts.append(.infinity)/;}"
  "exporter/Sources/barograph-usage/Importer.swift|s/O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600/O_CREAT | O_CLOEXEC, 0o644/"
  "exporter/Sources/barograph-usage/Importer.swift|s/(\"source\", \"sessions\")/(\"source\", \"sessions\"), (\"cwd\", \"x\")/"
  "exporter/Sources/barograph-usage/main.swift|s/adminKey: secret(options.adminKeyFile)/adminKey: options.adminKeyFile/"
  "scripts/claude.sh|s/--admin-key-file \"\$VM_ADMIN_KEY_FILE\"/--admin-key \"\$(cat \"\$VM_ADMIN_KEY_FILE\")\"/"
  "exporter/Sources/barograph-usage/UsageStore.swift|s/historyLimit = min(limit, Self.maxHistoryPoints)/historyLimit = limit/"
  "exporter/Sources/barograph-usage/Importer.swift|s/static let maxCheckpoints = 200_000/static let maxCheckpoints = Int.max/"
  "exporter/Sources/barograph-usage/Importer.swift|s/log.until = pending.until/log.until = .infinity/"
  "exporter/Sources/barograph-usage/Importer.swift|s/if piece < pending.sent {/if false {/"
  "exporter/Sources/barograph-usage/Importer.swift|s/guard let kept = pending.digests, piece < kept.count, kept\[piece\] == digest(body) else {/guard true else {/"
  "exporter/Sources/barograph-usage/Importer.swift|s/(create ? O_EXCL : O_TRUNC) | O_NOFOLLOW | O_CLOEXEC/(create ? O_EXCL : O_TRUNC) | O_CLOEXEC/"
  "exporter/Sources/barograph-usage/Importer.swift|s/st.st_uid == geteuid(), st.st_size < 65536/st.st_size < 65536/"
  "scripts/claude.sh|s/stop_agent || die \"the Claude Code agent did not stop/launchctl bootout \"\$DOMAIN\/\$AGENT\" || die \"the Claude Code agent did not stop/"
  "scripts/claude.sh|s/  if stop_agent; then/  if true; then/"
  "scripts/claude.sh|s/pgrep -u \"\$(id -u)\" -x barograph-usage/false/"
  "exporter/Sources/barograph-usage/SessionReader.swift|s/static let maxTailReplayBytes = 16 << 20/static let maxTailReplayBytes = Int.max/"
  "exporter/Sources/barograph-usage/SessionReader.swift|s/guard file.offset - from <= replayBudget else { return }/_ = replayBudget/"
  "scripts/claude_settings.py|s/OUR_KEYS = (\"CLAUDE_CODE_ENABLE_TELEMETRY\",/OUR_KEYS = (\"CLAUDE_CODE_ENABLE_TELEMETRY\", \"ANTHROPIC_BASE_URL\",/"
  "scripts/claude_settings.py|s/found = detect(claude_dir, port, root, environ, launchd)  # never/found = []  # never/"
  "scripts/claude_settings.py|s/            and has_our_keys(env) and is_ours(/            and True or is_ours(/"
  "scripts/claude_settings.py|s/MANAGED_DIR = \"Library\/Application Support\/ClaudeCode\"/MANAGED_DIR = \"Library\/ClaudeCode\"/"
  "scripts/claude_settings.py|s/MDM_DOMAIN = \"com.anthropic.claudecode.plist\"/MDM_DOMAIN = \"com.anthropic.claude.plist\"/"
  "scripts/claude_settings.py|s/remote-settings.json/remote.json/g"
  "scripts/claude_settings.py|s/if stat.S_ISLNK(st.st_mode):/if False:/"
  "scripts/claude_settings.py|s/claude_dir = claude_folder(a.claude_dir)/claude_dir = a.claude_dir/"
  "scripts/claude_settings.py|s/os.replace(tmp, path)/shutil.copyfile(tmp, path)/"
  "scripts/claude_settings.py|s/if keys or file_state(settings_path(claude_dir)) != seen:/if keys:/"
  "scripts/claude_settings.py|s/if file_state(path) != expect:/if False:/"
  "scripts/claude_settings.py|s/os.O_EXCL | os.O_NOFOLLOW, 0o600/os.O_EXCL | os.O_NOFOLLOW, 0o644/"
  "scripts/claude.sh|s/3) mode=sessions/3) mode=otlp/"
  "scripts/claude.sh|s/settings disable || die/true || die/"
  "scripts/common.sh|s/4317|4318|9464) die/0) die/"
  "scripts/common.sh|s/path_setting_ok \"\$BAROGRAPH_CLAUDE_DIR\" || die/true || die/"
  "scripts/install.sh|s/--otlp-token-file \"\$OTLP_TOKEN_FILE\"/--otlp-token \"\$(<\"\$OTLP_TOKEN_FILE\")\"/"
  "scripts/doctor.sh|s/Host: attacker.example:\$BAROGRAPH_OTLP_PORT/Host: 127.0.0.1:\$BAROGRAPH_OTLP_PORT/"
  "scripts/uninstall.sh|s/as_user=(sudo -u \"\$SUDO_USER\")/as_user=()/"
  "scripts/uninstall.sh|s/ rm -f -- \"\$USAGE_SOURCE_FILE\" \"\$USAGE_DIR\/reader-state.json\"$/ :/"
)

copy_repo() {
  rm -rf "$work/repo"; mkdir -p "$work/repo"
  (cd "$root" && tar cf - --exclude .build --exclude .git --exclude '.claude-security' --exclude 'CLAUDE-SECURITY-*' .) |
    (cd "$work/repo" && tar xf -)
}

copy_repo
"$work/repo/scripts/tests/security-invariants.sh" "$work/repo" >/dev/null ||
  { echo "the unmodified repository already breaks an invariant; fix that first"; exit 1; }

survivors=0
for m in "${mutations[@]}"; do
  file="${m%%|*}" expr="${m#*|}"
  copy_repo
  sed "$expr" "$work/repo/$file" > "$work/mutated" && cat "$work/mutated" > "$work/repo/$file"
  if cmp -s "$root/$file" "$work/repo/$file"; then
    echo "  ? mutation did not apply (update it): $file: $expr"; survivors=$((survivors + 1)); continue
  fi
  if "$work/repo/scripts/tests/security-invariants.sh" "$work/repo" >/dev/null 2>&1; then
    echo "  ✘ NOT CAUGHT: $file: $expr"; survivors=$((survivors + 1))
  fi
done

if (( survivors )); then echo "$survivors of ${#mutations[@]} mutations were not caught."; exit 1; fi
echo "mutation test: all ${#mutations[@]} removals of a security measure are caught"
