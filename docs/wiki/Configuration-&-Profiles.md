# ⚙️ Configuration & Profiles — Customize Hardening

## Configuration

- `/etc/default/linux-setup` — global vars (`LS_REPO`, `LOG_DIR`), written by the provisioner

## Profiles

The provisioner accepts a `--profile` argument (default: `desktop`), but there are currently **no profile definition files** in the repository. The directory `security/profiles/` does not exist. Profile-specific behavior beyond the default string is tracked in issue #10.

## Backups

Config backups are not yet automated; `/var/backups/linux-setup/` is referenced in the wiki but not created by any script.

➡️ Next: [📅 Scheduling & Automation](Scheduling-&-Automation)