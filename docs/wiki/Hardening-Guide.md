# 🛡️ Hardening Guide — Baseline Protections

## 🔥 Firewall (UFW)
- Default: deny incoming, allow outgoing
- Allows: OpenSSH (port 22)
- Logs: `/var/log/ufw.log`

## 🧱 Fail2ban
- Monitors `/var/log/auth.log`
- Jail: `/etc/fail2ban/jail.d/linux-setup.local`
- Ban policy: default bantime 1h / maxretry 5; sshd jail bantime 24h / maxretry 3

## 🔍 Auditd
- Rule source: `security/config/audit.rules`
- Report: `aureport --summary`

## 🧪 Malware Checks
- Tools: `chkrootkit`, `rkhunter`, `lynis`
- Daily run via `security-check.timer`
- Logs: `/var/log/linux-setup/security_check_*.log`

## 🦅 Falco Runtime Security
- Detects abnormal syscalls in containers/processes
- Rule base: `/etc/falco/falco_rules.local.yaml`
- Validate: `falco --validate`

➡️ **Next:** [🔍 Audit & Reporting](Audit-&-Reporting)
