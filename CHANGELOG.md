# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Fixed

- `etc/cron.daily/chkrootkit.sh`: replaced hardcoded external recipient `notice@email.org` with configurable `CHKROOTKIT_MAIL_TO` / `CHKROOTKIT_MAIL_SUBJECT` from `/etc/linux-setup/security.env` (#21/A6)
- `scripts/provision-security.sh`: gate provisioning on mode — audit is read-only, harden provisions once, fix applies targeted fix only (#5)
- `scripts/install-auditd.sh`: use `augenrules --load` instead of `systemctl restart auditd` (refused on Debian/Ubuntu) (#10/C2)
- `security/config/audit.rules`: removed duplicate watches for /etc/passwd, /etc/shadow, /etc/group, /usr/local/bin (#10/D6)
- `scripts/install-security-timer.sh`: install `security_check.sh` to `/usr/local/bin/` and `security.env` to `/etc/linux-setup/` (#10/C6)
- `scripts/ensure_yay.sh`: define missing `log()` helper (#10/B7)
- `scripts/install-epubcheck.sh`, `scripts/ensure_yay.sh`: use `mktemp -d` instead of predictable `/tmp` paths (#10/A4)
- `scripts/detect_os.sh`: check `ubuntu` before `debian` in grep chain (#10/B9)
- `scripts/linux-setup-ui.sh`: avoid `bash -lc` with JSON-derived strings and user input; validate inputs (#10/A7)
- `security/security_check.sh`: write section headers to stdout (not stderr) so they appear in report; match Falco severities with optional brackets (#10/C8)
- `backend/linux_setup_backend.py`: write promised `report_md` under `REPORT_DIR/latest.md`; add `timeout=300` to `subprocess.run` (#10/C10, #10/C7)
- `gui/main_window.py`: escape HTML with `html.escape()` for titles and links (#10/A8)
- `py_script/create_live_usb_dryrun.py`: validate USB target via `lsblk TRAN/RM`; use `subprocess.run` list args instead of `os.system` shell string (#10/A3)
- `dotfiles/.zipping`: use `openssl enc -pbkdf2 -iter 600000`; remove duplicate function; quote variables (#10/A5)
- `etc/logrotate.d/linux-setup`: watch `/var/log/linux-setup/` instead of wrong path (#10/C4)
- `packaging/systemd/`: removed duplicate `linux-setupd.service` and `linux-setup-audit.timer` (#10/C5)
- `.gitignore`: added Python entries (`__pycache__/`, `*.pyc`, `.pytest_cache/`, etc.) (#10/E2)

### Added

- `SECURITY.md`: security policy with reporting procedure (#10/E4)
- `tests/bats/issue10_findings.bats`: RL-002 pin tests for open Issue #10 findings (#10)
- `tests/python/test_issue10_findings.py`: Python pin tests for A3, A8 (#10)

### Changed

- `tests/bats/cron_mail_pin.bats`: flipped assertion to assert `notice@email.org` is no longer hardcoded (#21/A6)
- `tests/python/test_backend_contract.py`: flipped `report_md` assertion to `REPORT_DIR/latest.md` (#10/C10)

## [1.0.0] - 2026-12-19

### Added

- Initial release of linux-setup security hardening toolset
- Security audit scripts (`verify-security.sh`, `verify-security-json.sh`)
- Provisioning script (`provision-security.sh`) with audit/harden/fix modes
- D-Bus backend (`linux_setup_backend.py`)
- GUI (`gui/main_window.py`)
- Systemd units and timers (`security/systemd/`)
- chkrootkit daily cron (`etc/cron.daily/chkrootkit.sh`)
