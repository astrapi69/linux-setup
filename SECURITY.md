# Security Policy

## Supported Versions

| Version | Supported          |
| ------- | ------------------ |
| 1.0.x   | :white_check_mark: |
| < 1.0   | :x:                |

## Reporting a Vulnerability

The linux-setup project is a local system-hardening toolset. If you discover
a security issue, please report it responsibly.

### How to report

1. **Do not open a public GitHub issue** for security vulnerabilities.
2. Send details to: security@astrapi69.dev (or open a private GitHub Security Advisory).
3. Include:
   - A clear description of the vulnerability
   - Steps to reproduce (scripts, commands, configuration)
   - Affected files and versions
   - Potential impact and attack vector
   - Suggested fix (if any)

### What to expect

- We will acknowledge your report within 5 business days.
- We will investigate and provide status updates.
- If confirmed, we will prepare a fix and publish a security advisory.
- Public disclosure will be coordinated with you before release.

## Security Measures

- The provisioning, verification, check, rollback and TUI scripts use
  `set -euo pipefail`; the shared libraries leave it to their callers, and
  `etc/cron.daily/chkrootkit.sh` and many of the `install-*.sh` scripts do not
  use it.
- Shell scripts are linted with `shellcheck` (severity error) and checked with
  `bash -n` in CI; a non-blocking CI job lists the files `shfmt -i 2 -ci` would
  reformat.
- Python code is tested with `pytest`; shell code with `bats` (TDD: tests first).
- **D-Bus daemon**: every method but `Version` and `RunOutput` asks polkit
  before it does anything, and fails closed when polkit is unavailable. The
  methods that read the state or run an audit or a check (`Preview`, `GetLatest`,
  `GetSettings`, `ListBackups`, `ReadBackup`, `Audit`, `ProcessCheck`,
  `AideCheck`, `ComplianceScan`) ask for `org.astrapi.linux-setup.read`; the
  methods that change the system (`Harden`, `Fix`, `RestoreBackup`,
  `SetSettings`) ask for `org.astrapi.linux-setup.manage`. Both are
  `auth_admin_keep`, and an authorization for manage holds for read as well
  (`org.freedesktop.policykit.imply`); one for read does not hold for manage.
  polkit may ask for a password only when the call's D-Bus message carries
  `ALLOW_INTERACTIVE_AUTHORIZATION`, which the GUI sets on the calls a person
  starts; any other call is served while the authorization is kept and
  refused at once otherwise.
- **Run output**: the daemon's `RunOutput` (issue #221) answers only the
  connection that started a run, known by the unique name the bus gives it
  and never gives to another connection, with what that run has written
  (the run's log, or for a check, the preview and a restore the script's
  output, kept in memory, at most 256 KiB per run, until the caller's next
  run); any other caller gets the answer of a caller without a run and
  cannot tell whether a run is in progress. It asks polkit for nothing: the
  caller's authorization for the run covers the run's output, which the
  run's reply returns anyway, and a check on every poll would run into the
  end of polkit's retention time in the middle of a long run.
- **Consent flow**: the GUI runs unprivileged; its root changes go through the
  daemon, and the GUI asks for explicit user consent before it calls the
  daemon, which requires polkit authentication. For `Harden` the GUI first
  shows the preview of the plan, which itself asks for the read
  authorization, and the daemon binds the call to the previewed plan hash
  (refuses on plan drift). The CLI and the scripts do not go through the
  daemon or polkit; they make root changes only when they run as root.
- **Root-owned execution**: timer-executed scripts are installed to
  `/usr/local/lib/linux-setup/scripts/` (root:root); timers never execute
  code from user-writable checkouts.
- **Backups**: `harden`, the SSH fix, `install-aide.sh` and `install-falco.sh`
  back up the config files listed in
  [Rollback & Recovery](docs/wiki/Rollback-&-Recovery.md) to
  `/var/backups/linux-setup/` (0700) before they change them; a restored SSH
  configuration is validated with `sshd -t` before the reload.
- D-Bus methods validate input and use timeouts to avoid blocking.
- Audit rules are installed via `augenrules --load` (Debian/Ubuntu compatible).
- The only code that sends mail, the cron script `etc/cron.daily/chkrootkit.sh`,
  mails only to the configured recipient (no hardcoded address);
  linux-setup does not install it.
- CI additionally runs CodeQL, gitleaks, GitGuardian and Socket security checks.

## Disclosure Policy

We follow coordinated disclosure. Fixes are released in the next regular
release or as a security patch, depending on severity.
