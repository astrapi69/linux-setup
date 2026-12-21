# 🔄 Rollback & Recovery — Undo or Restore Changes

Each operation creates a backup in `/var/backups/linux-setup/`.

## Restore Example
```bash
sudo cp /var/backups/linux-setup/sshd_config_2025-10-15 /etc/ssh/sshd_config
sudo systemctl reload sshd
```

Disable All Services (minimal mode)
-----------------------------------

```bash
sudo bash scripts/provision-security.sh --profile minimal
```

➡️ Verify integrity after rollback:

```bash
bash scripts/verify-security-json.sh
```