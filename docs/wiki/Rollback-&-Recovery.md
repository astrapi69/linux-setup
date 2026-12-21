# 🔄 Rollback & Recovery — Undo or Restore Changes

> ⚠️ **Not implemented yet:** the provisioner does not create backups. Nothing in `scripts/` or `security/` writes to `/var/backups/linux-setup/`, and there is no `--profile minimal` behavior (the `--profile` flag is only recorded in the JSON report). Restore manually from your own backups, for example copies you made before running the provisioner.

## Restore Example (manual backup)

```bash
sudo cp /path/to/your/backup/sshd_config /etc/ssh/sshd_config
sudo sshd -t && sudo systemctl reload sshd
```

➡️ Verify integrity after a restore:

```bash
bash scripts/verify-security-json.sh
```
