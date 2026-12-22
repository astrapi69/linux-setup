# 🔄 Rollback & Recovery — Undo or Restore Changes

Before any config change, `provision-security.sh` copies the previous file
to `/var/backups/linux-setup/<name>_<timestamp>` (root-owned, mode 0700)
via the `backup_config` helper. Covered: SSH fix, SSH baseline drop-in,
sysctl baseline, Fail2ban jail, auditd rules.

## List backups

Backups are created **automatically** by `harden`/`fix` before every
config change (issue #70) — you do not need to create them yourself.
In the GUI, the Backups browser shows the full path, lets you inspect
the backup content ("Show Details" in the restore confirmation) and
restores with consent.

```bash
sudo bash scripts/rollback.sh --list
```

## Restore a backup

```bash
sudo bash scripts/rollback.sh --restore \
  /var/backups/linux-setup/sshd_config_2026-01-01_070000 /etc/ssh/sshd_config
```

Restoring an `sshd_config` validates with `sshd -t` first: on failure the
previous state is kept and the command exits non-zero; on success the SSH
service is reloaded.

➡️ Verify integrity after a restore:

```bash
bash scripts/verify-security-json.sh
```

---

🧭 **Navigation:** ⬅️ [Previous: Audit & Reporting](Audit-&-Reporting.md) · 🏠 [Home](Home.md) · ➡️ [Next: GUI Dashboard (Qt)](GUI-Dashboard-(Qt).md)
