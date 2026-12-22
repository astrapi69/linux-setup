# ❓ FAQ & Troubleshooting

You can extend this section with advanced debugging commands and common issues.

---

### 🧩 Systemd Debugging

Check logs for the daily security job:

```bash
sudo journalctl -u security-check.service -b
```

---

### 🧠 D-Bus Introspection

Inspect the D-Bus interface used by the GUI and backend:

```bash
busctl tree org.astrapi.LinuxSetup1
busctl introspect org.astrapi.LinuxSetup1 /org/astrapi/LinuxSetup1
```

---

### ❌ “latest.md not found” when opening the report

When running:

```bash
xdg-open ~/linux-setup-report/latest.md
```

you may see:

```
gio: file:///home/astrapi69/linux-setup-report/latest.md:
Fehler beim Holen der Informationen für Datei ...
Datei oder Verzeichnis nicht gefunden
```

(German locale output; in English: "Error getting information for file …:
No such file or directory".)

This simply means the **first report has not been generated yet**.

#### ✅ Fix

1. **Run the initial provisioning or audit**

   ```bash
   cd ~/linux-setup
   sudo bash scripts/provision-security.sh
   ```

   This installs all required tools, performs the first audit,
   and generates `~/linux-setup-report/latest.md`.

2. **Verify the file now exists**

   ```bash
   ls -l ~/linux-setup-report/
   ```

   You should see something like:

   ```
   latest.md
   security_check_2025-10-15.md
   ```

3. **If the directory is missing**, create it manually:

   ```bash
   mkdir -p ~/linux-setup-report
   ```

4. **Still empty?**
   Check the logs directly:

   ```bash
   ls -lt /var/log/linux-setup/ | head
   sudo tail -n 50 /var/log/linux-setup/security_check_*.log
   ```

#### 💡 Tip

To generate a report manually without re-running the full setup:

```bash
sudo bash scripts/verify-security-json.sh
jq -r '.summary' ~/tmp/linux_setup_security_report.json > ~/linux-setup-report/latest.md
```

---

### 🗂️ Report saved under /root instead of ~/linux-setup-report

**Old behavior:**  
When running `provision-security.sh` via `sudo`, the report was written to `/root/linux-setup-report/latest.md`.

**Now:**  
The script detects the invoking user (`$SUDO_USER`) and automatically saves  
the report under `~/linux-setup-report/latest.md`, ensuring the normal user can open it directly.

💡 If you updated from an older version, just re-run:
```bash
sudo bash scripts/provision-security.sh
xdg-open ~/linux-setup-report/latest.md
```

---

### 🚨 chkrootkit reports basename/date/dirname/echo/env as INFECTED

**Known false positive on modern coreutils — not an infection.**

chkrootkit greps the binaries' strings for the unanchored pattern
`bash` (part of `GENERIC_ROOTKIT_LABEL`). Modern coreutils embed
calendar/locale data containing the Ethiopic month name "**Bashans**"
(`…bashans…`), which matches `bash`. That is why exactly these coreutils
binaries get flagged.

Verify your system is clean (authoritative package checksums):

```bash
dpkg -V coreutils        # no output = all files match the package
# inspect what actually matched:
strings -a /usr/bin/basename | grep -E 'bash|elite$|vejeta|\.ark|iroffer'
# cross-check with the second scanner:
sudo rkhunter --check --sk --rwo
```

If `dpkg -V` reports differences (`??5??????` lines), treat it seriously
and investigate. If it is silent and the matched strings are calendar
data, it is this false positive. Do not suppress chkrootkit output —
verify instead.

---

### ⏳ chkrootkit/rkhunter scans take very long or seem stuck

The hidden-directories check (`chkdirs`) and the filesystem sweeps walk
large trees (`/usr/share`, `/usr/lib`, snaps, caches). On big disks this
can take **many minutes** — that is normal. The daily cron job
(`etc/cron.daily/chkrootkit.sh`) inherits the same runtime.

**Slow vs. stuck:** a working scan consumes CPU; a blocked one does not.

```bash
ps -eo pid,etime,pcpu,cmd | grep -E "chkrootkit|chkdirs|rkhunter" | grep -v grep
```

- `pcpu` > 0 and climbing elapsed time → still working, let it finish.
- `pcpu` 0.0 for a long time → likely blocked (FUSE/network mount,
  enormous directory). Inspect as root:

  ```bash
  sudo cat /proc/<pid>/stack      # where it blocks
  sudo ls -l /proc/<pid>/fd       # which file/mount it holds
  sudo strace -p <pid>            # the blocking syscall
  ```

**Aborting is safe** — the scanners are read-only:

```bash
sudo kill <pid>                 # e.g. the chkdirs child; parent finishes
```

To run only specific checks instead of the full sweep, call chkrootkit
with the check names (see `chkrootkit -h`), or run rkhunter with
`--enable <tests> --disable <tests>`.

---

🧭 **Navigation:** ⬅️ [Previous: Development](Development.md) · 🏠 [Home](Home.md) · ➡️ [Next: Contributing](Contributing.md)
