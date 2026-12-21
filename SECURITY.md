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

- All shell scripts use `set -euo pipefail` where applicable.
- Shell scripts are linted with `shellcheck` and formatted with `shfmt` in CI.
- Python code is tested with `pytest`; shell code with `bats` (TDD: tests first).
- **D-Bus daemon**: state-changing methods enforce polkit
  (`org.astrapi.linux-setup.manage`, `auth_admin_keep`) and fail closed when
  polkit is unavailable; read-only methods are unguarded by design.
- **Consent flow**: the GUI runs unprivileged; root changes require a
  read-only preview report, explicit user consent, and polkit authentication.
  `Harden` is bound to the previewed plan hash (refuses on plan drift).
- **Root-owned execution**: timer-executed scripts are installed to
  `/usr/local/lib/linux-setup/scripts/` (root:root); timers never execute
  code from user-writable checkouts.
- **Backups**: every config change is backed up to `/var/backups/linux-setup/`
  (0700) first; restores validate `sshd -t` before reload.
- D-Bus methods validate input and use timeouts to avoid blocking.
- Audit rules are installed via `augenrules --load` (Debian/Ubuntu compatible).
- Cron jobs that send mail use configurable recipients only (no hardcoded external addresses).
- CI additionally runs CodeQL, gitleaks, GitGuardian and Socket security checks.

## Disclosure Policy

We follow coordinated disclosure. Fixes are released in the next regular
release or as a security patch, depending on severity.
