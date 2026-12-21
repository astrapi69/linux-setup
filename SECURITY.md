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
- Python code is type-checked and tested with `pytest`.
- D-Bus methods validate input and use timeouts to avoid blocking.
- Audit rules are installed via `augenrules --load` (Debian/Ubuntu compatible).
- Cron jobs that send mail use configurable recipients only (no hardcoded external addresses).

## Disclosure Policy

We follow coordinated disclosure. Fixes are released in the next regular
release or as a security patch, depending on severity.
