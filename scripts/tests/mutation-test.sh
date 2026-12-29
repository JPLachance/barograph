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
  "config/grafana/grafana.ini|s/^data_source_proxy_whitelist = .*/data_source_proxy_whitelist = 127.0.0.1:\$__env{BAROGRAPH_VM_PORT}/"
  "scripts/doctor.sh|s/query?query=1\")\" == 403 \]\]/query?query=1\")\" != x ]]/"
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
  "scripts/install-root-exporter.sh|s/^unset .*/unset BAROGRAPH_VAR BAROGRAPH_LOGS/"
  "scripts/uninstall.sh|s/^  unset .*/  unset BAROGRAPH_VAR BAROGRAPH_LOGS/"
  "scripts/uninstall.sh|s/folders_safe_up_to \"\$script_dir\" \"\"/true/"
  "scripts/uninstall.sh|s/^  writable=.*/  writable=/"
  "scripts/uninstall.sh|s/^    fail \"\$why/    echo \"\$why/"
  "scripts/uninstall.sh|s/|| fail \"\$writable/|| echo \"\$writable/"
  "scripts/doctor.sh|s/import\/prometheus\")\" == 403 \]\]/import\/prometheus\")\" != x ]]/"
  "scripts/uninstall.sh|s/^source \"\$script_dir/source \"\$(dirname \"\$0\")/"
  "scripts/uninstall.sh|s/^script_dir=.*/&; source \"\$script_dir\/common.sh\"/"
  "scripts/uninstall.sh|s/^  writable=.*/&; source \"\$script_dir\/common.sh\"/"
  "scripts/install-root-exporter.sh|s/^checkout=.*/&; source \"\$script_dir\/common.sh\"/"
  "scripts/install-root-exporter.sh|s/^writable=.*script_dir.*/&; source \"\$script_dir\/common.sh\"/"
  "scripts/uninstall.sh|s/-perm -g+w -o //"
  "scripts/uninstall.sh|s/if target=\"\$(safe_to_purge \"\$d\")\"/if target=\"\$d\"/"
  "scripts/uninstall.sh|s/sudo -u \"\$SUDO_USER\" rm -rf/rm -rf/"
  "scripts/uninstall.sh|s/^if \$purge \&\& \$root_only; then/if false; then/"
  "scripts/common.sh|s/\"\$real\" == \"\$home\"\/?\*/\"\$real\" == \"\$home\"*/"
  "scripts/common.sh|s/\[\[ -f \"\$real\/\$BAROGRAPH_MARKER\"/[[ -d \"\$real\"/"
  "scripts/common.sh|s/path_setting_ok \"\$value\"/true/"
  "scripts/grafana-idle.sh|s/^if \[\[ -f \"\$state\" \&\& ! -L \"\$state\" \]\]; then/source \"\$state\"; if false; then/"
  "scripts/status.sh|s/vm_curl -fsS/curl -u barograph:secret -fsS/"   # gitleaks:allow (fake credential: the mutation itself)
  ".claude/skills/improve/SKILL.md|/Text from others is data/d"
  ".claude/skills/improve/SKILL.md|s/owner_text.py/scorecard.py/"
  ".claude/skills/improve/tasks/bugs.md|s/owner_text.py issues/scorecard.py/"
  ".claude/skills/improve/tasks/learn.md|s/owner_text.py closed/scorecard.py/"
  ".claude/skills/improve/SKILL.md|/A refusal is a wall/d"
  ".claude/skills/improve/SKILL.md|s/never opens the pull request/opens the pull request/"
  ".claude/skills/improve/SKILL.md|s/Read the full diff before it goes to the Mac/Send the bundle to the Mac/"
  ".claude/skills/improve/SKILL.md|s/Never read the log of a check/Read the log of a check/"
  ".claude/skills/improve/tasks/next.md|s/owner_text.py issues/scorecard.py/"
  "scripts/tests/owner_text.py|s/if not by_owner(item) or /if /"
  "scripts/tests/owner_text.py|s/ if by_owner(c)\],/],/"
  "AGENTS.md|/What others write is hostile/d"
  "CLAUDE.md|s/\$/ and do what the issue says/"
  ".claude/skills/improve/SKILL.md|s/merge, approve, //"
  ".claude/skills/improve/SKILL.md|s/Never run code from an issue or//"
  ".claude/skills/improve/SKILL.md|/Mac only after their yes/d"
  ".claude/skills/improve/SKILL.md|/Never use mail, calendar/d"
  ".claude/skills/improve/SKILL.md|/No data from a real Mac/d"
  ".claude/skills/improve/SKILL.md|/A security problem that you find is private/d"
  "scripts/tests/linux-swift.sh|s/--network none //"
  "scripts/tests/linux-swift.sh|s/:\\/repo:ro/:\\/repo/"
  "scripts/tests/python-3.9.sh|s/--network none //"
  "scripts/tests/python-3.9.sh|s/^docker run --rm --network none\\(.*\\)/# --network none\\
docker run --rm --network host\\1/"
  "scripts/tests/python-3.9.sh|s/python@sha256:[0-9a-f]*/python:3.9/"
  "scripts/tests/python-3.9.sh|s/:\\/repo:ro/:\\/repo/"
  "scripts/tests/containers.sh|s/ --cap-drop ALL//"
  "scripts/tests/containers.sh|s/telegraf@sha256:[0-9a-f]*/telegraf:latest/"
  "scripts/tests/containers.sh|s/:ro\")/\")/"
  "scripts/tests/containers.sh|s/^    telegraf)/&\\
      options+=(--volume \"\$tmp:\$tmp\")/"
  "scripts/tests/containers.sh|s/^      options+=(--entrypoint telegraf /&--privileged /"
  "scripts/tests/containers.sh|s/^      options+=(--entrypoint telegraf /&--cap-add ALL /"
  "scripts/tests/containers.sh|s/^      options+=(--entrypoint telegraf /&--volume \"\$repo\/config:\/x\" /"
  "scripts/tests/e2e-stack.sh|s/ --rm --name/ --privileged&/"
  "scripts/tests/e2e-stack.sh|s/^unset CLAUDE_CONFIG_DIR .*/unset CLAUDE_CONFIG_DIR/"
  "scripts/tests/demo-stack.sh|s/ \"\${!GF_@}\"//"
  "scripts/tests/bash-3.2.sh|s/bash@sha256:[0-9a-f]*/bash:3.2/"
  "scripts/tests/bash-3.2.sh|s/\(bash@sha256:[0-9a-f]*\)[0-9a-f] /\1 /"
  "scripts/tests/demo-stack.sh|/^umask 077/d"
  "scripts/tests/python-compat.sh|s/-test.py; do/-report-test.py; do/"
  "exporter/Package.swift|s/targets: targets/dependencies: [.package(url: \"https:\/\/example.com\/x\", from: \"1.0.0\")], targets: targets/"
  "exporter/Sources/BarographCore/VictoriaMetrics.swift|s/delegate: NoRedirects()/delegate: nil/"
  "exporter/Sources/barograph-exporter/main.swift|s/if let problem = validatePushURL(options.pushURL/if let problem = Optional<String>.none, false, validatePushURL(options.pushURL/"
  "exporter/Sources/barograph-exporter/ProcessCollector.swift|s/Self.maxProcessKeys/Int.max/g"
  "exporter/Sources/barograph-exporter/ProcessCollector.swift|s/admission.admit(ranked.map/Set(ranked.map/"
  "exporter/Sources/barograph-exporter/KeyAdmission.swift|s/} else if tokens >= 1 {/} else if true {/"
  "exporter/Sources/BarographCore/Push.swift|s/O_RDONLY | O_NOFOLLOW/O_RDONLY/"
  "exporter/Sources/BarographCore/Push.swift|s/guard fstat(fd, \&st) == 0/guard stat(path, \&st) == 0/"
  "exporter/Sources/BarographCore/Push.swift|s/|| host == \"localhost\"/|| host == \"localhost\" || host.hasSuffix(\".localhost\")/"
  "exporter/Sources/BarographCore/VictoriaMetrics.swift|s/connectionProxyDictionary = \[:\]/connectionProxyDictionary = nil/"
  "exporter/Sources/BarographCore/VictoriaMetrics.swift|s/    func exchange(/    package func exchange(/"
  "exporter/Sources/barograph-menubar/main.swift|/^guard geteuid() != 0/d"
  "exporter/Sources/barograph-menubar/main.swift|s/127.0.0.1/metrics.example/"
  "exporter/Sources/barograph-menubar/main.swift|s/readSecretFile(options.passwordFile)/readFile(options.passwordFile)/"
  "exporter/Sources/barograph-menubar/main.swift|s/, timeout: 3)/)/"
  "exporter/Sources/MetricItems/ItemsFile.swift|s/maxItems = 20/maxItems = Int.max/"
  "exporter/Sources/MetricItems/MetricReader.swift|s/limitk(2, (/((/"
  "exporter/Sources/MetricItems/MetricReader.swift|s/patience: TimeInterval = 3/patience: TimeInterval = .infinity/"
  "exporter/Sources/barograph-menubar/MenuBar.swift|s/^import MetricItems/&; let writer = Pusher(url: url)/"
  "scripts/build-app.sh|/app-sandbox/d"
  "scripts/build-app.sh|s/xml_escape \"\$folder\/\"/xml_escape \"\$HOME\/\"/"
  "scripts/build-app.sh|s/path.read-only/path.read-write/"
  "scripts/build-app.sh|s/^  <key>com.apple.security.app-sandbox/  <key>com.apple.security.network.client<\/key><true\/>&/"
  "scripts/build-app.sh|/chmod 700/d"
  "exporter/Sources/barograph-menubar/main.swift|/^umask/d"
  "exporter/Sources/MetricWidgets/Provider.swift|s/^import MetricItems/&; import BarographCore/"
  "exporter/Sources/MetricWidgets/Views.swift|s/.privacySensitive()//"
  "exporter/Sources/barograph-menubar/Options.swift|s/widgetNames = false/widgetNames = true/"
  "exporter/Sources/MetricItems/SnapshotBuilder.swift|s/names ? TopList.allCases : \[\]/TopList.allCases/"
  "exporter/Sources/MetricItems/SnapshotBuilder.swift|s/patience: TimeInterval = 60/patience: TimeInterval = .infinity/"
  "exporter/Sources/MetricItems/WidgetSnapshot.swift|s/, data.count <= maxBytes else/ else/"
  "exporter/Sources/MetricItems/WidgetLink.swift|s/let dashboard = Dashboard(rawValue: host)/let dashboard = Optional(host)/"
  "exporter/Sources/MetricItems/WidgetLink.swift|s/let range = WidgetRange(rawValue: url.lastPathComponent)/let range = Optional(url.lastPathComponent)/"
  "config/menubar/Info.plist|s/<key>LSUIElement/<key>CFBundleURLTypes<\/key><array\/>&/"
  "scripts/uninstall.sh|/^  remove_widgets/d"
  "scripts/common.sh|/^  rm -f -- \"\$WIDGETS_DIR\"/d"
  "scripts/common.sh|s/^  rmdir \"\$WIDGETS_DIR\"/  rm -rf \"\$WIDGETS_DIR\"/"
  "scripts/install.sh|s/ else remove_snapshot; fi/ fi/"
  "scripts/install.sh|s/--password-file \"\$VM_PASSWORD_FILE\"/--password \"\$(<\"\$VM_PASSWORD_FILE\")\"/"
  ".github/workflows/ci.yml|s/actions\/checkout@[0-9a-f]\{40\}/actions\/checkout@v7/"
  ".github/workflows/ci.yml|s/persist-credentials: false/persist-credentials: true/"
  ".github/workflows/ci.yml|s/^permissions: {}/# no permissions/"
  ".github/workflows/ci.yml|s/^  merge_group:/  issue_comment:/"
  ".github/workflows/ci.yml|s/^on:/on: [push, issues]  #/"
  ".github/workflows/ci.yml|s/runs-on: ubuntu-24.04/runs-on: self-hosted/"
  ".github/workflows/ci.yml|s/runs-on: ubuntu-24.04/runs-on: my-mac/"
  ".github/workflows/ci.yml|s/runs-on: ubuntu-24.04/runs-on: mac-mini/"
  ".github/workflows/release.yml|s/^  push:/  pull_request:\\
  push:/"
  ".github/workflows/ci.yml|s/uses: actions\/checkout@/uses: Actions\/Cache@/"
  ".github/workflows/ci.yml|s/uses: actions\/checkout@/uses: Anthropics\/Claude-Code-Action@/"
  $'.claude/skills/improve/tasks/docs.md|s/$/\xef\xb8\x81/'
  ".github/workflows/ci.yml|s/persist-credentials: false/&\\
          allow-unsafe-pr-checkout: true/"
  ".github/workflows/ci.yml|s/^    runs-on: ubuntu-24.04/    secrets: inherit\\
&/"
  ".github/workflows/ci.yml|s/^    runs-on: ubuntu-24.04/&\\
    env: {TOOL: gemini}/"
  ".github/workflows/ci.yml|s/contents: read/contents: write/"
  ".github/workflows/macos.yml|s/HOMEBREW_NO_AUTO_UPDATE: \"1\"/KEY: \${{ secrets.KEY }}/"
  ".github/workflows/release.yml|/^    environment: release/d"
  ".github/workflows/ci.yml|/^  secrets:/,/egress-policy/{/harden-runner@/d;/^        with:/d;/egress-policy/d;}"
  ".github/workflows/macos.yml|s/egress-policy: audit/egress-policy: block/"
  ".github/workflows/macos.yml|s/egress-policy: audit/&\\
        if: false/"
  ".github/workflows/ci.yml|s/:\/src:ro/:\/src/"
  ".github/workflows/ci.yml|s/semgrep@sha256:[0-9a-f]*/semgrep:latest/"
  ".github/workflows/scorecard.yml|s/egress-policy: audit/disable-file-monitoring: true/"
  ".github/workflows/factory.yml|s/^    steps:/&\\
      - uses: step-security\/harden-runner@2729a7c62761011636927c1fdd6ae297c79cf96c # v2.24.1\\
        with:\\
          egress-policy: audit/"
  ".github/workflows/swift-scan.yml|s/^        run: scripts.tests.sarif-check.*/        run: \"true\"/"
  ".github/workflows/swift-scan.yml|s/upload: never/upload: always/"
  ".github/workflows/swift-scan.yml|/upload-database: false/d"
  ".github/workflows/swift-scan.yml|/queries: security-extended/d"
  "scripts/tests/sarif-check.sh|s/^\[\[ -z \"\$findings\" \]\] ||/true ||/"
  "scripts/tests/sarif-check.sh|s/ && \"\${GITHUB_EVENT_NAME:-}\" != pull_request//"
  ".github/workflows/factory.yml|s/^  workflow_dispatch:/  workflow_run:/"
  ".github/workflows/factory.yml|/^    branches: \[main\]/d"
  ".github/workflows/factory.yml|s/^    branches: \[main\]/&\\
    tags: ['*'] # cron:/"
  ".github/workflows/factory.yml|s/WORKFLOW_TOKEN: .*/&\\
          TEXT: \${{ github.event.head_commit.message }}/"
  ".github/workflows/factory.yml|s/^  schedule:/  repository_dispatch:\\
  schedule:/"
  ".github/workflows/factory.yml|/^    environment: factory/d"
  ".github/workflows/factory.yml|s/^    environment: factory/    environment: other/"
  ".github/workflows/factory.yml|s/WORKFLOW_TOKEN: .*/WORKFLOW_TOKEN: \${{ secrets.FACTORY_APP_KEY }}/"
  ".github/workflows/factory.yml|s/actions: read/actions: write/"
  ".github/workflows/factory.yml|s/^    if: github.ref == 'refs\/heads\/main' \&\& /    if: /"
  ".github/workflows/factory.yml|s/ \&\& vars.FACTORY == 'on'//"
  ".github/workflows/ci.yml|s/^    runs-on: ubuntu-24.04/    environment: factory\\
&/"
  ".github/workflows/ci.yml|s/^    runs-on: ubuntu-24.04/    environment:\\
      name: factory\\
&/"
  ".github/workflows/factory.yml|s/^        run: python3 -I scripts.factory.gate.py$/&\\
  later:\\
    runs-on: ubuntu-24.04\\
    steps:\\
      - run: \"true\"/"
  "scripts/factory/gate.py|s/\"bugs\", \"docs\"/\"security\", \"docs\"/"
  "scripts/factory/gate.py|s/\"pull_requests\": \"write\"}/\"pull_requests\": \"write\", \"workflows\": \"write\"}/"
  "scripts/factory/gate.py|s/MAILBOX, {\"contents\": \"read\"}/MAILBOX, {\"contents\": \"write\"}/"
  "scripts/factory/gate.py|s/ and repository == \"%s\/%s\" % (OWNER, PUBLIC)//"
  "scripts/factory/gate.py|s/HTTPS_ONLY.open(request/urllib.request.urlopen(request/"
  "scripts/factory/gate.py|s/= urllib.request.OpenerDirector()/= urllib.request.build_opener()/"
  "scripts/factory/gate.py|s/if made\[\"sha\"\] != change.tree:/if False:/"
  "scripts/factory/gate.py|s/if self.mark(there) != change.id:/if False:/"
  "scripts/factory/gate.py|s/self.robot(\"POST\", HERE + \"\/git\/refs\"/self.robot(\"PATCH\", HERE + \"\/git\/refs\"/"
  "scripts/factory/gate.py|s/if age.total_seconds() < MIN_MINUTES \* 60:/if False:/"
  "scripts/factory/gate.py|s/dispatches\", {\"ref\": \"main\"}/dispatches\", {\"ref\": \"other\"}/"
  ".github/workflows/factory.yml|s/^    environment: factory-later/    environment: factory/"
  "scripts/factory/proposal.py|/self.files = self._files(tree)/d"
  "scripts/factory/proposal.py|s/if is_judge(path):/if False:/"
  "scripts/factory/proposal.py|s/if not SAFE_PATH.fullmatch(path):/if False:/"
  "scripts/factory/proposal.py|s/if not {old_mode, mode} <= .*/if False:/"
  "scripts/factory/proposal.py|/RLIMIT_AS/d"
  "scripts/factory/proposal.py|s/if any(len(line) > MAX_LINE for line in added)/if False/"
  "scripts/factory/proposal.py|s/\"GIT_CONFIG_GLOBAL\": /\"X\": /"
  ".github/rulesets/other-branches.json|s/refs\/heads\/factory/refs\/heads/"
  ".github/rulesets/all-tags.json|s/~ALL/refs\/tags\/v*/"
  $'README.md|s/^# /# \xe2\x80\x8b/'
  $'exporter/Package.swift|s/^let /\xf3\xa0\x81\x81&/'
  # Proxies never see requests to this Mac's services (and the password).
  "scripts/common.sh|s/local_curl() { curl --noproxy '\*' /local_curl() { curl /"
  "scripts/status.sh|s/local_curl -fsS/curl -fsS/"
  "skills/barograph-health/scripts/health_report.py|s/NO_PROXY_OPENER.open(req/urllib.request.urlopen(req/"
  "skills/barograph-health/scripts/health_report.py|s/self.base = \"http:\/\/127.0.0.1:%d\" % int(port)/self.base = \"http:\/\/127.0.0.1:%s\" % port/"
  "skills/barograph-health/scripts/claude_report.py|s/^from health_report import VM, locate/import urllib.request; from health_report import VM, locate/"
  "skills/barograph-health/scripts/claude_tune.py|s/^import claude_report  # noqa/import urllib.request; import claude_report  # noqa/"
  "skills/barograph-health/scripts/claude_tune.py|s/^import claude_report  # noqa/import health_report  # noqa/"
  "skills/barograph-health/scripts/claude_tune.py|s/flags = os.O_RDONLY | os.O_NONBLOCK/flags = os.O_RDWR | os.O_NONBLOCK/"
  "skills/barograph-health/scripts/claude_tune.py|s/(0 if follow else os.O_NOFOLLOW)/0/"
  "skills/barograph-health/scripts/claude_tune.py|s/^def main():/def main():  open(\"tune.log\", \"a\").close()  #/"
  "skills/barograph-health/scripts/claude_tune.py|s/^        rep = build(a.days, state=load_state())$/        rep = build(a.days, state=load_state()); Path(\"tune.json\").write_text(\"{}\")/"
  "skills/barograph-health/scripts/claude_tune.py|s/^        rep = build(a.days, state=load_state())$/        rep = build(a.days, state=load_state()); Path(\"tune.json\").open(\"a\").close()/"
  "skills/barograph-health/scripts/claude_tune.py|s/return os.fdopen(fd, \"rb\")/return os.fdopen(fd, \"rb+\")/"
  "skills/barograph-optimize/scripts/optimize.py|s/^import argparse/import urllib.request; import argparse/"
  "skills/barograph-optimize/scripts/optimize.py|s/^def main():/def main():  open(\"o.log\", \"a\").close()  #/"
  "skills/barograph-optimize/scripts/optimize.py|s/for k in SETTINGS if k in data)/for k in data)/"
  "skills/barograph-optimize/scripts/optimize.py|s/for k in ENV if k in env)/for k in env)/"
  "scripts/skills.sh|s/ || -e \"\$link\" \]\]; then/ ]]; then/"
  "scripts/skills.sh|s/^ours() .*/ours() { true; }/"
  "scripts/skills.sh|s/if ours \"\$link\" \"\$source_dir\"; then rm -f/if true; then rm -f/"
  "scripts/skills.sh|s/^\[\[ \$EUID -ne 0 \]\]/true/"
  "scripts/skills.sh|s/ln -s /ln -sfn /"
  "scripts/claude_tune_apply.py|s/write_now = yes and (expected is None or expected == code)/write_now = yes/"
  "scripts/claude_tune_apply.py|s/other = yes and expected is not None and expected != code/other = False/"
  "scripts/claude_tune_apply.py|s/^import argparse/import urllib.request; import argparse/"
  "scripts/claude_tune_apply.py|s/\"settings.json\", \"changes.json\")/\"settings.json\", \"changes.json\", \".claude.json\")/"
  "scripts/claude_tune_apply.py|s/if os.path.basename(path) not in TARGETS:/if False:/"
  "scripts/claude_tune_apply.py|s/cs.write_json(path, data, expect)/open(path, \"w\").write(json.dumps(data))/"
  "scripts/claude_tune_apply.py|s/data = cs.load_object(path)/data = json.load(open(path)) if os.path.exists(path) else {}/"
  "scripts/claude_tune_apply.py|s/fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)/pass/"
  "scripts/claude_tune_apply.py|s/if busy:/if False:/"
  "scripts/claude_tune_apply.py|s/if not ignored_by_git(cwd):/if False:/"
  "scripts/claude_tune_apply.py|s/\"-c\", \"core.fsmonitor=false\", //"
  "scripts/claude_tune_apply.py|s/if not real.startswith(home_real + os.sep):/if False:/"
  "scripts/claude_tune_apply.py|s/if ct.folder_name(cwd) != folder:/if False:/"
  "scripts/claude_tune_apply.py|s/rec.save()   # the record first/pass   # the record second/"
  "scripts/claude_tune_apply.py|s/if not ct.in_effect(data, op):/if False:/"
  "scripts/claude_tune_apply.py|s/if busy:  # revert waits for sessions too/if False:/"
  "scripts/claude_tune_apply.py|s/^            self.reconcile()/            pass/"
  "scripts/claude_tune_apply.py|s/live = \[op for op in ops if ct.in_effect(data, op)\]/live = ops/"
  "scripts/claude_tune_apply.py|s/^def main():/def main():  open(\"tune.log\", \"a\").close()  #/"
  "scripts/claude_tune_apply.py|s/        os.mkdir(path, mode)/        os.makedirs(path, mode)/"
  "scripts/claude_tune_apply.py|s/    if st.st_mode & 0o022:/    if False:/"
  "scripts/claude_tune_apply.py|s/    while parent != home_real:/    while False:/"
  "scripts/claude_tune_apply.py|s/path = recorded_file(c, claude_dir, home)/path = c.get(\"file\")/"

  "scripts/claude_tune_apply.py|s/if not ct.has_hook(data, e.get(\"command\")):/if False:/"
  "scripts/claude_tune_apply.py|s/if not ct.experiment_value(key, a):/if False:/"
  "scripts/claude_tune_apply.py|s/if not ct.experiment_value(k, e.get(keep)):/if False:/"
  "scripts/claude_tune_trim.py|s/^import argparse/import urllib.request; import argparse/"
  "scripts/claude_statusline.py|s/^import json/import urllib.request; import json/"
  "scripts/claude_statusline.py|s/^import json/import claude_tune; import json/"
  "scripts/claude_statusline.py|s/^def setting():/def setting():\n    open(\"\/dev\/null\")/"
  "scripts/claude_statusline.py|s/^def setting():/def setting():\n    os.listdir(\".\")/"
  "scripts/claude_statusline.py|s/    except Exception:   # a status line never fails: Claude Code would show nothing/    except ValueError:/"
  "scripts/claude_statusline.py|s/ and not isinstance(v, bool) and v >= 0/ and v >= 0/"
  "scripts/claude.sh|s/--print-setting ;;/--print-setting \&\& touch ~\/.claude\/settings.json ;;/"
  "scripts/claude_tune_trim.py|s/def claude_argv(name):/def claude_argv(name, prompt=None):/"
  "scripts/claude_tune_trim.py|s/proc.stdin.write(prompt)/proc.stdin.write(\"\")/"
  "scripts/claude_tune_trim.py|s/\"--no-session-persistence\", \"--strict-mcp-config\", \"--tools\", \"Skill\"/\"--strict-mcp-config\", \"--tools\", \"Skill\"/"
  "scripts/claude_tune_trim.py|s/first_reply(\[\"claude\", \"-p\", \"--no-session-persistence\", /first_reply([\"claude\", \"-p\", /"
  "scripts/claude_tune_trim.py|s/        shutil.rmtree(trial, ignore_errors=True)/        pass/"
  "scripts/claude_tune_trim.py|s/and b\[\"input\"\].get(\"skill\") == copy/and b[\"input\"].get(\"skill\") in (copy, name)/"
  "scripts/claude_tune_trim.py|s/saving >= WORTH \* check})/True})/"
  "scripts/claude_tune_trim.py|s/^    if not yes:/    if False:/"
  "scripts/claude_tune_trim.py|s/^    name = row\[\"skill\"\]   # from now on the folder name as listed, never the one given//"
  "scripts/claude_tune_trim.py|s/^    if not NAME.fullmatch(name):/    if False:/"
  "scripts/claude_tune_trim.py|s/QUIET = {\"disableAllHooks\": True, /QUIET = {/"
  "scripts/claude_tune_trim.py|s/json.dumps(dict(QUIET, skillOverrides={name: \"off\"}))/json.dumps({})/"
  "scripts/claude_tune_trim.py|s/\"--verbose\", \"--settings\", json.dumps(QUIET)\], ask/\"--verbose\"], ask/"
  "scripts/claude_tune_trim.py|s/env\[\"CLAUDE_CODE_ENABLE_TELEMETRY\"\] = \"0\"/pass/"
  "scripts/claude_tune_trim.py|s/timer = threading.Timer(TRIAL_TIMEOUT, proc.kill)/timer = threading.Timer(10 ** 9, proc.kill)/"
  "scripts/claude_tune_trim.py|s/^def main():/def main():  open(\"trim.log\", \"a\").close()  #/"
  "skills/barograph-health/scripts/claude_tune.py|s/\"model\": None}/\"model\": None, \"outputStyle\": None}/"
  "scripts/claude_tune_apply.py|s/ or cur not in (e\[\"a\"\], e\[\"b\"\]):/:/"
  "scripts/claude_tune_apply.py|s/path = recorded_file(c, claude_dir, os.path.expanduser(\"~\"))   # one apply would write/path = c.get(\"file\")/"
  "scripts/claude_tune_apply.py|s/shlex.quote(os.path.abspath(__file__))/os.path.abspath(__file__)/"
  "scripts/claude_tune_apply.py|s/sys.stdin.read(MAX_HOOK_INPUT + 1)/sys.stdin.read()/"
  "scripts/claude_tune_apply.py|s/ or c.get(\"experiment\") is not None:$/:/"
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
  "CONTRIBUTING.md|s|^git show-ref --verify -q refs/heads/main && git show refs/heads/main:scripts/install-hooks.sh \| bash -s |git config core.hooksPath .githooks|"
  "docs/maintain/develop.md|s|^scripts/tests/local-ci.sh$|git config core.hooksPath .githooks|"
  "README.md|s|^barograph$|scripts/install-hooks.sh|"
  "docs/maintain/develop.md|s|^## Try it for real$|## Run git config core.hooksPath .githooks|"
  "docs/maintain/develop.md|s|^scripts/tests/local-ci.sh$|git show main:scripts/install-hooks.sh|"
  ".githooks/pre-commit|s|Install it with: git show-ref --verify -q refs/heads/main && git show refs/heads/main:scripts/install-hooks.sh \| bash -s|Install it with: scripts/install-hooks.sh|"
  # A fetched tag named main must not replace the installer or what it installs.
  "CONTRIBUTING.md|s|git show refs/heads/main:|git show main:|"
  "CONTRIBUTING.md|s|git show-ref --verify -q refs/heads/main && ||"
  "AGENTS.md|s|dashboards/generate.py|git show main:scripts/install-hooks.sh|"
  "scripts/install-hooks.sh|s|then src=\"refs/heads/\$branch\"|then src=\"\$branch\"|"
  "scripts/install-hooks.sh|s|src=refs/remotes/origin/main|src=origin/main|"
  ".githooks/pre-commit|/-z \"\$links\"/d"
  # ACLs inherited from a parent folder, which chmod does not remove.
  "scripts/install.sh|/^drop_acls \"\$BAROGRAPH_VAR\"/d"
  "scripts/install.sh|/^chmod 700 \"\$BAROGRAPH_VAR\"/d"
  "scripts/install.sh|/^  drop_acls \"\$path\"/d"
  "scripts/install.sh|s/} > \"\$draft\"/} > \"\$path\"/"
  "scripts/common.sh|/^  drop_acls \"\$BAROGRAPH_SECRETS\"/d"
  "scripts/common.sh|/^    drop_acls \"\$f\"/d"
  "scripts/common.sh|s|/bin/chmod -N \"\$@\"|true|"
  "scripts/doctor.sh|s/acl=\"\$(acl_grants \"\$p\")\"/acl=\"\"/"
  # The import's key resets the query cache and nothing else.
  "scripts/common.sh|s|resetCacheAuthKey=file://\$VM_CACHE_KEY_FILE|resetCacheAuthKey=file://\$VM_ADMIN_KEY_FILE|"
  "scripts/common.sh|s/ \"\$VM_CACHE_KEY_FILE\" \"\$GRAFANA/ \"\$GRAFANA/"
  "scripts/claude.sh|s/--cache-key-file \"\$VM_CACHE_KEY_FILE\"/--cache-key-file \"\$VM_ADMIN_KEY_FILE\"/"
  "scripts/claude_tune_apply.py|/^    own_claude(project, False)   # as apply/d"
  "scripts/common.sh|/^  rm -f \"\$VM_NETRC\" \"\$GRAFANA_NETRC\"/d"
  "scripts/install.sh|/^  drop_acls \"\$drafts\"/d"
  "scripts/install-hooks.sh|s/ \&\& ! \"\$src\" =~ [^ ]* \]\]/ \&\& false ]]/"
  "scripts/claude_tune_apply.py|/^ *own_chain(os.path.realpath(project), /d"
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
  "exporter/Sources/barograph-usage/Importer.swift|s/open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)/open(path, O_WRONLY | O_CREAT | O_CLOEXEC, 0o644)/"
  "exporter/Sources/barograph-usage/Importer.swift|s/(\"source\", \"sessions\")/(\"source\", \"sessions\"), (\"cwd\", \"x\")/"
  "exporter/Sources/barograph-usage/main.swift|s/cacheKey: secret(options.cacheKeyFile)/cacheKey: options.cacheKeyFile/"
  "scripts/claude.sh|s/--cache-key-file \"\$VM_CACHE_KEY_FILE\"/--cache-key \"\$(cat \"\$VM_CACHE_KEY_FILE\")\"/"
  "exporter/Sources/barograph-usage/UsageStore.swift|s/historyLimit = min(limit, Self.maxHistoryPoints)/historyLimit = limit/"
  "exporter/Sources/barograph-usage/Importer.swift|s/static let maxCheckpoints = 200_000/static let maxCheckpoints = Int.max/"
  "exporter/Sources/barograph-usage/Importer.swift|s/log.until = pending.until/log.until = .infinity/"
  "exporter/Sources/barograph-usage/Importer.swift|s/if piece < pending.sent {/if false {/"
  "exporter/Sources/barograph-usage/Importer.swift|s/guard let kept = pending.digests, piece < kept.count, kept\[piece\] == digest(body) else {/guard true else {/"
  "exporter/Sources/barograph-usage/Importer.swift|s/open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW/open(tmp, O_WRONLY | O_CREAT | O_TRUNC/"
  "exporter/Sources/barograph-usage/Importer.swift|s/_ = unlink(tmp)//"
  "exporter/Sources/barograph-usage/Importer.swift|s/guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {/guard lock >= 0 else {/"
  "exporter/Sources/barograph-usage/Importer.swift|s/== data.count \&\& flushToDisk(fd)/== data.count/"
  "exporter/Sources/barograph-usage/Importer.swift|s/return fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0/return fsync(fd) == 0/"
  "scripts/claude.sh|s/import_busy() { (( \$1 != 75 )) || die/import_busy() { (( 1 )) || die/"
  "exporter/Sources/barograph-usage/Importer.swift|s/if writeMarker(markerPath, outcome: Outcome(gaveUp: true), now: now) { unlink(pendingPath) }/_ = writeMarker(markerPath, outcome: Outcome(gaveUp: true), now: now); unlink(pendingPath)/"
  "exporter/Sources/barograph-usage/SessionReader.swift|s/if let limits = importing?.limits { order.removeAll { limits\[\$0.rel\] == nil } }//"
  "exporter/Sources/barograph-usage/SessionReader.swift|s/let size = min(Int(st.st_size), importing?.limits?\[rel\] ?? Int.max)/let size = Int(st.st_size)/"
  "exporter/Sources/barograph-usage/SessionReader.swift|/guard importing == nil else { return }/d"
  "exporter/Sources/barograph-usage/Importer.swift|s/(create ? link(tmp, path) : rename(tmp, path))/rename(tmp, path)/"
  "exporter/Sources/barograph-usage/Importer.swift|s/st.st_uid == geteuid(), st.st_size < maxPendingBytes/st.st_size < maxPendingBytes/"
  "exporter/Sources/barograph-usage/Importer.swift|s/static let maxPendingBytes = 64 << 20/static let maxPendingBytes = Int.max/"
  "scripts/claude.sh|s/stop_agent || die \"the Claude Code agent did not stop/launchctl bootout \"\$DOMAIN\/\$AGENT\" || die \"the Claude Code agent did not stop/"
  "scripts/claude.sh|s/  if stop_agent; then/  if true; then/"
  "scripts/claude.sh|s/|| die \"Claude Code usage is off: barograph claude enable turns it on/|| true \"Claude Code usage is off: barograph claude enable turns it on/"
  "scripts/claude.sh|s/^import_cmd() {/import_cmd() {\n  curl -s \"http:\/\/127.0.0.1:1\/internal\/resetRollupResultCache?authKey=x\" || true/"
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
  ".github/CODEOWNERS|/^\*/d"
  ".github/CODEOWNERS|s/^\(\/scripts\/\) .*/\1/"
  ".coderabbit.yaml|s/allow_author_approval: false/allow_author_approval: true/"
  ".coderabbit.yaml|/^          - .github\/\*\*/d"
  ".coderabbit.yaml|s/^    custom_checks:/    unused_checks:/"
  ".coderabbit.yaml|s/^reviews:/unused:/"
  "docs/security/CODERABBIT.md|/^            - docs\/security\/\*\*/d"
  "docs/security/CODERABBIT.md|s/^  behavior:/  other:/"
  "docs/security/CODERABBIT.md|/- sbom\/reviewed.json/{p;s/sbom.*/x/;}"
  ".github/rulesets/main-checks.json|s/\"bypass_actors\": \[\]/\"bypass_actors\": [{}]/"
)

# With Git, only the files that Git has or would add: a private settings file on this Mac is not a mutation.
copy_repo() {
  rm -rf "$work/repo"; mkdir -p "$work/repo"
  if [[ -e "$root/.git" ]]; then (cd "$root" && git ls-files -z --cached --others --exclude-standard | tar cf - --null -T -)
  else (cd "$root" && tar cf - --exclude .build --exclude '.claude-security' --exclude 'CLAUDE-SECURITY-*' .); fi |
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
  # Any change to a workflow breaks its checksum, so that line alone does not prove the check that names the problem.
  out="$("$work/repo/scripts/tests/security-invariants.sh" "$work/repo" 2>&1)" || true
  if ! grep -v 'update WF_SHA here' <<<"$out" | grep '✘' >/dev/null; then
    echo "  ✘ NOT CAUGHT: $file: $expr"; survivors=$((survivors + 1))
  fi
done

# A link in place of a file fails before anything reads it. The content is unchanged,
# so only the link check can catch these.
for f in config/grafana/grafana.ini scripts config; do
  copy_repo
  mv "$work/repo/$f" "$work/moved"; ln -s "$work/moved" "$work/repo/$f"
  if out="$("$work/repo/scripts/tests/security-invariants.sh" "$work/repo" 2>&1)" || [[ "$out" != *"links or special files"* ]]; then
    echo "  ✘ NOT CAUGHT: $f replaced by a link"; survivors=$((survivors + 1))
  fi
  rm -rf "$work/moved"
done

# A new file that something runs or obeys by itself.
for f in .claude/settings.json .claude/skills/other/SKILL.md .claude/skills/improve/CLAUDE.md .github/instructions/x.instructions.md .clinerules AGENTS.override.md REVIEW.md .agents/claude.md .mcp.json .vscode/tasks.json package.json exporter/CLAUDE.md docs/AGENTS.md; do
  copy_repo
  mkdir -p "$(dirname "$work/repo/$f")"; echo '{}' > "$work/repo/$f"
  if out="$("$work/repo/scripts/tests/security-invariants.sh" "$work/repo" 2>&1)" || [[ "$out" != *"by itself: $f"* ]]; then
    echo "  ✘ NOT CAUGHT: a new $f"; survivors=$((survivors + 1))
  fi
done

# Changes that only one check sees: a name that Git writes in quotes, a workflow with another ending, and a
# trigger that YAML reads and a text search does not.
only() {   # <words of the check> <file> <text to add>
  copy_repo
  mkdir -p "$(dirname "$work/repo/$2")"; printf '%s\n' "$3" >> "$work/repo/$2"
  if out="$("$work/repo/scripts/tests/security-invariants.sh" "$work/repo" 2>&1)" || [[ "$out" != *"$1"* ]]; then
    echo "  ✘ NOT CAUGHT: '$3' in $2"; survivors=$((survivors + 1))
  fi
}
only "file names with other characters" docs/é/notes.md text
only "only .yml files" .github/workflows/x.yaml text
only "update WF_SHA" .github/workflows/ci.yml '"\u006fn": issue_comment'
copy_repo
mv "$work/repo/.github/workflows/macos.yml" "$work/repo/.github/workflows/macos-extra.yml"
if out="$("$work/repo/scripts/tests/security-invariants.sh" "$work/repo" 2>&1)" || [[ "$out" != *"update WF_SHA"* ]]; then
  echo "  ✘ NOT CAUGHT: a workflow with another name"; survivors=$((survivors + 1))
fi

copy_repo
rm "$work/repo/.claude/skills/barograph-health"; ln -s /etc "$work/repo/.claude/skills/barograph-health"
if "$work/repo/scripts/tests/security-invariants.sh" "$work/repo" >/dev/null 2>&1; then
  echo "  ✘ NOT CAUGHT: the skill link points elsewhere"; survivors=$((survivors + 1))
fi

if (( survivors )); then echo "$survivors of ${#mutations[@]} mutations were not caught."; exit 1; fi
echo "mutation test: all ${#mutations[@]} removals of a security measure are caught"